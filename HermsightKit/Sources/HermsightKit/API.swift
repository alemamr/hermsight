import Foundation

public protocol TokenStore: Sendable {
    func load() async -> HermesTokens?
    func save(_ tokens: HermesTokens?) async
}

public actor MemoryTokenStore: TokenStore {
    private var t: HermesTokens?
    public init(_ t: HermesTokens? = nil) { self.t = t }
    public func load() -> HermesTokens? { t }
    public func save(_ tokens: HermesTokens?) { t = tokens }
}

/// REST half of the gateway. Refreshes are single-flight: rotating one refresh token twice would sign the user out.
public actor HermesAPI {
    public nonisolated let base: URL
    private let store: TokenStore
    private var session: URLSession
    private var refreshing: Task<HermesTokens, Error>?
    private var closed = false

    private let timeout: TimeInterval

    /// `timeout` is how long one request may take; something done in the seconds iOS gives a woken app asks for less.
    public init(base: URL, store: TokenStore, timeout: TimeInterval = 25) {
        self.base = base
        self.store = store
        self.timeout = timeout
        session = Self.makeSession(timeout)
    }

    private static func makeSession(_ timeout: TimeInterval = 25) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = timeout
        c.waitsForConnectivity = false
        // A redirect could carry a sign-in to another address. Hermes never needs one.
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// The next request goes out on a new network connection. One kept from before the app slept can look fine and
    /// lead nowhere.
    public func freshConnections() {
        session.finishTasksAndInvalidate()
        session = Self.makeSession(timeout)
    }

    /// Signing out: nothing still under way may finish, and a token renewed a moment too late is not kept.
    public func close() async {
        closed = true
        refreshing?.cancel()
        for t in await session.allTasks { t.cancel() }
    }

    public func accessToken() async throws -> String {
        guard let t = await store.load() else { throw HermesError.signInRequired }
        return t.needsRefresh() ? try await refresh(t).accessToken : t.accessToken
    }

    private func refresh(_ t: HermesTokens) async throws -> HermesTokens {
        guard !closed else { throw CancellationError() }
        if let r = refreshing { return try await r.value }
        let task = Task { [session, base, store] () throws -> HermesTokens in
            // Another caller may have rotated the token while this one was waiting for the store.
            if let now = await store.load(), now.refreshToken != t.refreshToken, !now.needsRefresh() { return now }
            guard !t.refreshToken.isEmpty else { throw HermesError.signInRequired }
            var r = URLRequest(url: base.appending(path: "/auth/native/refresh"))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = JSONValue.object(["refresh_token": .string(t.refreshToken), "provider": .string(t.provider)])
                .data()
            func ask() async throws -> (Data, Int) {
                do {
                    let (d, resp) = try await session.data(for: r)
                    return (d, (resp as? HTTPURLResponse)?.statusCode ?? 0)
                } catch let e as URLError { throw HermesError.unreachable(e.friendly) }
            }
            var (d, code) = try await ask()
            if code == 401 {
                // While Hermes has no sign-in loaded it answers every renewal with "expired". That is the
                // computer's trouble: the saved sign-in is kept and tried again.
                guard await Self.signInWorks(session, base, provider: t.provider) else {
                    throw HermesError.signInDown
                }
                // It may have finished starting just after it refused, so it is asked once more before anyone is
                // told to sign in again.
                (d, code) = try await ask()
                if code == 401 { throw HermesError.signInRequired }
            }
            guard code == 200, let v = try? JSONValue.parse(d), let fresh = HermesTokens(v) else {
                throw HermesError.http(code, "")
            }
            try Task.checkCancellation()
            await store.save(fresh)
            return fresh
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    /// Whether Hermes can check a sign-in at all right now. Only a clear yes lets a refused renewal count as
    /// a sign-out, so a computer that is starting up or overloaded never costs anyone their sign-in.
    static func signInWorks(_ session: URLSession, _ base: URL, provider: String) async -> Bool {
        var r = URLRequest(url: base.appending(path: "/api/auth/providers"), timeoutInterval: 10)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, resp) = try? await session.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode
        else { return false }
        // A Hermes from before this list existed: its answer to the renewal is all there is to go on.
        if code == 404 { return true }
        guard code == 200, let listed = (try? JSONValue.parse(d))?["providers"].array else { return false }
        return provider.isEmpty ? !listed.isEmpty : listed.contains { $0["name"].string == provider }
    }

    @discardableResult
    public func call(
        _ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil,
        timeout: TimeInterval = 25
    ) async throws -> JSONValue {
        let d = try await raw(method, path, query: query, body: body, timeout: timeout)
        if d.isEmpty { return .null }
        do { return try JSONValue.parse(d) } catch { throw HermesError.notHermes }
    }

    public func raw(
        _ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil,
        timeout: TimeInterval = 25, retried: Bool = false
    ) async throws -> Data {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = path
        if !query.isEmpty {
            c.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = c.url else { throw HermesError.badAddress }
        guard !closed else { throw CancellationError() }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body.data()
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        ConnectionLedger.shared.note(base, "Your Hermes")
        let (d, resp): (Data, URLResponse)
        do { (d, resp) = try await session.data(for: r) } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw HermesError.unreachable(e.friendly)
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 {
            guard !retried, let t = await store.load() else { throw HermesError.signInRequired }
            _ = try await refresh(t)
            return try await raw(method, path, query: query, body: body, timeout: timeout, retried: true)
        }
        guard (200..<300).contains(code) else {
            let detail = (try? JSONValue.parse(d))?["detail"]
            throw HermesError.http(code, detail?.string ?? detail?["message"].string ?? "")
        }
        return d
    }

    /// A single-use socket address. It must be used right away.
    public func socketURL() async throws -> URL {
        guard let ticket = try await call("POST", "/api/auth/ws-ticket", body: [:])["ticket"].string else {
            throw HermesError.notHermes
        }
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        c.path = "/api/ws"
        c.queryItems = [.init(name: "ticket", value: ticket)]
        guard let u = c.url else { throw HermesError.badAddress }
        return u
    }

    // MARK: Sessions

    public func sessions(limit: Int = 50, offset: Int = 0, archived: Bool = false) async throws -> [SessionRow] {
        let v = try await call(
            "GET", "/api/sessions",
            query: [
                "limit": "\(limit)", "offset": "\(offset)", "order": "recent",
                "min_messages": "1", "archived": archived ? "only" : "exclude",
            ])
        return (v["sessions"].array ?? []).compactMap(SessionRow.init)
    }

    public func searchSessions(_ q: String) async throws -> [SearchHit] {
        let v = try await call("GET", "/api/sessions/search", query: ["q": q, "limit": "30"])
        return (v["results"].array ?? v["sessions"].array ?? []).compactMap(SearchHit.init)
    }

    /// Hermes fences every session edit with the revision it was made against, so two devices can't silently overwrite each other.
    private func fence(_ id: String) async throws -> [String: JSONValue] {
        let v = try await call("GET", "/api/sessions/\(id)/mutation-snapshot")
        guard v["exists"].bool == true, let rev = v["runtime_revision"].int else {
            throw HermesError.http(404, "That chat no longer exists.")
        }
        var f: [String: JSONValue] = [
            "request_id": .string(UUID().uuidString.lowercased()), "expected_revision": .number(Double(rev)),
        ]
        if let g = v["runtime_generation"].int { f["expected_generation"] = .number(Double(g)) }
        return f
    }

    public func updateSession(_ id: String, _ changes: [String: JSONValue]) async throws {
        try await call("PATCH", "/api/sessions/\(id)", body: .object(try await fence(id).merging(changes) { $1 }))
    }

    public func deleteSession(_ id: String) async throws {
        let f: [String: JSONValue]
        do { f = try await fence(id) } catch HermesError.http(404, _) { return }
        try await call("DELETE", "/api/sessions/\(id)", query: f.mapValues(\.display))
    }

    // MARK: Files

    public func readText(_ path: String) async throws -> String? {
        do {
            let v = try await call("GET", "/api/fs/read-text", query: ["path": path])
            // Hermes shows the first half megabyte here. Half a file read as a whole one would lose the rest.
            guard v["truncated"].bool == true else { return v["text"].string }
            let d = try await raw("GET", "/api/fs/download", query: ["path": path], timeout: 60)
            return String(decoding: d, as: UTF8.self)
        } catch HermesError.http(404, _) { return nil }
    }

    /// A whole file, as it is on the computer.
    public func download(_ path: String) async throws -> Data {
        try await raw("GET", "/api/fs/download", query: ["path": path], timeout: 120)
    }

    public func writeText(_ path: String, _ text: String) async throws {
        try await call("POST", "/api/fs/write-text", body: ["path": .string(path), "content": .string(text)])
    }

    public func makeDirectory(_ path: String) async throws {
        do { try await call("POST", "/api/files/mkdir", body: ["path": .string(path)]) } catch HermesError.http(409, _)
        {}  // already there
    }

    public func list(_ path: String) async throws -> [FileEntry] {
        do {
            let v = try await call("GET", "/api/files", query: ["path": path])
            return (v["entries"].array ?? []).compactMap(FileEntry.init)
        } catch HermesError.http(404, _) { return [] }
    }

    public func deleteFile(_ path: String) async throws {
        try await call("DELETE", "/api/files", body: ["path": .string(path)])
    }

    public func media(_ path: String) async throws -> Data? {
        guard let s = try await call("GET", "/api/media", query: ["path": path], timeout: 60)["data_url"].string,
            let i = s.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(s[s.index(after: i)...]))
    }

    /// A picture from anywhere on the computer. Hermes's picture service answers only for its own media folders, so
    /// one saved elsewhere, such as beside a report, comes from the file service.
    public func picture(_ path: String) async throws -> Data {
        do { if let d = try await media(path) { return d } } catch HermesError.http {}
        return try await download(path)
    }

    // MARK: Automations

    public func cronJobs() async throws -> [CronJob] {
        let v = try await call("GET", "/api/cron/jobs")
        return (v.array ?? v["jobs"].array ?? []).compactMap(CronJob.init)
    }

    public func cronRuns(_ id: String) async throws -> [CronRun] {
        let v = try await call("GET", "/api/cron/jobs/\(id)/runs", query: ["limit": "20"])
        return (v.array ?? v["runs"].array ?? []).compactMap(CronRun.init)
    }

    @discardableResult
    public func createCron(
        name: String, prompt: String, schedule: String, deliver: String = "local"
    ) async throws -> CronJob? {
        CronJob(
            try await call(
                "POST", "/api/cron/jobs",
                body: [
                    "name": .string(name), "prompt": .string(prompt),
                    "schedule": .string(schedule), "deliver": .string(deliver),
                ]))
    }

    public func updateCron(_ id: String, _ updates: JSONValue) async throws {
        try await call("PUT", "/api/cron/jobs/\(id)", body: ["updates": updates])
    }

    public func cron(_ id: String, _ action: String) async throws {
        try await call("POST", "/api/cron/jobs/\(id)/\(action)", timeout: 60)
    }

    public func deleteCron(_ id: String) async throws { try await call("DELETE", "/api/cron/jobs/\(id)") }

    // MARK: System

    public func status() async throws -> JSONValue { try await call("GET", "/api/status") }
    public func systemStats() async throws -> JSONValue { try await call("GET", "/api/system/stats") }
    public func usage(days: Int) async throws -> JSONValue {
        try await call("GET", "/api/analytics/usage", query: ["days": "\(days)"])
    }

    public func skills() async throws -> [SkillRow] {
        (try await call("GET", "/api/skills").array ?? []).compactMap(SkillRow.init)
    }

    public func setSkill(_ name: String, enabled: Bool) async throws {
        try await call("PUT", "/api/skills/toggle", body: ["name": .string(name), "enabled": .bool(enabled)])
    }
}
