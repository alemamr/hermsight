import Foundation

public struct GatewayEvent: Sendable, Hashable {
    public var type: String, sessionID: String, payload: JSONValue, seq: Int?, epoch: String?, generation: Int?
    public init(
        type: String, sessionID: String, payload: JSONValue, seq: Int? = nil, epoch: String? = nil,
        generation: Int? = nil
    ) {
        self.type = type
        self.sessionID = sessionID
        self.payload = payload
        self.seq = seq
        self.epoch = epoch
        self.generation = generation
    }

    public init?(_ v: JSONValue) {
        guard let t = v["type"].string else { return nil }
        self.init(
            type: t, sessionID: v["session_id"].string ?? "", payload: v["payload"], seq: v["seq"].int,
            epoch: v["replay_epoch"].string, generation: v["execution_generation"].int)
    }
}

public struct ServerQuestion: Sendable, Hashable {
    public var id: String, method: String, params: JSONValue
    public init(id: String, method: String, params: JSONValue) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public enum SocketState: Sendable, Equatable {
    case offline, connecting, online, signInRequired
    /// The computer answers but can't check a sign-in right now. Nothing for the person to do; it is tried again.
    case signInDown
}

public enum SocketMessage: Sendable {
    case state(SocketState)
    case event(GatewayEvent)
    case question(ServerQuestion)
}

/// Splits and classifies wire text. The gateway may batch several frames in one message, one per line.
public enum WireFrame: Sendable, Equatable {
    case event(GatewayEvent), request(ServerQuestion), response(id: String, Result), ignored
    public enum Result: Sendable, Equatable { case ok(JSONValue), failed(HermesError) }

    public static func decode(_ text: String) -> [WireFrame] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let v = try? JSONValue.parse(String(line)) else { return nil }
            let id = v["id"].string ?? v["id"].int.map(String.init)
            if let m = v["method"].string {
                if m == "event" { return GatewayEvent(v["params"]).map(WireFrame.event) ?? .ignored }
                if let id { return .request(ServerQuestion(id: id, method: m, params: v["params"])) }
                return .ignored
            }
            guard let id else { return .ignored }
            if let e = v["error"].object {
                return .response(
                    id: id,
                    .failed(
                        .rpc(
                            code: e["code"]?.int ?? 0, reason: e["data"]?["reason"].string ?? "",
                            message: e["message"]?.string ?? "Hermes refused the request.")))
            }
            return .response(id: id, .ok(v["result"]))
        }
    }
}

public struct Backoff: Sendable {
    var attempt = 0
    public init() {}
    /// 0.5s, 1s, 2s … 30s, with jitter so several devices don't reconnect in step.
    public mutating func next(random: Double = .random(in: 0.8...1.2), limit: Double = 30) -> Duration {
        let s = min(limit, 0.5 * pow(2, Double(min(attempt, 8))))
        attempt += 1
        return .milliseconds(Int(s * random * 1000))
    }

    public mutating func reset() { attempt = 0 }
}

