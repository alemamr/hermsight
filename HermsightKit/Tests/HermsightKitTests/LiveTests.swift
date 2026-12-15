import Foundation
import Testing

@testable import HermsightKit

/// End-to-end tests against a throwaway gateway. Skipped unless HERMSIGHT_LAB points at one; never point it at a real Hermes.
private let lab = ProcessInfo.processInfo.environment["HERMSIGHT_LAB"].flatMap(URL.init)

/// One sign-in for the whole run: Hermes allows ten attempts a minute.
private actor SharedLogin {
    static let shared = SharedLogin()
    var task: Task<HermesTokens, Error>?
    let store = MemoryTokenStore()
    func get() async throws -> MemoryTokenStore {
        if task == nil {
            task = Task { try await HermesSignIn(base: lab!).signIn(username: "tester", password: "lab-pass-1") }
            await store.save(try await task!.value)
        }
        return store
    }
}

@Suite(.serialized, .enabled(if: lab != nil)) struct LiveTests {
    func login() async throws -> (HermesAPI, MemoryTokenStore) {
        let s = try await SharedLogin.shared.get()
        return (HermesAPI(base: lab!, store: s), s)
    }

    actor Feed {
        var events: [GatewayEvent] = [], questions: [ServerQuestion] = [], states: [SocketState] = []
        func add(_ m: SocketMessage) {
            switch m {
            case .event(let e): events.append(e)
            case .question(let q): questions.append(q)
            case .state(let s): states.append(s)
            }
        }
    }

    func connect(_ api: HermesAPI) async throws -> (GatewaySocket, Feed) {
        let s = GatewaySocket(api: api)
        let f = Feed()
        Task { for await m in s.messages { await f.add(m) } }
        await s.start()
        try await until("online") { await f.states.last == .online }
        return (s, f)
    }

    func until(_ what: String, seconds: Double = 20, _ ok: () async -> Bool) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end {
            if await ok() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw HermesError.timeout(what)
    }

    func transcript(_ f: Feed, _ sid: String, _ snap: JSONValue) async -> Transcript {
        var t = Transcript()
        t.load(snap)
        for e in await f.events where e.sessionID == sid { t.apply(e) }
        for q in await f.questions where q.params["session_id"].string == sid { t.add(PendingPrompt(request: q)) }
        return t
    }

    @Test func probeAndBadPassword() async throws {
        let s = HermesSignIn(base: lab!)
        let p = try await s.probe()
        #expect(p.authRequired)
        #expect(p.providers.contains("basic"))
        await #expect(throws: HermesError.badCredentials) { try await s.signIn(username: "tester", password: "wrong") }
    }

    @Test func refreshIsSingleFlight() async throws {
        let (api, store) = try await login()
        var t = await store.load()!
        let old = t.refreshToken
        t.expiresAt = .distantPast
        await store.save(t)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for _ in 0..<6 {
                g.addTask {
                    _ = try await api.status()
                    _ = try await api.sessions(limit: 1)
                }
            }
            try await g.waitForAll()
        }
        #expect(await store.load()!.refreshToken != old)
    }

    @Test func chatStreamsStopsAndReloads() async throws {
        let (api, _) = try await login()
        let (s, f) = try await connect(api)
        let snap = try await s.call("session.create", ["source": "gui", "request_id": .string(UUID().uuidString)])
        let sid = try #require(snap["session_id"].string)
        let input = UUID().uuidString
        try await s.call(
            "prompt.submit", ["session_id": .string(sid), "text": "hello there", "input_id": .string(input)])
        // Retrying with the same id must not send twice.
        try await s.call(
            "prompt.submit", ["session_id": .string(sid), "text": "hello there", "input_id": .string(input)])
        try await until("reply") { await f.events.contains { $0.type == "message.complete" && $0.sessionID == sid } }
        try await Task.sleep(for: .seconds(1))
        var t = await transcript(f, sid, snap)
        #expect(!t.isRunning)
        #expect(!t.needsReplay, "events should be contiguous")
        #expect(
            t.items.filter {
                if case .assistant = $0.content { return true }
                return false
            }.count == 1)
        let again = try await s.call("session.resume", ["session_id": .string(sid), "display_projection": true])
        t = Transcript()
        t.load(again)
        #expect(t.items.count == 2, "\(t.items)")
        #expect(t.items.first?.id == input)

        try await s.call(
            "prompt.submit", ["session_id": .string(sid), "text": "SLOW one", "input_id": .string(UUID().uuidString)])
        try await until("delta") { await f.events.contains { $0.type == "message.delta" && $0.generation == 2 } }
        let mid = try await s.call("session.resume", ["session_id": .string(sid), "display_projection": true])
        t = Transcript()
        t.load(mid)
        #expect(t.isRunning)
        #expect(t.generation == 2)
        #expect(
            t.items.contains {
                if case .user(let x, _, _) = $0.content { return x == "SLOW one" }
                return false
            })
        try await s.call(
            "session.interrupt", ["session_id": .string(sid), "execution_generation": .number(Double(t.generation))])
        try await until("stop") {
            await f.events.contains { $0.type == "message.complete" && $0.payload["status"].string == "interrupted" }
        }
        await s.stop()
    }

    @Test func approvalsAndQuestions() async throws {
        let (api, _) = try await login()
        let (s, f) = try await connect(api)
        let snap = try await s.call("session.create", ["source": "gui", "request_id": .string(UUID().uuidString)])
        let sid = snap["session_id"].string!
        try await s.call(
            "prompt.submit",
            [
                "session_id": .string(sid), "text": "RUNCMD rm -rf /tmp/zzz_lab_none",
                "input_id": .string(UUID().uuidString),
            ])
        try await until("approval") { await transcript(f, sid, snap).prompts.first != nil }
        let p = await transcript(f, sid, snap).prompts[0]
        guard case .approval(let cmd, _, let choices) = p.kind, case .prompt(let g) = p.route else {
            Issue.record("shape \(p)")
            return
        }
        #expect(cmd.contains("rm -rf"))
        #expect(choices.contains("deny"))
        // A phone that opens the chat later must see the same request.
        var late = Transcript()
        late.load(try await s.call("session.resume", ["session_id": .string(sid), "display_projection": true]))
        #expect(late.prompts.first?.id == p.id)
        try await s.call(
            "approval.respond",
            [
                "session_id": .string(sid), "execution_generation": .number(Double(g)), "prompt_id": .string(p.id),
                "choice": "deny",
            ])
        try await until("done") { await f.events.contains { $0.type == "message.complete" } }
        #expect(await transcript(f, sid, snap).prompts.isEmpty)

        try await s.call(
            "prompt.submit",
            [
                "session_id": .string(sid), "text": "ASKME", "clarify_batch": true,
                "input_id": .string(UUID().uuidString),
            ])
        try await until("question") { await !f.questions.isEmpty }
        let q = await f.questions[0]
        try await s.answer(
            q.id,
            result: [
                "answers": [.init(stringLiteral: q.params["questions"][0]["qid"].string!): "Denver"],
                "outcome": "submitted",
            ])
        try await until("answered") { await f.events.filter { $0.type == "message.complete" }.count == 2 }
        await s.stop()
    }

    @Test func reconnectReplaysMissedEvents() async throws {
        let (api, _) = try await login()
        let (s, f) = try await connect(api)
        let snap = try await s.call("session.create", ["source": "gui", "request_id": .string(UUID().uuidString)])
        let sid = snap["session_id"].string!
        try await s.call(
            "prompt.submit",
            ["session_id": .string(sid), "text": "SLOW replay", "input_id": .string(UUID().uuidString)])
        try await until("delta") { await f.events.contains { $0.type == "message.delta" } }
        await s.stop()
        var t = await transcript(f, sid, snap)
        try await Task.sleep(for: .seconds(2))
        let (s2, f2) = try await connect(api)
        _ = try await s2.call("session.resume", ["session_id": .string(sid), "omit_messages": true])
        let r = try await s2.call(
            "session.events.since",
            ["session_id": .string(sid), "last_sequence": .number(Double(t.lastSeq)), "replay_epoch": .string(t.epoch)])
        #expect(r["snapshot_required"].bool == false)
        #expect((r["count"].int ?? 0) > 0)
        for e in r["events"].array ?? [] { if let e = GatewayEvent(e) { t.apply(e) } }
        try await until("end", seconds: 40) { await f2.events.contains { $0.type == "message.complete" } }
        for e in await f2.events where e.sessionID == sid { t.apply(e) }
        #expect(!t.needsReplay)
        let finals = t.items.compactMap { i -> String? in
            if case .assistant(let x, _) = i.content { return x }
            return nil
        }
        #expect(finals.count == 1)
        #expect(finals.first?.hasSuffix("That is all.") == true)
        await s2.stop()
    }

    @Test func boardsFilesAndCron() async throws {
        let (api, _) = try await login()
        try await api.makeDirectory("~/.hermes/hermsight")
        try await api.makeDirectory(BoardPrompts.directory)
        try await api.makeDirectory(BoardPrompts.directory)
        let path = BoardPrompts.directory + "/unit-test.json"
        try await api.writeText(path, BoardTests.json)
        #expect(
            try await api.list(BoardPrompts.directory).contains { $0.name == "unit-test.json" && $0.modified != nil })
        #expect(Board(id: "unit-test", json: try #require(try await api.readText(path))) != nil)
        #expect(try await api.readText(BoardPrompts.directory + "/nope.json") == nil)
        try await api.deleteFile(path)
        #expect(try await api.readText(path) == nil)
        // Bigger than Hermes shows at once, with characters of every width right where it would cut.
        let big = String(repeating: "aé完😀", count: 120_000)
        try await api.writeText(path, big)
        #expect(try await api.readText(path) == big)
        try await api.deleteFile(path)
        let j = try #require(try await api.createCron(name: "unit", prompt: "hi", schedule: "every 2h"))
        try await api.cron(j.id, "pause")
        #expect(try await api.cronJobs().first { $0.id == j.id }?.isPaused == true)
        try await api.updateCron(j.id, ["schedule": "every 5h"])
        _ = try await api.cronRuns(j.id)
        try await api.deleteCron(j.id)
        #expect(try await api.cronJobs().contains { $0.id == j.id } == false)
    }

    @Test func sessionListSearchRenameDelete() async throws {
        let (api, _) = try await login()
        let rows = try await api.sessions(limit: 5)
        let r = try #require(rows.first)
        try await api.updateSession(r.id, ["title": "Renamed by test"])
        #expect(try await api.sessions(limit: 5).first { $0.id == r.id }?.title == "Renamed by test")
        try await api.updateSession(r.id, ["pinned": true])
        #expect(try await api.sessions(limit: 5).first { $0.id == r.id }?.pinned == true)
        _ = try await api.searchSessions("hello")
        try await api.deleteSession(r.id)
        #expect(try await api.sessions(limit: 20).contains { $0.id == r.id } == false)
    }

    @Test func systemScreens() async throws {
        let (api, _) = try await login()
        #expect(try await api.skills().isEmpty == false)
        _ = try await api.systemStats()
        _ = try await api.usage(days: 7)
    }

    @Test func playbookStepsRunInOrder() async throws {
        let (api, _) = try await login()
        let (s, f) = try await connect(api)
        let snap = try await s.call("session.create", ["source": "gui", "request_id": .string(UUID().uuidString)])
        let sid = snap["session_id"].string!
        for t in ["step one", "step two", "step three"] {
            try await s.call(
                "prompt.submit",
                ["session_id": .string(sid), "text": .string(t), "input_id": .string(UUID().uuidString.lowercased())])
        }
        try await until("three replies", seconds: 60) {
            await f.events.filter { $0.type == "message.complete" && $0.sessionID == sid }.count >= 3
        }
        try await Task.sleep(for: .seconds(1))
        var t = Transcript()
        t.load(try await s.call("session.resume", ["session_id": .string(sid), "display_projection": true]))
        let shape = t.items.map { i -> String in
            switch i.content {
            case .user(let x, _, _): x
            case .assistant: "A"
            default: "?"
            }
        }
        #expect(shape == ["step one", "A", "step two", "A", "step three", "A"], "\(shape)")
        await s.stop()
    }

    @Test func sharingTwiceArrivesOnce() async throws {
        let (api, store) = try await login()
        let full = await store.load()!
        print("access token lasts \(Int(full.expiresAt.timeIntervalSinceNow)) s more")
        let pass = SharePass(base: lab!, tokens: full)
        #expect(pass.tokens.refreshToken.isEmpty)
        #expect(pass.usable)
        let dot = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let c = Capture(
            steps: ["shared thing", "and then this"],
            files: [
                .init(name: "dot.png", mime: "image/png", file: "x"),
                .init(name: "a.txt", mime: "text/plain", file: "y"),
            ])
        let data: @Sendable (Capture.File) -> Data? = { $0.file == "x" ? dot : Data("hello".utf8) }
        try await CaptureSender.send(c, pass: pass, data: data)
        try await CaptureSender.send(c, pass: pass, data: data)
        try await Task.sleep(for: .seconds(4))
        let (s, _) = try await connect(api)
        let snap = try await s.call("session.create", ["source": "gui", "request_id": .string(c.requestID)])
        var t = Transcript()
        t.load(try await s.call("session.resume", ["session_id": snap["session_id"], "display_projection": true]))
        let users = t.items.compactMap { i -> String? in
            if case .user(let x, _, _) = i.content { return x }
            return nil
        }
        #expect(users.count == 2, "\(users)")
        #expect(users.first?.hasPrefix("shared thing") == true)
        #expect(users.last == "and then this")
        await s.stop()
        var stale = pass
        stale.tokens.expiresAt = .now
        #expect(!stale.usable)
        await #expect(throws: (any Error).self) {
            try await CaptureSender.send(Capture(steps: ["x"]), pass: stale, seconds: 3) { _ in nil }
        }
        #expect(
            await store.load()?.refreshToken == full.refreshToken, "the share sheet must never use up the app's sign-in"
        )
    }

    /// The phone writes a rule, Hermes changes a board, and the Mac's plugin notices on its own.
    @Test func macSendsBoardAlerts() async throws {
        let (api, _) = try await login()
        guard try await api.readText("~/.hermes/hermsight/bridge.json") != nil else { return }
        let id = "alert-" + UUID().uuidString.prefix(6).lowercased()
        let path = "~/.hermes/hermsight/boards/\(id).json"
        try await api.makeDirectory("~/.hermes/hermsight")
        try await api.makeDirectory("~/.hermes/hermsight/boards")
        func put(_ price: String, _ n: Int) async throws {
            try await api.writeText(
                path,
                "{\"title\":\"Prices\",\"updated_at\":\(1_800_000_000 + n),\"widgets\":[{\"id\":\"k\",\"type\":\"stats\",\"items\":[{\"label\":\"Best\",\"value\":\"\(price)\"}]}]}"
            )
        }
        var st = ProState()
        let on = WatchRule(
            board: id, boardTitle: "Prices", kind: .below, widget: "k", item: "Best", field: "value", number: 1000)
        let off = WatchRule(board: id, boardTitle: "Prices", kind: .changed, enabled: false)
        st.rules = [on, off]
        try await put("$1,200", 0)
        try await api.writeText(
            "~/.hermes/hermsight/app.json", String(decoding: try #require(st.forComputer()).data(), as: UTF8.self))
        try await Task.sleep(for: .seconds(14))
        try await put("$950", 60)
        var hits: [InboxEvent] = []
        try await until("the Mac to notice", seconds: 30) {
            hits = InboxEvent.parseLog((try? await api.readText("~/.hermes/hermsight/inbox.jsonl")) ?? "").filter {
                $0.boardID == id
            }
            return !hits.isEmpty
        }
        #expect(hits.map(\.body) == ["Best: $950"], "only the rule that is switched on")
        #expect(hits.first?.kind == .board)
        // The phone works out the same id, so the two can never both tell you.
        let a = Board(
            id: id,
            json:
                "{\"updated_at\":1800000000,\"widgets\":[{\"id\":\"k\",\"type\":\"stats\",\"items\":[{\"label\":\"Best\",\"value\":\"$1,200\"}]}]}"
        )
        let b = Board(id: id, json: try await api.readText(path)!)!
        #expect(on.hits(from: a, to: b).first?.id == hits.first?.id)
        try await api.deleteFile(path)
    }

    /// The same thing `hermes hermsight` does on the computer, then what the phone does with it.
    @Test func pairingCodeWorksOnce() async throws {
        let flow = HermesSignIn(base: lab!)
        let verifier = PKCE.verifier()
        let state = PKCE.verifier()
        var q = URLComponents()
        q.queryItems = [
            .init(name: "provider", value: "basic"),
            .init(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "redirect_uri", value: HermesSignIn.redirect), .init(name: "state", value: state),
        ]
        let (_, _, h) = try await flow.send("GET", "/auth/native/authorize?" + q.percentEncodedQuery!)
        let cookie = h.value(forHTTPHeaderField: "Set-Cookie")!.split(separator: ";")[0]
        let (_, b, _) = try await flow.send(
            "POST", "/auth/password-login",
            body: ["provider": "basic", "username": "tester", "password": "lab-pass-1"],
            headers: ["Cookie": String(cookie)])
        let code = URLComponents(string: try JSONValue.parse(b)["next"].string!)!.queryItems!.first {
            $0.name == "code"
        }!.value!
        let link = try #require(
            PairLink("handheldforhermes://pair?u=\(lab!.absoluteString)&c=\(code)&k=\(verifier)&n=tester"))
        let t = try await flow.redeem(link)
        #expect(!t.refreshToken.isEmpty)
        let api = HermesAPI(base: lab!, store: MemoryTokenStore(t))
        _ = try await api.sessions(limit: 1)
        await #expect(throws: HermesError.codeExpired) { _ = try await flow.redeem(link) }
    }

    @Test func managesHermes() async throws {
        let (api, _) = try await login()
        let tools = try await api.toolsets()
        #expect(tools.count > 10 && tools.contains { $0.name == "web" })
        let t = try #require(tools.first { $0.name == "tts" || $0.name == "vision" })
        try await api.setToolset(t.name, on: !t.enabled)
        #expect(try await api.toolsets().first { $0.id == t.id }?.enabled == !t.enabled)
        try await api.setToolset(t.name, on: t.enabled)

        let plugins = try await api.plugins()
        #expect(plugins.contains { $0.name == "hermsight-push" && $0.enabled })
        #expect(try await !api.serverCatalog().isEmpty)
        try await api.addServer(name: "lab-notes", url: "http://127.0.0.1:9/mcp", signIn: false, token: "")
        #expect(try await api.servers().contains { $0.name == "lab-notes" && $0.enabled })
        try await api.setServer("lab-notes", on: false)
        #expect(try await api.servers().first { $0.name == "lab-notes" }?.enabled == false)
        #expect(try await api.testServer("lab-notes")["ok"].bool == false)
        try await api.removeServer("lab-notes")
        #expect(try await !api.servers().contains { $0.name == "lab-notes" })

        #expect(try await api.channels().contains { $0.id == "telegram" && !$0.keys.isEmpty })
        let r = try await api.testChannel("telegram")
        #expect(!r.ok && !r.message.isEmpty)

        let who = try await api.currentProfile()
        let before = try await api.personality(who)
        try await api.setPersonality(who, before + "\nBe kind.")
        #expect(try await api.personality(who).hasSuffix("Be kind."))
        try await api.setPersonality(who, before)

        let b = try #require(try await api.blueprints().first { $0.id == "morning-brief" })
        var v = Dictionary(b.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
        v["deliver"] = "local"
        let had = Set(try await api.cronJobs().map(\.id))
        try await api.start(b, values: v)
        let new = try await api.cronJobs().filter { !had.contains($0.id) }
        #expect(new.count == 1)
        for j in new { try await api.deleteCron(j.id) }

        try await api.makeDirectory("~/.hermes/memories")
        try await api.writeText("~/.hermes/memories/USER.md", "Likes tea.\n§\nWorks nights.\n")
        let notes = try await api.memories()
        #expect(notes.map(\.text).contains("Likes tea.") && notes.allSatisfy(\.aboutYou))
        let tea = try #require(notes.first { $0.text == "Likes tea." })
        try await api.rewrite(tea, "Likes green tea.")
        #expect(try await api.memories().contains { $0.text == "Likes green tea." })
        // The old note no longer says that, so it must not be touched.
        await #expect(throws: HermesError.self) { try await api.forget(tea) }
        for m in try await api.memories() where m.text == "Works nights." { try await api.forget(m) }
        #expect(try await api.memories().map(\.text) == ["Likes green tea."])
        try await api.deleteFile("~/.hermes/memories/USER.md")

        #expect(try await api.updateCheck()["current_version"].string != nil)
        let name = try #require(try await api.checkUp())
        var last = try await api.action(name)
        for _ in 0..<60 where last.running {
            try await Task.sleep(for: .seconds(1))
            last = try await api.action(name)
        }
        #expect(!last.running && !last.lines.isEmpty && !last.lines.joined().contains("\u{1B}"))
    }

    /// Hermes itself adds a goal to the app, and the app takes it over without either losing anything.
    @Test func hermesUsesTheApp() async throws {
        let (api, _) = try await login()
        let (s, f) = try await connect(api)
        defer { Task { await s.stop() } }
        try await api.makeDirectory("~/.hermes/hermsight")
        try await api.makeDirectory(BoardPrompts.directory)
        let board =
            #"{"title":"Jobs","widgets":[{"id":"t","type":"table","columns":[{"key":"c"}],"rows":[{"id":"a","c":"A"}]}]}"#
        try await api.writeText(BoardPrompts.directory + "/lab-jobs.json", board)
        let made = try await s.call("session.create", ["source": "gui", "request_id": .string(UUID().uuidString)])
        let sid = try #require(made["session_id"].string)
        let ask =
            #"TOOL tool_call {"name":"phone_save","arguments":{"kind":"goal","title":"Lab goal","board":"lab-jobs","metric":"rows/t","target":5}}"#
        _ = try await s.call(
            "prompt.submit", ["session_id": .string(sid), "text": .string(ask), "input_id": .string(UUID().uuidString)])
        try await until("the goal") {
            await f.events.contains {
                $0.type == "tool.complete" && $0.payload["name"].string == "phone_save"
            }
        }
        let text = try #require(try await api.readText("~/.hermes/hermsight/from-hermes.json"))
        let theirs = try #require(ProState.decode(text))
        #expect(theirs.goals.contains { $0.title == "Lab goal" && $0.target == 5 && $0.period == .total })
        try? await api.deleteFile("~/.hermes/hermsight/from-hermes.json")
        try? await api.deleteFile(BoardPrompts.directory + "/lab-jobs.json")
    }

    @Test func doctorSaysItWorks() async {
        #expect(await Doctor.examine(lab!).isOK)
        #expect(await Doctor.examine(URL(string: "http://127.0.0.1:9")!, timeout: 3) == .asleep)
    }

    /// The network changing under a live connection, and under one that hasn't been made yet.
    @Test func comesBackAfterTheNetworkChanges() async throws {
        let (api, _) = try await login()
        let (s, f) = try await connect(api)
        for _ in 0..<5 { await s.networkChanged() }
        #expect(await f.states.last == .online, "a healthy connection is checked, not dropped")
        await s.stop()
        try await until("offline") { await f.states.last == .offline }
        let s2 = GatewaySocket(api: api)
        let f2 = Feed()
        Task { for await m in s2.messages { await f2.add(m) } }
        await s2.start()
        for _ in 0..<8 {
            await s2.networkChanged()
            try await Task.sleep(for: .milliseconds(30))
        }
        try await until("online after changes while connecting", seconds: 10) { await f2.states.last == .online }
        _ = try await s2.call("ping")
        await s2.stop()
    }

    @Test func aSilentServerDoesNotHoldThingsUp() async throws {
        // Accepts the connection and never answers.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        a.sin_port = 0
        _ = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        listen(fd, 8)
        var b = sockaddr_in()
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &b) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &n) }
        }
        defer { close(fd) }
        let port = UInt16(bigEndian: b.sin_port)
        let t = HermesTokens(accessToken: "x", refreshToken: "", provider: "", userID: "", expiresAt: .distantFuture)
        let s = GatewaySocket(
            api: HermesAPI(base: URL(string: "http://127.0.0.1:\(port)")!, store: MemoryTokenStore(t)))
        let f = Feed()
        Task { for await m in s.messages { await f.add(m) } }
        await s.start()
        try await until("giving up", seconds: 32) { await f.states.contains(.offline) }
        await s.stop()
    }
}
