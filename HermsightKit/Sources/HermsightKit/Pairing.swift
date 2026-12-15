import Darwin
import Foundation
import Network

/// What the code on the computer's screen says. It works once, for two minutes, and holds no password.
public struct PairLink: Sendable, Hashable, Identifiable {
    public var id: String { code }
    public var base: URL, code: String, verifier: String, username: String

    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t), c.scheme?.lowercased() == "hermsight",
            c.host?.lowercased() == "pair"
        else { return nil }
        func q(_ n: String) -> String { c.queryItems?.first { $0.name == n }?.value ?? "" }
        // Stricter than typing an address: a code may name plain http only for this machine itself.
        guard let u = ServerAddress.normalize(q("u")),
            q("u")
                .contains("://"), u.scheme == "https" || ServerAddress.isThisMachine(u.host() ?? ""),
            (20...400)
                .contains(q("c").count),
            (43...128)
                .contains(q("k").count)
        else { return nil }
        base = u
        code = q("c")
        verifier = q("k")
        username = q("n").isEmpty ? "hermes" : String(q("n").prefix(80))
    }

    /// Whether something from a link can be used as an id: no slashes, dots in a row, or anything that steers a path.
    public static func plainID(_ s: String) -> Bool {
        (1...200)
            .contains(s.count) && !s.contains("..") && s != "."
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.:".contains($0)) }
    }

    public var hostName: String { base.host() ?? "" }
}

extension HermesSignIn {
    /// Trades the one-time code for a sign-in. Hermes refuses a code that was used, ran out, or belongs to someone else.
    public func redeem(_ link: PairLink) async throws -> HermesTokens {
        let (c, b, _) = try await send(
            "POST", "/auth/native/token", body: ["code": .string(link.code), "code_verifier": .string(link.verifier)])
        switch c {
        case 200:
            if let v = try? JSONValue.parse(b), let t = HermesTokens(v) { return t }
            throw HermesError.notHermes
        case 400, 401, 403, 410: throw HermesError.codeExpired
        case 429, 503: throw HermesError.rateLimited
        case 404: throw HermesError.unsupportedSignIn
        default: throw HermesError.http(c, "")
        }
    }
}

/// One plain explanation of why the phone can't reach Hermes, and what to do about it.
public enum Diagnosis: Sendable, Equatable {
    case ok(HermesSignIn.Probe)
    case phoneOffline, tailscaleOff, otherAccount, asleep, hermesStopped, refused, notHermes, certificate, strange(
        String)

    public var title: String {
        switch self {
        case .ok: "Connected"
        case .phoneOffline: "This iPhone is offline"
        case .tailscaleOff: "Tailscale is off on this iPhone"
        case .otherAccount: "This iPhone can’t see your computer"
        case .asleep: "Your computer isn’t answering"
        case .hermesStopped: "Hermes isn’t running"
        case .refused: "Nothing is listening there"
        case .notHermes: "That isn’t Hermes"
        case .certificate: "The secure address isn’t ready"
        case .strange: "Something unexpected happened"
        }
    }

    public var steps: [String] {
        switch self {
        case .ok: []
        case .phoneOffline: ["Turn on Wi-Fi or mobile data.", "Check that Airplane Mode is off."]
        case .tailscaleOff:
            [
                "Open Tailscale.", "Turn on the switch at the top. If it asks to add a VPN, tap Allow.",
                "Come back here.",
            ]
        case .otherAccount:
            [
                "Open Tailscale on this iPhone and on your computer.",
                "Check that both show the same account. If not, sign out on one and use the other’s.",
                "Your computer should be in the list with a green dot.",
                "Using an ad blocker or a DNS app, such as AdGuard, NextDNS or 1.1.1.1? It can hide your computer’s name. Turn it off, or in Tailscale’s settings turn on Use Tailscale DNS.",
            ]
        case .asleep:
            [
                "Wake your computer. A closed laptop is asleep.", "Check that Tailscale is on there.",
                "Tip: in the Mac’s System Settings, Battery, Options, stop it sleeping while plugged in.",
            ]
        case .hermesStopped, .refused:
            [
                "On your computer, open Terminal.",
                "Type  hermes hermsight  and press Return. It starts Hermes and fixes the connection.",
            ]
        case .notHermes: ["Check the address.", "On your computer, run  hermes hermsight  and scan the new code."]
        case .certificate:
            [
                "Wait a minute. The first time, Tailscale has to prepare it.",
                "If it stays like this, run  hermes hermsight  on your computer.",
            ]
        case .strange(let why): [why, "On your computer, run  hermes hermsight check  to see what’s wrong."]
        }
    }