/// One live connection to the gateway: JSON-RPC both ways, heartbeat, and automatic reconnection.
public actor GatewaySocket {
    private let api: HermesAPI
    private var session: URLSession
    private var task: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
    private var generation = 0
    private var nextID = 0
    private var waiting: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private var lastInbound = ContinuousClock.now
    private var wakeup: CheckedContinuation<Void, Never>?
    private var online = false
    private var poked = false
    private var watched = true
    private let out: AsyncStream<SocketMessage>.Continuation
    public nonisolated let messages: AsyncStream<SocketMessage>

    private static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 25
        return URLSession(configuration: c)
    }

    public init(api: HermesAPI) {
        self.api = api
        session = Self.makeSession()
        (messages, out) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    deinit {
        out.finish()
        session.invalidateAndCancel()
    }

    public func start() {
        guard loop == nil else {
            retryNow()
            return
        }
        loop = Task { await run() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        retryNow()
        drop(HermesError.closed)
        out.yield(.state(.offline))
    }

    /// Skip the remaining backoff, e.g. when the app returns to the foreground or the network changes.
    public func retryNow() {
        if let w = wakeup {
            wakeup = nil
            w.resume()
        } else if !online {
            poked = true
        }
    }

    /// Wi-Fi to cellular, a VPN coming up: an attempt started on the old network would only time out, so start over now.
    public func networkChanged() async {
        if online {
            await verify()
        } else {
            poked = true
            task?.cancel(with: .goingAway, reason: nil)
            retryNow()
        }
    }

    public var isOnline: Bool { online }

    /// Drops the connection, whatever it seems to be, and makes a new one at once. On an iPhone woken from the
    /// background a connection can look open and lead nowhere: iOS closed it while the app was asleep and told
    /// nobody. Something that must get through now starts here instead of finding that out one timeout at a time.
    public private(set) var restarts = 0
    private var restartedAt: Date?

    /// How many connections this has made, so a test can tell a connection kept from one replaced.
    public var connections: Int { made }
    private var made = 0

    public func restart() async {
        watched = true
        // Two answers a few seconds apart would otherwise each pull down the connection the other just made.
        if let at = restartedAt, Date.now.timeIntervalSince(at) < 5 {
            retryNow()
            return
        }
        restartedAt = .now
        restarts += 1
        if let t = task {
            t.cancel(with: .goingAway, reason: nil)
            drop(HermesError.closed)
        }
        // New sessions, so nothing goes out on a connection kept from before; URLSession's flush doesn't promise that.
        await api.freshConnections()
        session.invalidateAndCancel()
        session = Self.makeSession()
        poked = true
        retryNow()
    }

    public func setWatched(_ on: Bool) {
        watched = on
        if on { retryNow() }
    }

    /// iOS kills sockets silently in the background, so returning to the foreground verifies instead of trusting.
    public func verify() async {
        guard online else {
            retryNow()
            return
        }
        do { _ = try await call("ping", timeout: 5) } catch { drop(HermesError.closed) }
    }

    private func run() async {
        var backoff = Backoff()
        while !Task.isCancelled {
            out.yield(.state(.connecting))
            do {
                let url = try await api.socketURL()
                if Task.isCancelled { break }
                generation += 1
                ConnectionLedger.shared.note(api.base, "Live connection to your Hermes")
                let ws = session.webSocketTask(with: url)
                made += 1
                ws.maximumMessageSize = 64 * 1024 * 1024
                task = ws
                ws.resume()
                try await serve(ws, onReady: { backoff.reset() })
            } catch HermesError.signInRequired {
                drop(HermesError.signInRequired)
                out.yield(.state(.signInRequired))
                loop = nil
                return
            } catch HermesError.signInDown {
                drop(HermesError.closed)
                if Task.isCancelled { break }
                out.yield(.state(.signInDown))
                await pause(backoff.next(limit: watched ? 5 : 30))
                continue
            } catch {}
            drop(HermesError.closed)
            if Task.isCancelled { break }
            out.yield(.state(.offline))
            // While someone is looking, a few seconds is the most they should wait.
            await pause(backoff.next(limit: watched ? 3 : 30))
        }
    }

    private func serve(_ ws: URLSessionWebSocketTask, onReady: () -> Void) async throws {
        let mine = generation
        lastInbound = .now
        // An address that accepts and then says nothing must not hold things up.
        let patience = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { await self?.giveUp(mine) }
        }
        defer { patience.cancel() }
        pinger = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { return }
                await self?.heartbeat(mine)
            }
        }
        defer {
            pinger?.cancel()
            pinger = nil
        }
        while true {
            let m = try await ws.receive()
            guard mine == generation else { return }
            lastInbound = .now
            let text: String
            switch m {
            case .string(let s): text = s
            case .data(let d): text = String(decoding: d, as: UTF8.self)
            @unknown default: continue
            }
            for f in WireFrame.decode(text) {
                switch f {
                case .event(let e):
                    if e.type == "gateway.ready", !online {
                        online = true
                        poked = false
                        patience.cancel()
                        onReady()
                        announce()
                        out.yield(.state(.online))
                    }
                    out.yield(.event(e))
                case .request(let q): out.yield(.question(q))
                case .response(let id, let r):
                    guard let c = waiting.removeValue(forKey: id) else { continue }
                    switch r {
                    case .ok(let v): c.resume(returning: v)
                    case .failed(let e): c.resume(throwing: e)
                    }
                case .ignored: break
                }
            }
        }
    }

    private func announce() {
        nextID += 1
        send([
            "jsonrpc": "2.0", "id": .string("cap\(nextID)"), "method": "client.capabilities",
            "params": ["server_requests": true, "client": ["name": "hermsight-ios", "version": "1.0"]],
        ])
    }

    private func giveUp(_ mine: Int) { if mine == generation, !online { drop(HermesError.closed) } }

    private func heartbeat(_ mine: Int) {
        guard mine == generation else { return }
        if ContinuousClock.now - lastInbound > .seconds(45) {
            drop(HermesError.closed)
            return
        }
        nextID += 1
        send(["jsonrpc": "2.0", "id": .string("hb\(nextID)"), "method": "ping", "params": [:]])
    }

    private func drop(_ error: Error) {
        generation += 1
        online = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let w = waiting
        waiting = [:]
        for c in w.values { c.resume(throwing: error) }
    }

    private func pause(_ d: Duration) async {
        if poked {
            poked = false
            try? await Task.sleep(for: .milliseconds(250))
            return
        }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: d)
            if !Task.isCancelled { await self?.retryNow() }
        }
        await withCheckedContinuation { wakeup = $0 }
        timer.cancel()
    }

    private func send(_ v: JSONValue) {
        guard let task else { return }
        let mine = generation
        task.send(.string(String(decoding: v.data(), as: UTF8.self))) { [weak self] error in
            if error != nil { Task { await self?.sendFailed(mine) } }
        }
    }

    private func sendFailed(_ mine: Int) { if mine == generation { drop(HermesError.closed) } }

    @discardableResult
    public func call(_ method: String, _ params: JSONValue = [:], timeout: TimeInterval = 30) async throws -> JSONValue
    {
        guard online, task != nil else { throw HermesError.closed }
        nextID += 1
        let id = "t\(nextID)"
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { await self?.expire(id, method) }
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            send(["jsonrpc": "2.0", "id": .string(id), "method": .string(method), "params": params])
        }
    }

    private func expire(_ id: String, _ method: String) {
        waiting.removeValue(forKey: id)?.resume(throwing: HermesError.timeout(method))
    }

    /// Throws unless the answer left this device, so an approval is never shown as given when it wasn't.
    public func answer(_ id: String, result: JSONValue) async throws {
        guard online, let task else { throw HermesError.closed }
        let mine = generation
        let reply: JSONValue = ["jsonrpc": "2.0", "id": .string(id), "result": result]
        do { try await task.send(.string(String(decoding: reply.data(), as: UTF8.self))) } catch {
            sendFailed(mine)
            throw HermesError.closed
        }
    }

    public func decline(_ id: String, code: Int, message: String) {
        send([
            "jsonrpc": "2.0", "id": .string(id), "error": ["code": .number(Double(code)), "message": .string(message)],
        ])
    }
}
