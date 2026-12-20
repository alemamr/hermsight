import CryptoKit
import Foundation

public enum HermesError: Error, LocalizedError, Equatable, Sendable {
    case badAddress, notHermes, unreachable(String), badCredentials, rateLimited, signInRequired, codeExpired
    case unsupportedSignIn, http(Int, String), rpc(code: Int, reason: String, message: String), closed, timeout(String)
    /// Hermes is answering, but its own sign-in has not loaded. The saved sign-in is still good.
    case signInDown

    public var errorDescription: String? {
        switch self {
        case .badAddress: "That address doesn’t look right. It should start with https://"
        case .notHermes: "Something answered at that address, but it isn’t a Hermes gateway."
        case .unreachable(let why): "Can’t reach your Hermes. \(why)"
        case .badCredentials: "Wrong username or password."
        case .rateLimited: "Too many sign-in attempts. Wait a few minutes and try again."
        case .codeExpired: "That code was already used or ran out. Scan the new one on your computer."
        case .signInRequired: "Your sign-in expired. Sign in again to continue."
        case .signInDown:
            "Hermes on your computer isn’t accepting sign-ins right now. Hermsight reconnects by itself as soon as it does."
        case .unsupportedSignIn: "This gateway doesn’t offer username and password sign-in."
        case .http(let code, let detail): detail.isEmpty ? "Hermes returned an error (\(code))." : detail
        case .rpc(_, _, let message): message
        case .closed: "The connection to Hermes was lost."
        case .timeout(let what): "Hermes took too long to answer (\(what))."
        }
    }

    /// Message ids are never reused, so Hermes refusing one as a conflict means an earlier attempt got through
    /// (its attachments were uploaded again under new names).
    public var alreadyDelivered: Bool {
        if case .rpc(_, "admission_conflict", _) = self { return true }
        return false
    }

    public var isRetryable: Bool {
        switch self {
        case .unreachable, .closed, .timeout, .rateLimited, .signInDown: true
        case .http(let code, _): code == 429 || code >= 500
        default: false
        }
    }
}

public struct HermesTokens: Codable, Sendable, Equatable {
    public var accessToken: String, refreshToken: String, provider: String, userID: String
    public var expiresAt: Date
    public init(accessToken: String, refreshToken: String, provider: String, userID: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.provider = provider
        self.userID = userID
        self.expiresAt = expiresAt
    }

    init?(_ v: JSONValue) {
        guard let a = v["access_token"].string, !a.isEmpty else { return nil }
        self.init(
            accessToken: a, refreshToken: v["refresh_token"].string ?? "", provider: v["provider"].string ?? "",
            userID: v["user_id"].string ?? "",
            expiresAt: HermesDate.parse(v["expires_at"]) ?? Date(timeIntervalSinceNow: 900))
    }

    /// Refresh a little early so a request never races the expiry.
    public func needsRefresh(now: Date = .now) -> Bool { expiresAt.timeIntervalSince(now) < 60 }
}

public enum PKCE {
    public static func verifier() -> String {
        var rng = SystemRandomNumberGenerator()
        return base64URL(Data((0..<48).map { _ in UInt8.random(in: 0...255, using: &rng) }))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum ServerAddress {
    /// Accepts what people paste: with or without scheme, trailing slashes, or a path copied from the browser.
    public static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") {
            let host = s.split(whereSeparator: { "/:".contains($0) }).first.map(String.init) ?? s
            s = (isLocal(host) ? "http://" : "https://") + s
        }
        guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty,
            let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http", c.user == nil
        else { return nil }
        // Plain http never leaves the local machine or network: a password would travel in clear text.
        if scheme == "http", !isLocal(host) { return nil }
        var out = URLComponents()
        out.scheme = scheme
        out.host = host
        out.port = c.port
        return out.url
    }

    /// Exactly four plain numbers. "192.168.1.1.evil.example" is a name someone else controls.
    static func ipv4(_ h: String) -> [Int]? {
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let n = parts.compactMap {
            (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil
        }
        return n.count == 4 && n.allSatisfy { $0 <= 255 } ? n : nil
    }

    public static func isThisMachine(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h.hasSuffix(".localhost") || h == "127.0.0.1" || h == "::1" || h == "[::1]"
    }

    public static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        if isThisMachine(h) || h.hasSuffix(".local") { return true }
        guard let p = ipv4(h) else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 100 && (64...127).contains(p[1]))
    }
}