    public var needsTailscale: Bool { self == .tailscaleOff || self == .otherAccount }
    public var isOK: Bool {
        if case .ok = self { return true }
        return false
    }
}

public enum Doctor {
    /// Facts in, one answer out, so every case can be tested without a network.
    public static func classify(
        host: String, offline: Bool, tailscale: Bool, error: URLError.Code?, status: Int?, probe: HermesSignIn.Probe?,
        detail: String = ""
    ) -> Diagnosis {
        if let probe { return .ok(probe) }
        let private_ = host.lowercased().hasSuffix(".ts.net") || isTailscaleIP(host)
        if let error {
            if offline || error == .notConnectedToInternet || error == .dataNotAllowed
                || error == .internationalRoamingOff
            {
                return .phoneOffline
            }
            if private_ && !tailscale { return .tailscaleOff }
            switch error {
            case .cannotFindHost, .dnsLookupFailed:
                return private_ ? .otherAccount : .strange("The address “\(host)” doesn’t exist.")
            case .timedOut, .networkConnectionLost: return .asleep
            case .cannotConnectToHost: return private_ ? .refused : .asleep
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
                return .certificate
            default: return .strange(detail.isEmpty ? "The connection failed (\(error.rawValue))." : detail)
            }
        }
        if let status, [502, 503, 504].contains(status) { return .hermesStopped }
        return .notHermes
    }

    public static func examine(_ base: URL, timeout: TimeInterval = 8) async -> Diagnosis {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.waitsForConnectivity = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: c)
        defer { s.invalidateAndCancel() }
        let host = base.host() ?? ""
        ConnectionLedger.shared.note(base, "Checking the connection")
        var error: URLError.Code?
        var status: Int?
        var probe: HermesSignIn.Probe?
        var detail = ""
        do {
            let (d, r) = try await s.data(from: base.appending(path: "/api/status"))
            status = (r as? HTTPURLResponse)?.statusCode
            if status == 200, let v = try? JSONValue.parse(d), v["version"].string != nil || !v["auth_required"].isNull
            {
                probe = .init(
                    version: v["version"].string ?? "", authRequired: v["auth_required"].bool ?? false,
                    providers: v["auth_providers"].array?.compactMap(\.string) ?? [])
            }
        } catch let e as URLError {
            error = e.code
            detail = e.localizedDescription
        } catch {
            detail = error.localizedDescription
            return .strange(detail)
        }
        let off = error == nil ? false : await isOffline()
        return classify(
            host: host, offline: off, tailscale: tailscaleIsOn(), error: error, status: status, probe: probe,
            detail: detail)
    }

    static func isTailscaleIP(_ h: String) -> Bool {
        guard let p = ServerAddress.ipv4(h) else { return false }
        return p[0] == 100 && (64...127).contains(p[1])
    }

    /// Tailscale gives the phone an address of its own on a tunnel while it's on.
    public static func tailscaleIsOn() -> Bool {
        #if DEBUG
            // A simulator shares the Mac's network; this shows the other side.
            if let v = ProcessInfo.processInfo.environment["HERMSIGHT_TAILSCALE_ON"] { return v == "1" }
        #endif
        return tunnels().tailscale
    }

    /// Another VPN, or an ad blocker that works as one. An iPhone runs one at a time, so this one keeps Tailscale off.
    public static func otherVPNIsOn() -> Bool {
        #if DEBUG
            if let v = ProcessInfo.processInfo.environment["HERMSIGHT_OTHER_VPN"] { return v == "1" }
        #endif
        let t = tunnels()
        return t.other && !t.tailscale
    }

    /// Whether an address on a tunnel is one Tailscale hands out (100.64.0.0 to 100.127.255.255).
    static func isTailscale(address ip: UInt32) -> Bool { ip >> 22 == 0x6440_0000 >> 22 }

    private static func tunnels() -> (tailscale: Bool, other: Bool) {
        var found = (tailscale: false, other: false)
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        var i = list
        while let a = i?.pointee {
            i = a.ifa_next
            let name = String(cString: a.ifa_name)
            guard let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: name.hasPrefix),
                a.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            if isTailscale(address: ip) { found.tailscale = true } else { found.other = true }
        }
        return found
    }

    static func isOffline() async -> Bool {
        let m = NWPathMonitor()
        defer { m.cancel() }
        let (s, c) = AsyncStream<Bool>.makeStream()
        m.pathUpdateHandler = {
            c.yield($0.status != .satisfied)
            c.finish()
        }
        m.start(queue: .global(qos: .userInitiated))
        for await v in s { return v }
        return false
    }
}
