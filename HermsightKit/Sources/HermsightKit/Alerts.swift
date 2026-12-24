import CryptoKit
import Foundation
import UserNotifications

/// An alert as it travels: locked by the person's computer, opened only on this iPhone. Apple and the relay carry it unread.
public struct SealedAlert: Codable, Sendable, Hashable {
    public var id: String, kind: String, title: String, body: String
    public var session: String?, board: String?, prompt: String?, generation: Int?
    /// The automation it came from, and what it stacks with on the Lock Screen.
    public var job: String?, thread: String?
    /// What the person had asked for, when Hermes stopped to ask for an OK.
    public var about: String?

    public static func open(_ text: String, key: Data) -> SealedAlert? {
        guard key.count == 32, text.count <= 4000 else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s), let box = try? AES.GCM.SealedBox(combined: d),
            let plain = try? AES.GCM.open(
                box, using: SymmetricKey(data: key), authenticating: Data("locked-alert-1".utf8))
        else { return nil }
        return try? JSONDecoder().decode(SealedAlert.self, from: plain)
    }

    /// What tapping or answering the alert needs to know.
    public var info: [String: Any] {
        var i: [String: Any] = ["event": id, "kind": kind]
        if let session { i["session"] = session }
        if let board { i["board"] = board }
        if let job { i["job"] = job }
        if let prompt {
            i["prompt"] = prompt
            i["generation"] = generation ?? 0
        }
        return i
    }

    /// Replaces the placeholder with the real alert. Returns false, and changes nothing, when it can't be opened.
    @discardableResult public static func unlock(_ c: UNMutableNotificationContent, key: Data?) -> Bool {
        guard let key, let locked = c.userInfo["e"] as? String, let a = open(locked, key: key) else { return false }
        // An alert is read at a glance, often on a Lock Screen. A job's own name, a command or a traceback is
        // noise there; say what it is the way the app's lists do.
        let e = InboxEvent(
            id: a.id, kind: InboxEvent.Kind(rawValue: a.kind) ?? .note, title: a.title, body: a.body,
            sessionID: a.session, boardID: a.board, date: .now)
        c.title = ["approval", "question", "expired"].contains(a.kind) ? a.title : e.displayTitle
        let words = e.alertBody
        c.body = words.isEmpty ? a.body : words
        if a.kind == "approval", let about = a.about, !about.isEmpty { c.subtitle = "For: \(about)" }
        c.threadIdentifier = a.thread ?? a.job ?? a.session ?? a.board ?? "hermes"
        c.categoryIdentifier =
            a.kind == "approval"
            ? "approval"
            : a.kind == "expired"
                ? "expired"
                : a.session != nil ? "chat" : a.job != nil && ["cron", "failed"].contains(a.kind) ? "result" : ""
        c.userInfo = a.info
        return true
    }

    public static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
}

/// Where this iPhone is reached. The relay keeps nothing: the address it hands out is the phone's own token, encrypted.
public struct RelayAddress: Codable, Sendable, Hashable {
    public var relay: URL, address: String, token: String, at: Date
    public init(relay: URL, address: String, token: String, at: Date) {
        self.relay = relay
        self.address = address
        self.token = token
        self.at = at
    }

    public func isFresh(relay: URL, token: String, now: Date = .now) -> Bool {
        self.relay == relay && self.token == token && now.timeIntervalSince(at) < 14 * 86400
    }

    public static func register(_ relay: URL, token: String, sandbox: Bool) async throws -> RelayAddress {
        guard relay.scheme == "https" || ServerAddress.isLocal(relay.host() ?? "") else { throw HermesError.badAddress }
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.timeoutIntervalForRequest = 15
        let s = URLSession(configuration: c)
        defer { s.finishTasksAndInvalidate() }
        var r = URLRequest(url: relay.appending(path: "/v1/register"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Hermsight", forHTTPHeaderField: "User-Agent")
        r.httpBody = JSONValue.object(["token": .string(token), "env": .string(sandbox ? "sandbox" : "production")])
            .data()
        ConnectionLedger.shared.note(relay, "Registering for alerts")
        let (d, resp): (Data, URLResponse)
        do { (d, resp) = try await s.data(for: r) } catch let e as URLError {
            throw HermesError.unreachable(e.friendly)
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let a = (try? JSONValue.parse(d))?["address"].string, !a.isEmpty else {
            throw HermesError.http(code, "")
        }
        return RelayAddress(relay: relay, address: a, token: token, at: .now)
    }
}

/// Every place the app has connected to since it was opened, so anyone can check. Kept in memory only and never sent anywhere.
public final class ConnectionLedger: @unchecked Sendable {
    public struct Entry: Identifiable, Sendable, Hashable {
        public var id: String { host + why }
        public var host: String, why: String, count: Int, last: Date
    }
    public static let shared = ConnectionLedger()
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    public func note(_ url: URL, _ why: String) {
        let host = url.host() ?? ""
        lock.withLock {
            entries[host + why, default: Entry(host: host, why: why, count: 0, last: .now)].count += 1
            entries[host + why]?.last = .now
        }
    }

    public var all: [Entry] { lock.withLock { entries.values.sorted { $0.last > $1.last } } }
}

/// How often one automation may alert, chosen on the phone and kept on the computer with the rest of its settings.
public enum AlertMode: String, CaseIterable, Sendable, Identifiable {
    case every, changed, failures, never
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .every: "Every run"
        case .changed: "Only if it changed"
        case .failures: "Only failures"
        case .never: "Never"
        }
    }

    /// One step quieter, for "Fewer alerts like this".
    public var fewer: AlertMode {
        switch self {
        case .every: .changed
        case .changed: .failures
        case .failures, .never: .never
        }
    }

    /// With nothing chosen: a job that runs many times a day says only what is new.
    public static func standard(for job: CronJob) -> AlertMode { job.runsOften ? .changed : .every }
}

extension CronJob {
    /// More than four runs a day, the same rule the computer uses.
    public var runsOften: Bool {
        let t = schedule.lowercased().trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("every "), let unit = t.last, let n = Double(t.dropFirst(6).dropLast()) {
            let m = unit == "m" ? n : unit == "h" ? n * 60 : unit == "d" ? n * 1440 : 0
            return m > 0 && m < 360
        }
        let f = t.split(separator: " ").map(String.init)
        guard f.count >= 5, let m = Self.count(f[0], 60), let h = Self.count(f[1], 24) else { return false }
        return m * h > 4
    }

    static func count(_ field: String, _ span: Int) -> Int? {
        var n = 0
        for part in field.split(separator: ",").map(String.init) {
            let bits = part.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard bits.count <= 2 else { return nil }
            let step = bits.count == 2 ? Int(bits[1]) : 1
            guard let step, step > 0 else { return nil }
            let lo: Int
            let hi: Int
            if bits[0] == "*" {
                (lo, hi) = (0, span - 1)
            } else if bits[0].contains("-") {
                let r = bits[0].split(separator: "-").compactMap { Int($0) }
                guard r.count == 2 else { return nil }
                (lo, hi) = (r[0], r[1])
            } else if let v = Int(bits[0]) {
                (lo, hi) = (v, v)
            } else {
                return nil
            }
            guard hi >= lo else { return nil }
            n += (hi - lo) / step + 1
        }
        return n
    }
}
