import Foundation
import Network
import Testing

@testable import HermsightKit

private let lab = ProcessInfo.processInfo.environment["HERMSIGHT_LAB"].flatMap(URL.init)
private let labHome = ProcessInfo.processInfo.environment["HERMSIGHT_LAB_HOME"] ?? ""

/// Stands between the app and Hermes, and on `freeze()` does to every open connection what iOS does to a sleeping
/// app's: the connection stays open on both ends and nothing more gets through. New connections work as before.
private final class Sleeper: @unchecked Sendable {
    private let listener: NWListener
    private let target: NWEndpoint
    private let lock = NSLock()
    private var frozen: Set<ObjectIdentifier> = []
    private var open: [NWConnection] = []
    var base: URL { URL(string: "http://lab.localhost:\(listener.port?.rawValue ?? 0)")! }

    init(to url: URL) async throws {
        target = .hostPort(host: "127.0.0.1", port: .init(rawValue: UInt16(url.port ?? 80))!)
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let ready = AsyncStream<Void> { go in
            listener.stateUpdateHandler = { if case .ready = $0 { go.finish() } }
        }
        listener.start(queue: .global())
        for await _ in ready {}
    }

    deinit {
        listener.cancel()
        for c in open { c.cancel() }
    }

    func freeze() {
        lock.lock()
        frozen.formUnion(open.map(ObjectIdentifier.init))
        lock.unlock()
    }

    private func isFrozen(_ c: NWConnection) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return frozen.contains(ObjectIdentifier(c))
    }

    private func accept(_ inside: NWConnection) {
        let outside = NWConnection(to: target, using: .tcp)
        lock.lock()
        open.append(inside)
        lock.unlock()
        inside.start(queue: .global())
        outside.start(queue: .global())
        pipe(inside, outside, key: inside)
        pipe(outside, inside, key: inside)
    }

    private func pipe(_ from: NWConnection, _ to: NWConnection, key: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty, !self.isFrozen(key) { to.send(content: data, completion: .idempotent) }
            if done || error != nil {
                if !self.isFrozen(key) { to.cancel() }
                return
            }
            self.pipe(from, to, key: key)
        }
    }
}

/// Every approval Hermes asks on one connection, as they come.
private actor Asks {
    var seen: [String: (String, Int)] = [:]
    func add(_ sid: String, _ prompt: String, _ generation: Int) { seen[sid] = (prompt, generation) }
    func of(_ sid: String) -> (String, Int)? { seen[sid] }
}

