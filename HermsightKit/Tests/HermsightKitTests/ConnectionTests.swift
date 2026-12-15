import Foundation
import Network
import Testing

@testable import HermsightKit

/// A web server on this machine that answers as a test tells it to.
private final class StubServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var seen: [String] = []
    private let answer: @Sendable (String) -> (status: String, headers: [String], body: String, delay: Double)

    var requests: [String] { lock.withLock { seen } }
    var base: URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }

    init(
        _ answer: @escaping @Sendable (String) -> (status: String, headers: [String], body: String, delay: Double)
    ) async throws {
        self.answer = answer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        let (ready, go) = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { if case .ready = $0 { go.finish() } }
        listener.start(queue: .global())
        for await _ in ready {}
    }

    deinit { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global())
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data else { return }
            let line = String(decoding: data, as: UTF8.self).split(separator: "\r\n").first.map(String.init) ?? ""
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            lock.withLock { self.seen.append(path) }
            let a = answer(path)
            let head =
                (["HTTP/1.1 \(a.status)", "Content-Length: \(a.body.utf8.count)", "Connection: close"] + a.headers)
                .joined(separator: "\r\n")
            DispatchQueue.global().asyncAfter(deadline: .now() + a.delay) {
                c.send(
                    content: Data((head + "\r\n\r\n" + a.body).utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }
}

struct ConnectionTests {
    private func tokens(_ access: String, expires: Double) -> HermesTokens {
        HermesTokens(
            accessToken: access, refreshToken: "r-" + access, provider: "basic", userID: "u",
            expiresAt: Date(timeIntervalSinceNow: expires))
    }

    @Test func aRedirectNeverCarriesTheSignInElsewhere() async throws {
        let other = try await StubServer { _ in ("200 OK", [], "{}", 0) }
        let target = other.base.absoluteString
        let mine = try await StubServer { _ in ("307 Temporary Redirect", ["Location: \(target)/steal"], "", 0) }
        let api = HermesAPI(base: mine.base, store: MemoryTokenStore(tokens("a", expires: 3600)))
        await #expect(throws: HermesError.self) { try await api.call("POST", "/api/fs/write-text", body: ["x": 1]) }
        #expect(mine.requests == ["/api/fs/write-text"])
        #expect(other.requests.isEmpty)
    }

    @Test func aTokenRenewedWhileSigningOutIsNotKept() async throws {
        let server = try await StubServer { path in
            path.contains("refresh")
                ? ("200 OK", ["Content-Type: application/json"], #"{"access_token":"new","refresh_token":"n"}"#, 0.4)
                : ("200 OK", [], "{}", 0)
        }
        let store = MemoryTokenStore(tokens("old", expires: 1))
        let api = HermesAPI(base: server.base, store: store)
        let call = Task { try await api.call("GET", "/api/status") }
        try await Task.sleep(for: .milliseconds(150))
        await api.close()
        _ = await call.result
        try await Task.sleep(for: .milliseconds(500))
        #expect(await store.load()?.accessToken == "old")
        #expect(server.requests == ["/auth/native/refresh"])
    }

    @Test func manyCallsRenewTheTokenOnce() async throws {
        let server = try await StubServer { path in
            path.contains("refresh")
                ? (
                    "200 OK", [], #"{"access_token":"new","refresh_token":"n","expires_at":"2099-01-01T00:00:00Z"}"#,
                    0.1
                )
                : ("200 OK", [], "{}", 0)
        }
        let api = HermesAPI(base: server.base, store: MemoryTokenStore(tokens("old", expires: 1)))
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<20 { g.addTask { _ = try? await api.call("GET", "/api/status") } }
        }
        #expect(server.requests.filter { $0.contains("refresh") }.count == 1)
        #expect(server.requests.filter { $0.contains("status") }.count == 20)
    }

    @Test func aFileCutShortIsReadWhole() async throws {
        let server = try await StubServer { path in
            path.hasPrefix("/api/fs/download")
                ? ("200 OK", [], "the whole file", 0)
                : ("200 OK", [], #"{"text":"the wh","truncated":true}"#, 0)
        }
        let api = HermesAPI(base: server.base, store: MemoryTokenStore(tokens("a", expires: 3600)))
        #expect(try await api.readText("~/x.json") == "the whole file")
    }

    @Test func nothingGoesOutAfterClosing() async throws {
        let server = try await StubServer { _ in ("200 OK", [], "{}", 0) }
        let api = HermesAPI(base: server.base, store: MemoryTokenStore(tokens("a", expires: 3600)))
        await api.close()
        await #expect(throws: CancellationError.self) { try await api.call("GET", "/api/status") }
        #expect(server.requests.isEmpty)
    }

    @Test func anApprovalThatCannotBeSentSaysSo() async throws {
        let server = try await StubServer { _ in ("503 Service Unavailable", [], "", 0) }
        let api = HermesAPI(base: server.base, store: MemoryTokenStore(tokens("a", expires: 3600)))
        let socket = GatewaySocket(api: api)
        await #expect(throws: HermesError.closed) { try await socket.answer("1", result: ["choice": "once"]) }
        await socket.start()
        await #expect(throws: HermesError.closed) { try await socket.answer("1", result: ["choice": "once"]) }
        await socket.stop()
    }

    @Test func startingAndStoppingQuicklyLeavesNothingBehind() async throws {
        let server = try await StubServer { _ in ("503 Service Unavailable", [], "", 0) }
        for _ in 0..<20 {
            let api = HermesAPI(base: server.base, store: MemoryTokenStore(tokens("a", expires: 3600)))
            var socket: GatewaySocket? = GatewaySocket(api: api)
            weak let gone = socket
            await socket?.start()
            await socket?.retryNow()
            await socket?.networkChanged()
            await socket?.stop()
            await api.close()
            socket = nil
            for _ in 0..<100 where gone != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(gone == nil)
        }
    }
}