/// Hermes's RFC 8252 sign-in, driven without a browser for password providers.
/// The password is used for one request and never kept.
public struct HermesSignIn: Sendable {
    public let base: URL
    private let session: URLSession
    static let redirect = "http://127.0.0.1:53682/callback"

    public init(base: URL) {
        self.base = base
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 20
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }

    public struct Probe: Sendable, Equatable { public var version: String, authRequired: Bool, providers: [String] }

    public func probe() async throws -> Probe {
        let (code, body, _) = try await send("GET", "/api/status")
        guard code == 200, let v = try? JSONValue.parse(body), v["version"].string != nil || !v["auth_required"].isNull
        else { throw HermesError.notHermes }
        return Probe(
            version: v["version"].string ?? "", authRequired: v["auth_required"].bool ?? false,
            providers: v["auth_providers"].array?.compactMap(\.string) ?? [])
    }

    public func signIn(username: String, password: String, provider: String = "basic") async throws -> HermesTokens {
        let verifier = PKCE.verifier()
        let state = PKCE.verifier()
        var q = URLComponents()
        q.queryItems = [
            .init(name: "provider", value: provider),
            .init(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "state", value: state),
        ]
        let (code, _, http) = try await send("GET", "/auth/native/authorize?" + (q.percentEncodedQuery ?? ""))
        if code == 404 || code == 400 { throw HermesError.unsupportedSignIn }
        // Hermes keeps at most eight unfinished sign-ins per address for ten minutes.
        if code == 503 || code == 429 { throw HermesError.rateLimited }
        guard code == 302, let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") else {
            throw HermesError.notHermes
        }
        let cookie = setCookie.components(separatedBy: ", ")
            .compactMap { $0.split(separator: ";").first.map(String.init) }
            .filter { $0.hasPrefix("hermes_") || $0.contains("pkce") }.joined(separator: "; ")

        let login: JSONValue = [
            "provider": .string(provider), "username": .string(username), "password": .string(password),
        ]
        let (lc, lb, _) = try await send("POST", "/auth/password-login", body: login, headers: ["Cookie": cookie])
        switch lc {
        case 200: break
        case 401: throw HermesError.badCredentials
        case 404: throw HermesError.unsupportedSignIn
        case 429: throw HermesError.rateLimited
        default: throw HermesError.http(lc, (try? JSONValue.parse(lb))?["detail"].string ?? "")
        }
        guard let next = (try? JSONValue.parse(lb))?["next"].string, let parts = URLComponents(string: next),
            let gw = parts.queryItems?.first(where: { $0.name == "code" })?.value,
            parts.queryItems?.first(where: { $0.name == "state" })?.value == state
        else { throw HermesError.notHermes }

        let (tc, tb, _) = try await send(
            "POST", "/auth/native/token", body: ["code": .string(gw), "code_verifier": .string(verifier)])
        guard tc == 200, let v = try? JSONValue.parse(tb), let t = HermesTokens(v) else {
            throw HermesError.http(tc, "Sign-in could not be completed.")
        }
        return t
    }

    func send(
        _ method: String, _ path: String, body: JSONValue? = nil, headers: [String: String] = [:]
    ) async throws -> (Int, Data, HTTPURLResponse) {
        guard let url = URL(string: path, relativeTo: base) else { throw HermesError.badAddress }
        ConnectionLedger.shared.note(base, "Signing in to your Hermes")
        var r = URLRequest(url: url)
        r.httpMethod = method
        if let body {
            r.httpBody = body.data()
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        do {
            let (d, resp) = try await session.data(for: r)
            guard let h = resp as? HTTPURLResponse else { throw HermesError.notHermes }
            return (h.statusCode, d, h)
        } catch let e as URLError { throw HermesError.unreachable(e.friendly) }
    }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest
    ) async -> URLRequest? { nil }
}

extension URLError {
    var friendly: String {
        switch code {
        case .notConnectedToInternet: "This iPhone is offline."
        case .cannotFindHost, .dnsLookupFailed: "Check the address, and that Tailscale is connected on this iPhone."
        case .cannotConnectToHost, .networkConnectionLost: "Check that your computer is awake and Hermes is running."
        case .timedOut: "It didn’t answer in time. Check that your computer is awake and Tailscale is connected."
        case .secureConnectionFailed, .serverCertificateUntrusted: "The secure connection couldn’t be verified."
        case .appTransportSecurityRequiresSecureConnection: "Use an https:// address."
        default: localizedDescription
        }
    }
}