@Suite(.serialized, .enabled(if: lab != nil && !labHome.isEmpty)) struct AlertAnswerTests {
    /// Signed in through the sleeper, with every approval it is asked noted.
    private func open() async throws -> (GatewaySocket, Sleeper, Asks) {
        let sleeper = try await Sleeper(to: lab!)
        let store = MemoryTokenStore()
        await store.save(try await HermesSignIn(base: lab!).signIn(username: "tester", password: "lab-pass-1"))
        let socket = GatewaySocket(api: HermesAPI(base: sleeper.base, store: store))
        let asks = Asks()
        Task {
            for await m in socket.messages {
                if case .event(let e) = m, e.type == "approval.request", let id = e.payload["prompt_id"].string {
                    await asks.add(e.sessionID, id, e.payload["execution_generation"].int ?? 0)
                }
            }
        }
        await socket.start()
        let end = Date(timeIntervalSinceNow: 20)
        while await !socket.isOnline, Date.now < end { try await Task.sleep(for: .milliseconds(100)) }
        return (socket, sleeper, asks)
    }

    private func chat(_ socket: GatewaySocket, _ text: String) async throws -> String {
        let snap = try await socket.call("session.create", ["source": "gui", "request_id": .string(UUID().uuidString)])
        let sid = snap["session_id"].string ?? ""
        _ = try await socket.call(
            "prompt.submit",
            [
                "session_id": .string(sid), "input_id": .string(UUID().uuidString), "clarify_batch": true,
                "text": .string(text),
            ])
        return sid
    }

    /// A chat that asks to delete a folder, once Hermes is waiting for the answer.
    private func asking(_ socket: GatewaySocket, _ asks: Asks, _ folder: String) async throws -> (String, String, Int) {
        try FileManager.default.createDirectory(
            atPath: labHome + "/Downloads/" + folder, withIntermediateDirectories: true)
        let sid = try await chat(socket, "Clean up. DO RUN rm -rf ~/Downloads/\(folder) ;; SAY Gone.")
        let end = Date(timeIntervalSinceNow: 30)
        while Date.now < end {
            if let (p, g) = await asks.of(sid) { return (sid, p, g) }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HermesError.timeout("approval")
    }

    private func gone(_ folder: String, within seconds: Double) async -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date.now < end {
            if !FileManager.default.fileExists(atPath: labHome + "/Downloads/" + folder) { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// What the owner's iPhone did: the app slept, iOS closed its connection without a word, Allow was tapped on the
    /// Lock Screen. The answer must still reach Hermes, and quickly.
    @Test func allowFromTheLockScreenGetsThroughAfterIOSClosedTheConnection() async throws {
        let (socket, sleeper, asks) = try await open()
        let (sid, prompt, generation) = try await asking(socket, asks, "sleep-allow")
        sleeper.freeze()
        let started = Date.now
        try await AlertAnswer.send(socket, session: sid, prompt: prompt, generation: generation, choice: "once")
        #expect(Date.now.timeIntervalSince(started) < 10, "answered in seconds, not after timeouts")
        #expect(await gone("sleep-allow", within: 20), "Hermes ran the command it was allowed to")
        await socket.stop()
    }

    /// The app as it was: it trusted the connection it had. This is the failure the owner saw, kept so it can't
    /// come back unnoticed.
    @Test func trustingTheOldConnectionIsWhatFailed() async throws {
        let (socket, sleeper, asks) = try await open()
        let (sid, prompt, generation) = try await asking(socket, asks, "sleep-old")
        sleeper.freeze()
        await #expect(throws: AlertAnswer.Failed.self) {
            try await AlertAnswer.send(
                socket, session: sid, prompt: prompt, generation: generation, choice: "deny", fresh: false,
                budget: 7, retries: false)
        }
        await socket.stop()
    }

    /// Allow on one alert, then on another a few seconds later: one new connection serves both, and neither answer
    /// pulls down the connection the other is using.
    @Test func twoAnswersAFewSecondsApartBothGetThrough() async throws {
        let (socket, sleeper, asks) = try await open()
        let (s1, p1, g1) = try await asking(socket, asks, "sleep-two-a")
        let (s2, p2, g2) = try await asking(socket, asks, "sleep-two-b")
        sleeper.freeze()
        async let first: Void = AlertAnswer.send(socket, session: s1, prompt: p1, generation: g1, choice: "once")
        try await Task.sleep(for: .seconds(2))
        async let second: Void = AlertAnswer.send(socket, session: s2, prompt: p2, generation: g2, choice: "once")
        _ = try await (first, second)
        #expect(await socket.restarts == 1, "one new connection, not one each")
        let a = await gone("sleep-two-a", within: 20)
        let b = await gone("sleep-two-b", within: 20)
        #expect(a && b, "both commands ran")
        await socket.stop()
    }

    /// Answering an alert with the app open must not pull down the connection a running chat is streaming on.
    @Test func anAnswerWithTheAppOpenLeavesARunningChatAlone() async throws {
        let (socket, sleeper, asks) = try await open()
        defer { withExtendedLifetime(sleeper) {} }
        _ = try await chat(socket, "Keep going. DO RUN sleep 12 ;; SAY Still here.")
        let (sid, prompt, generation) = try await asking(socket, asks, "open-answer")
        let before = await socket.connections
        try await AlertAnswer.send(
            socket, session: sid, prompt: prompt, generation: generation, choice: "once", fresh: false)
        #expect(await gone("open-answer", within: 20), "the answer went through")
        let after = await socket.connections
        let restarts = await socket.restarts
        #expect(after == before && restarts == 0, "the same connection, never dropped")
        #expect(await socket.isOnline)
        await socket.stop()
    }
}
