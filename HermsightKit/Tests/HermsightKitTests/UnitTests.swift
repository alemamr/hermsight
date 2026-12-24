import CryptoKit
import Foundation
import Testing
import UserNotifications

@testable import HermsightKit

private func ev(
    _ type: String, _ payload: JSONValue = [:], seq: Int? = nil, epoch: String? = "E", gen: Int? = nil
) -> GatewayEvent {
    GatewayEvent(
        type: type, sessionID: "s", payload: payload, seq: seq, epoch: seq == nil ? nil : epoch, generation: gen)
}

private func texts(_ t: Transcript) -> [String] {
    t.items.map {
        switch $0.content {
        case .user(let s, _, _): "U:" + s
        case .assistant(let s, _): "A:" + s
        case .tool(let r): "T:" + r.name
        case .notice(let s, _): "N:" + s
        case .thought(let s, _): "K:" + s
        case .command(let s, _): "C:" + s
        case .aside(_, let s, _): "B:" + s
        case .decision(let d): "D:" + d.prompt
        }
    }
}

@Suite struct AddressTests {
    @Test(arguments: [
        ("my-mac.tail0000.ts.net:44300", "https://my-mac.tail0000.ts.net:44300"),
        ("https://x.ts.net:44300/chat/abc?y=1", "https://x.ts.net:44300"),
        (" localhost:9120 ", "http://localhost:9120"),
        ("http://100.64.0.9:9120/", "http://100.64.0.9:9120"), ("192.168.1.4:9120", "http://192.168.1.4:9120"),
    ]) func normalizes(_ raw: String, _ want: String) { #expect(ServerAddress.normalize(raw)?.absoluteString == want) }
    @Test(arguments: ["", "http://example.com", "ftp://x", "https://user:pw@x.com", "http://8.8.8.8"]) func refuses(
        _ raw: String
    ) { #expect(ServerAddress.normalize(raw) == nil) }
    @Test func pkceVector() {
        #expect(
            PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
                == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
}

@Suite struct WireTests {
    @Test func batchedLines() {
        let f = WireFrame.decode(
            "{\"method\":\"event\",\"params\":{\"type\":\"a\"}}\n{\"id\":\"t1\",\"result\":{\"x\":1}}\nnot json\n{\"id\":2,\"error\":{\"code\":-1,\"message\":\"no\",\"data\":{\"reason\":\"r\"}}}\n{\"id\":\"srq\",\"method\":\"clarify\",\"params\":{}}"
        )
        #expect(f.count == 4)
        #expect(f[1] == .response(id: "t1", .ok(["x": 1])))
        #expect(f[2] == .response(id: "2", .failed(.rpc(code: -1, reason: "r", message: "no"))))
        if case .request(let q) = f[3] { #expect(q.method == "clarify") } else { Issue.record("not a request") }
    }

    @Test func backoffGrowsAndCaps() {
        var b = Backoff()
        let d = (0..<10).map { _ in b.next(random: 1) }
        #expect(d[0] == .milliseconds(500))
        #expect(d[1] == .seconds(1))
        #expect(d[9] == .seconds(30))
        b.reset()
        #expect(b.next(random: 1) == .milliseconds(500))
    }

    @Test func jsonRoundTrip() throws {
        let s = #"{"a":[1,2.5,true,null,"é😀"],"b":{"c":9007199254740991}}"#
        #expect(try JSONValue.parse(JSONValue.parse(s).data()) == JSONValue.parse(s))
    }

    @Test func dates() {
        #expect(HermesDate.parse(1_796_192_201.5) != nil)
        for s in [
            "2026-12-02T06:12:07.377201+00:00", "2026-12-02T06:12:07Z", "2026-12-02T01:16:55.715027-05:00",
            "2026-12-02",
        ] { #expect(HermesDate.parse(.string(s)) != nil, "\(s)") }
        #expect(HermesDate.parse("soon") == nil)
    }
}

@Suite struct TranscriptTests {
    @Test func streamsAndCompletes() {
        var t = Transcript()
        t.apply(ev("message.start", seq: 1, gen: 1))
        t.apply(ev("message.delta", ["text": "Hel", "turn_id": "x", "segment": 0, "offset": 0], seq: 2))
        t.apply(ev("message.delta", ["text": "lo 👋", "turn_id": "x", "segment": 0, "offset": 3], seq: 3))
        #expect(texts(t) == ["A:Hello 👋"])
        #expect(t.isRunning)
        t.apply(ev("message.complete", ["text": "Hello 👋", "status": "complete"], seq: 4))
        #expect(texts(t) == ["A:Hello 👋"])
        #expect(!t.isRunning)
        #expect(t.generation == 1)
    }

    @Test func ignoresReplayedEvents() {
        var t = Transcript()
        let d = ev("message.delta", ["text": "Hi", "turn_id": "x", "segment": 0, "offset": 0], seq: 1)
        t.apply(d)
        t.apply(d)
        #expect(texts(t) == ["A:Hi"])
    }

    @Test func overlappingOffsetsDontDuplicate() {
        var t = Transcript()
        t.apply(ev("message.delta", ["text": "é😀ab", "turn_id": "x", "segment": 0, "offset": 0], seq: 1))
        t.apply(ev("message.delta", ["text": "abcd", "turn_id": "x", "segment": 0, "offset": 2], seq: 2))
        #expect(texts(t) == ["A:é😀abcd"])
    }

    @Test func gapAsksForReplay() {
        var t = Transcript()
        t.apply(ev("message.start", seq: 1))
        t.apply(ev("session.usage", seq: 5))
        #expect(t.needsReplay)
        t.replayed(upTo: 6, epoch: "E")
        #expect(!t.needsReplay)
        #expect(t.lastSeq == 6)
    }

    @Test func newEpochAsksForReload() {
        var t = Transcript()
        t.load(["last_sequence": 9, "replay_epoch": "E"])
        t.apply(ev("message.start", seq: 1, epoch: "F"))
        #expect(t.needsReplay)
    }

    @Test func toolsSplitSegments() {
        var t = Transcript()
        t.apply(ev("message.delta", ["text": "Looking", "turn_id": "x", "segment": 0, "offset": 0], seq: 1))
        t.apply(ev("tool.start", ["tool_id": "c1", "name": "terminal", "args": ["command": "ls"]], seq: 2))
        t.apply(ev("tool.complete", ["tool_id": "c1", "name": "terminal", "result": "{\"exit_code\":1}"], seq: 3))
        t.apply(ev("message.delta", ["text": "Done", "turn_id": "x", "segment": 1, "offset": 0], seq: 4))
        t.apply(ev("message.complete", ["text": "Done", "status": "complete"], seq: 5))
        #expect(texts(t) == ["A:Looking", "T:terminal", "A:Done"])
        if case .tool(let r) = t.items[1].content {
            #expect(r.state == .failed)
            #expect(r.detail == "ls")
        }
    }

    @Test func completeWithoutDeltasAddsText() {
        var t = Transcript()
        t.apply(ev("message.complete", ["text": "Yo", "status": "complete"], seq: 1))
        #expect(texts(t) == ["A:Yo"])
    }

    @Test func localSendSurvivesReloadThenMerges() {
        var t = Transcript()
        t.addLocal(id: "u1", text: "hey", attachments: [], date: .now)
        t.load(["messages": [], "last_sequence": 0, "replay_epoch": "E"])
        #expect(texts(t) == ["U:hey"])
        t.load([
            "display_messages": [
                ["role": "user", "text": "hey", "row_id": 4, "display_metadata": ["submission_id": "u1"]]
            ], "replay_epoch": "E",
        ])
        #expect(texts(t) == ["U:hey"])
        #expect(t.items[0].id == "u1")
    }

    @Test func pendingFromAnotherDevice() {
        var t = Transcript()
        t.apply(
            ev("session.info", ["pending": [["input_id": "z", "text": "from the Mac", "status": "started"]]], seq: 1))
        t.apply(
            ev("session.info", ["pending": [["input_id": "z", "text": "from the Mac", "status": "started"]]], seq: 2))
        #expect(texts(t) == ["U:from the Mac"])
    }

    // Alex and Sam saw a helper's return message, which Hermes queues in the person's place, as their own bubble.
    @Test func aHelpersReturnArrivingLiveIsNeverThePersonsOwnMessage() {
        var t = Transcript()
        let note =
            "[ASYNC DELEGATION BATCH COMPLETE — deleg_0940adad]\n2 subagent(s) finished. delegate_task results: the backup is checked."
        t.apply(
            ev("session.info", ["pending": [["input_id": "h", "text": .string(note), "status": "started"]]], seq: 1))
        t.apply(
            ev(
                "session.info",
                ["pending": [["input_id": "c", "text": "[CONTEXT COMPACTION] earlier turns", "status": "started"]]],
                seq: 2))
        #expect(!t.items.contains { if case .user = $0.content { true } else { false } })
        #expect(t.items.contains { if case .aside("Helpers finished", _, _) = $0.content { true } else { false } })
    }

    @Test func promptsComeAndGo() {
        var t = Transcript()
        t.apply(
            ev(
                "approval.request",
                [
                    "kind": "approval", "prompt_id": "p", "execution_generation": 2, "command": "rm x",
                    "choices": ["once", "deny"],
                ], seq: 1))
        #expect(t.prompts.count == 1)
        #expect(t.prompts[0].route == .prompt(generation: 2))
        t.apply(ev("approval.settled", ["prompt_id": "p"], seq: 2))
        #expect(t.prompts.isEmpty)
        t.add(
            PendingPrompt(
                request: ServerQuestion(
                    id: "srq-1", method: "clarify",
                    params: ["questions": [["qid": "q0", "question": "?", "choices": ["a"]]]])))
        #expect(t.prompts.count == 1)
        t.apply(ev("request.cancel", ["id": "srq-1"]))
        #expect(t.prompts.isEmpty)
    }

    @Test func interruptedKeepsPartialText() {
        var t = Transcript()
        t.apply(ev("message.delta", ["text": "par", "turn_id": "x", "segment": 0, "offset": 0], seq: 1))
        t.apply(ev("message.complete", ["text": "par", "status": "interrupted"], seq: 2))
        #expect(texts(t) == ["A:par", "N:Stopped"])
    }

    @Test func streamingIntoALongChatStaysCheap() {
        var t = Transcript()
        t.load([
            "display_messages": .array(
                (0..<4000).map {
                    [
                        "role": .string($0 % 2 == 0 ? "user" : "assistant"),
                        "text": .string("message \($0) " + String(repeating: "x", count: 400)),
                        "row_id": .number(Double($0)),
                    ]
                }), "replay_epoch": "E",
        ])
        let start = ContinuousClock.now
        for i in 0..<500 {
            var c = t
            c.apply(
                ev(
                    "message.delta", ["text": "word ", "turn_id": "x", "segment": 0, "offset": .number(Double(i * 5))],
                    seq: i + 1))
            t = c
        }
        #expect(t.items.count == 4001)
        #expect(t.version > 0)
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func imageMessagesAreReadable() {
        let (s, f) = Transcript.splitAttachments(
            "[The user sent an image~ Here's what I can see (x): /a/b/upload_9.png ~]\n\nsee image")
        #expect(s == "see image")
        #expect(f == ["upload_9.png"])
    }
}

@Suite struct TalkTests {
    private func item(_ id: String, _ c: ChatItem.Content) -> ChatItem { ChatItem(id: id, content: c, date: nil) }

    @Test func onlyAnswersToWhatWasJustSaid() {
        var items = [
            item("1", .user(text: "Yes.", attachments: [], delivery: .sent)),
            item("2", .assistant(text: "An older answer", streaming: false)),
        ]
        // Not sent yet: the older answer to the same words is not for reading.
        #expect(items.replies(to: "How much?").isEmpty)
        items.append(item("3", .user(text: "Yes. ", attachments: [], delivery: .sending)))
        #expect(items.replies(to: "Yes.").isEmpty)
        items += [
            item("4", .assistant(text: "One moment.", streaming: false)), item("5", .thought("hm", streaming: false)),
            item("6", .assistant(text: "Still writ", streaming: true)),
            item("7", .assistant(text: " ", streaming: false)),
        ]
        #expect(items.replies(to: " Yes.").map(\.id) == ["4"])
    }

    @Test func permissionModeFollowsHermes() {
        var t = Transcript()
        #expect(t.approvalMode.isEmpty)
        t.apply(ev("session.info", ["approval_mode": "smart", "yolo": false]))
        #expect(t.approvalMode == "smart")
        t.apply(ev("session.info", ["approval_mode": "nonsense"]))
        #expect(t.approvalMode == "smart")
        t.apply(ev("session.info", ["approval_mode": "off", "yolo": true]))
        #expect(t.approvalMode == "off" && t.allowsAll)
    }
}

@Suite struct MarkdownTests {
    @Test func blocks() {
        let b = Markdown.parse(
            "# T\n\nhello\nworld\n\n- a\n  - b\n- [x] c\n\n1. one\n\n```swift\nlet x = 1\n\n# not heading\n```\n\n| a | b |\n|---|:-:|\n| 1 | x\\|y |\n| 2 |\n\n> q\n\n---\n"
        )
        #expect(b.count == 7)
        #expect(b[0] == .heading(1, "T"))
        #expect(b[1] == .paragraph("hello\nworld"))
        if case .list(let l) = b[2] {
            #expect(l.map(\.level) == [0, 1, 0, 0])
            #expect(l[2].checked == true)
        } else {
            Issue.record("list")
        }
        #expect(b[3] == .code(language: "swift", text: "let x = 1\n\n# not heading"))
        #expect(b[4] == .table(header: ["a", "b"], rows: [["1", "x|y"], ["2", ""]]))
        #expect(b[5] == .quote("q"))
        #expect(b[6] == .rule)
    }

    @Test func readAloud() {
        #expect(MarkdownBlock.heading(2, "What **life** means").spoken == "What life means.")
        #expect(
            MarkdownBlock.paragraph("See [the study](https://x.y/z) and `code`, or https://a.b/c?d=1 now.").spoken
                == "See the study and code, or link now.")
        #expect(
            MarkdownBlock.list([
                .init(text: "One", level: 0, marker: "•", checked: nil),
                .init(text: "Two!", level: 0, marker: "•", checked: nil),
            ]).spoken == "One. Two!")
        #expect(
            MarkdownBlock.table(header: ["Do this", "Why"], rows: [["**Share** back", "It works"], ["Listen", ""]])
                .spoken
                == "Share back. Why: It works. Listen.")
        #expect(MarkdownBlock.code(language: "sh", text: "rm -rf /").spoken.isEmpty)
        #expect(MarkdownBlock.rule.spoken.isEmpty)
    }

    @Test func unclosedFenceWhileStreaming() {
        #expect(Markdown.parse("```py\nx") == [.code(language: "py", text: "x")])
    }

    /// Streaming must show exactly what a full parse of the same text shows, at every step.
    @Test(arguments: [
        "# Hi\n\nSome **bold** text.\n\n- one\n- two\n\n- three after a gap\n\nafter\n\n```js\na\n\nb\n```\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\ntail",
        "para\n\n1. a\n\n   continued\n2. b\n\nend\n\n> quote\n> more\n\n~~~\ncode\n\n```\nstill\n~~~\n\ndone 😀 é",
    ]) func streamingMatchesFull(_ text: String) {
        var s = StreamingMarkdown()
        var acc = ""
        for ch in text {
            acc.append(ch)
            s.update(acc)
            #expect(s.blocks == Markdown.parse(acc), "at \(acc.count)")
        }
    }

    @Test func streamingIsCheapOnLongText() {
        let text = (0..<400).map { "Paragraph \($0) with some words in it.\n\n" }.joined()
        var s = StreamingMarkdown()
        var acc = ""
        var i = text.startIndex
        let t0 = ContinuousClock.now
        while i < text.endIndex {
            let j = text.index(i, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
            acc += text[i..<j]
            s.update(acc)
            i = j
        }
        #expect(s.blocks.count == 400)
        #expect(ContinuousClock.now - t0 < .seconds(2))
    }
}

@Suite struct BoardTests {
    static let json = """
        {"title":"Jobs","updated_at":"2026-12-02T06:00:00Z","widgets":[
         {"id":"k","type":"stats","items":[{"label":"Applied","value":12,"delta":"+2","trend":"up"}]},
         {"id":"t","type":"table","columns":[{"key":"co","label":"Company"},{"key":"status","label":"Status","kind":"status"},{"key":"link","kind":"link"}],"rows":[{"id":"1","co":"Acme","status":"Applied","link":"https://a.com"},{"id":"1","co":"Dup"},{"co":"NoID"}],"editable":["status"],"options":{"status":["Applied","Interview"]}},
         {"type":"hologram"}, {"type":"table"}, "junk",
         {"id":"c","type":"chart","style":"bar","series":[{"name":"n","points":[{"x":"Mon","y":1},["Tue",2],{"x":"bad"}]}]},
         {"id":"l","type":"list","items":["plain",{"title":"x","url":"javascript:alert(1)"},{"title":"y","url":"https://y.com"}]},
         {"id":"d","type":"checklist","items":[{"id":"a","title":"Do","done":false}]},
         {"id":"p","type":"progress","items":[{"label":"M1","value":3,"total":0}]}]}
        """
    @Test func lossyDecode() throws {
        let b = try #require(Board(id: "jobs", json: Self.json))
        #expect(b.widgets.count == 6)
        #expect(b.unreadable == 3)
        #expect(b.headline?.value == "12")
        guard case .table(let t) = b.widgets[1].content else {
            Issue.record("table")
            return
        }
        #expect(Set(t.rows.map(\.id)).count == 3)
        guard case .chart(let c) = b.widgets[2].content else {
            Issue.record("chart")
            return
        }
        #expect(c.series[0].points.count == 2)
        guard case .list(let l) = b.widgets[3].content else {
            Issue.record("list")
            return
        }
        #expect(l[1].url == nil)
        #expect(l[2].url != nil)
    }

    @Test func notABoard() {
        #expect(Board(id: "x", json: "[1]") == nil)
        #expect(Board(id: "x", json: "{oops") == nil)
    }

    @Test func editsOverlayAndPrune() throws {
        let b = try #require(Board(id: "jobs", json: Self.json))
        var e = BoardEdits()
        e.set("t", "1", "status", "Interview")
        e.set("d", "a", "done", true)
        let back = try #require(BoardEdits.decode(e.encoded()))
        let shown = back.apply(to: b)
        if case .table(let t) = shown.widgets[1].content { #expect(t.rows[0].text("status") == "Interview") }
        if case .checklist(let l) = shown.widgets[4].content { #expect(l[0].done == true) }
        #expect(back.pruned(against: b) == back)
        let caughtUp = try #require(
            Board(
                id: "jobs",
                json: Self.json.replacingOccurrences(of: "\"status\":\"Applied\"", with: "\"status\":\"Interview\"")
                    .replacingOccurrences(of: "\"done\":false", with: "\"done\":true")))
        #expect(back.pruned(against: caughtUp).isEmpty)
    }

    @Test func changes() throws {
        let a = try #require(Board(id: "j", json: Self.json))
        let b = try #require(
            Board(
                id: "j",
                json: Self.json.replacingOccurrences(of: "\"value\":12", with: "\"value\":13").replacingOccurrences(
                    of: "\"co\":\"NoID\"", with: "\"co\":\"New\"")))
        let c = BoardChanges(from: a, to: b)
        #expect(c.changed == ["k/Applied"])
        #expect(c.added == ["t/New"])
        #expect(BoardChanges(from: nil, to: b).count == 0)
    }

    @Test func slugs() {
        #expect(BoardPrompts.slug("  My Job Hunt! ") == "my-job-hunt")
        #expect(!BoardPrompts.slug("日本").isEmpty)
        #expect(!BoardPrompts.slug("../../etc").contains("/"))
    }

    @Test func inboxSkipsTornLines() {
        let l = InboxEvent.parseLog(
            "{\"id\":\"1\",\"kind\":\"done\",\"ts\":1796192201,\"title\":\"t\"}\n{\"id\":\"2\",\"kind\":\"do")
        #expect(l.count == 1)
    }

    @Test func scheduledResultsSayWhereTheRestIs() {
        let l = InboxEvent.parseLog(
            """
            {"id":"0a1b2c3d4e5f","kind":"cron","ts":1796192201,"title":"Orders","body":"Two","job_id":"j1","more":true}
            {"id":"../../etc/passwd","kind":"cron","ts":1796192201,"title":"x","more":true}
            {"id":"aa11","kind":"cron","ts":1796192201,"title":"short","job_id":"j1"}
            {"id":"bb22","kind":"done","ts":1796192201,"title":"chat","session_id":"s1","more":true}
            """)
        #expect(l.count == 4)
        #expect(l[0].jobID == "j1")
        #expect(l[0].wholePath == "~/.hermes/hermsight/results/0a1b2c3d4e5f.md")
        #expect(!l[0].opensElsewhere)
        // An id is only ever used as a file name when it is plainly one.
        #expect(l[1].wholePath == nil)
        // Nothing more was kept, so nothing is asked for.
        #expect(l[2].wholePath == nil)
        #expect(l[3].opensElsewhere)
        // An alert carries its kind to the tap, so a scheduled job's opens what the job said.
        let a = SealedAlert(id: "0a1b", kind: "cron", title: "t", body: "b")
        #expect(a.info["kind"] as? String == "cron")
        #expect(a.info["event"] as? String == "0a1b")
    }
}

@Suite struct ScheduleTests {
    @Test(arguments: [
        ("every 180m", "Every 3 hours"), ("every 1d", "Every day"), ("every 45m", "Every 45 minutes"),
        ("every 1h", "Every hour"), ("in 5m", "Once"), ("0 0 1 1 1 1", "On a custom schedule"),
    ])
    func words(_ a: String, _ b: String) { #expect(CronJob.describe(a) == b) }
    @Test func cronLines() {
        #expect(CronJob.describe("0 0 1 * *").hasPrefix("Monthly on the 1st at"))
        #expect(CronJob.describe("0 8 * * *").hasPrefix("Daily at"))
        #expect(CronJob.describe("30 9 * * 1-5").hasPrefix("Weekdays at"))
        #expect(CronJob.describe("0 20 * * 0").hasPrefix("Sundays at"))
    }
}

@Suite struct VoiceTests {
    @Test func listsTheVoiceInUseAndTheOnesAddedOnTheComputer() {
        let tts: JSONValue = [
            "provider": "piper", "piper": ["voice": "en_US-amy-medium"],
            "providers": [
                "lab-voxtral-casual": ["type": "command", "command": "curl x", "label": "Voxtral, casual"],
                "kokoro": ["command": "say"], "broken": ["type": "command"], "openai": ["command": "nope"],
            ],
        ]
        let v = HermesVoice.list(tts)
        #expect(v.map(\.id) == ["piper", "kokoro", "lab-voxtral-casual"])
        #expect(v.map(\.title) == ["Piper", "Kokoro", "Voxtral, casual"])
        #expect(v.map(\.isCurrent) == [true, false, false])
        #expect(v.map(\.isLocal) == [false, true, true])
    }

    @Test func anAddedVoiceCanBeTheOneInUse() {
        let v = HermesVoice.list([
            "provider": "Kokoro", "piper": ["voice": "amy"], "providers": ["kokoro": ["command": "say"]],
        ])
        #expect(v.first { $0.isCurrent }?.id == "kokoro")
        #expect(v.map(\.id) == ["piper", "kokoro"])
    }

    @Test func withNothingSavedHermesUsesEdge() {
        #expect(HermesVoice.list(.null).map(\.id) == ["edge"])
        #expect(HermesVoice.list(.null).first?.isCurrent == true)
    }

    @Test func aLongParagraphGivesItsFirstSentenceAlone() {
        let long =
            "The build finished without errors, and every test passed. I also checked the privacy rules, which still hold. The one thing I could not check from here is how it sounds on a real phone."
        let cut = ReadingSplit.lead(long)
        #expect(cut?.first == "The build finished without errors, and every test passed.")
        #expect(cut?.rest.hasPrefix("I also checked") == true)
        #expect(cut.map { $0.first + " " + $0.rest } == long)
        #expect(ReadingSplit.lead("Short. Not worth cutting.") == nil)
        #expect(ReadingSplit.lead(String(repeating: "word ", count: 80)) == nil)
        // Version 2.5 is not the end of a sentence, and an ending with little after it is left whole.
        let numbers =
            "It moved to 2.5 from 2.4 and then to 3.0 across the whole fleet of machines in the lab over one night, "
        #expect(ReadingSplit.lead(numbers + numbers) == nil)
    }

    @Test func speedsReadWellAndStayInRange() {
        #expect(ReadingSpeed.choices.map(ReadingSpeed.label) == ["0.75×", "1×", "1.25×", "1.5×", "1.75×", "2×"])
        #expect(ReadingSpeed.label(1.05) == "1.05×")
        #expect(ReadingSpeed.spoken(1.25) == "1.25 times")
        #expect(ReadingSpeed.clamp(9) == 2 && ReadingSpeed.clamp(0) == 1 && ReadingSpeed.clamp(.nan) == 1)
        #expect(ReadingSpeed.systemRate(1) == 0.5)
        #expect(ReadingSpeed.systemRate(2) > ReadingSpeed.systemRate(1.5))
    }
}

@Suite struct ChatScrollTests {
    @Test func aListBeyondItsLastRowIsPast() {
        // 3000 points of steps folded to one line while the list stood at the end of them.
        #expect(ChatScroll.isPast(top: 3400, room: 600, content: 1000))
        #expect(ChatScroll.isPast(top: 401.5, room: 600, content: 1000) == false, "at the end")
        #expect(ChatScroll.isPast(top: 120, room: 600, content: 1000) == false, "reading further up")
        #expect(ChatScroll.isPast(top: 0, room: 600, content: 200) == false, "a chat shorter than the screen")
        #expect(ChatScroll.isPast(top: 50, room: 600, content: 200), "a short chat pushed down")
    }

    @Test func aChatShowsAsMuchAsCanBeMeasuredQuickly() {
        let short = Array(repeating: 60, count: 500)
        #expect(ChatScroll.shown(weights: short, budget: 24_000) == 120, "many short messages, up to the most")
        let long = Array(repeating: 9_000, count: 500)
        #expect(ChatScroll.shown(weights: long, budget: 24_000) == 12, "very long answers, down to the least")
        #expect(ChatScroll.shown(weights: [100, 100], budget: 24_000) == 2, "a short chat in full")
        #expect(ChatScroll.shown(weights: [], budget: 24_000) == 0)
        // The newest count first: one huge old message doesn't push the recent ones out.
        #expect(ChatScroll.shown(weights: [50_000] + Array(repeating: 100, count: 30), budget: 24_000) == 30)
        #expect(ChatScroll.shown(weights: short, budget: 64_000, most: 240) == 240, "after asking for earlier ones")
        let step = ChatItem(id: "t", content: .thought("x", streaming: false))
        let said = ChatItem(id: "a", content: .assistant(text: String(repeating: "a", count: 1000), streaming: false))
        #expect(step.weight < 100 && said.weight > 1000)
    }
}

@Suite struct BoardIdeaTests {
    private func job(
        _ id: String, _ name: String, _ prompt: String = "Do it", every: String = "every 30m",
        enabled: Bool = true, ran: Bool = true
    ) -> CronJob {
        CronJob([
            "id": .string(id), "name": .string(name), "prompt": .string(prompt), "schedule_display": .string(every),
            "enabled": .bool(enabled), "last_run_at": ran ? .number(1_796_000_000) : .null,
        ])!
    }

    @Test func offersABoardForEachRecurringJobWithoutOne() {
        let orders = job("abc", "Orders")
        let brief = job("def", "Morning brief", ran: false)
        let jobs = [
            brief, orders, job("p", "Paused", enabled: false),
            job("b1", "Board: Prices", "Update ~/.hermes/hermsight/boards/prices.json"),
            job("x", "Keeps a page", "Write /home/sam/.hermes/hermsight/boards/x.json every time"),
        ]
        let ideas = BoardIdeas.ideas(jobs: jobs, dismissed: [])
        #expect(ideas.map(\.id) == ["abc", "def"], "running jobs only, those with results first")
        #expect(BoardIdeas.ideas(jobs: jobs, dismissed: ["abc"]).map(\.id) == ["def"])
        // Once a board is made from a job, the job that updates it names where the results are.
        let made = job("b2", "Board: Orders", BoardIdeas.refresh(id: "orders", title: "Orders", job: orders))
        #expect(BoardIdeas.ideas(jobs: jobs + [made], dismissed: []).map(\.id) == ["def"])
        #expect(made.prompt.contains("/boards/orders.json"), "so Update now and Delete find the job")
    }

    @Test func aBoardIsNotRedrawnMoreThanHourly() {
        #expect(BoardIdeas.pace("every 1m") == "every 1h")
        #expect(BoardIdeas.pace("every 30m") == "every 1h")
        #expect(BoardIdeas.pace("every 60m") == "every 1h")
        #expect(BoardIdeas.pace("every 360m") == "every 6h")
        #expect(BoardIdeas.pace("every 90m") == "every 90m")
        #expect(BoardIdeas.pace("every 2d") == "every 48h")
        #expect(BoardIdeas.pace("0 9,15 * * *") == "0 9,15 * * *")
        #expect(BoardIdeas.pace("*/5 * * * *") == "every 1h")
        #expect(BoardIdeas.pace("15 * * * *") == "every 1h")
        #expect(BoardIdeas.pace("Daily at 8:00") == "0 8 * * *")
        #expect(BoardIdeas.pace("") == "0 8 * * *")
    }

    @Test func theRequestPointsAtTheJobsOwnResults() {
        let j = job("abc", "Orders", String(repeating: "p", count: 5000))
        let ask = BoardIdeas.create(id: "orders", title: "Orders", job: j)
        #expect(ask.contains("~/.hermes/cron/output/abc/"))
        #expect(ask.contains("~/.hermes/hermsight/boards/orders.json"))
        #expect(ask.count < 4000, "a long job description is cut")
        #expect(BoardIdeas.look("Amazon orders").icon == "tag.fill")
        #expect(BoardIdeas.look("Something unusual").accent == "indigo")
    }
}

struct AlertModeTests {
    @Test func howOftenAJobRuns() {
        let cases: [(String, Bool)] = [
            ("every 60m", true), ("every 6h", false), ("every 5h", true), ("every 1d", false), ("0 * * * *", true),
            ("0 8 * * *", false), ("0 8,12,18 * * *", false), ("0 7,9,11,13,15 * * *", true), ("*/30 * * * *", true),
            ("0 */2 * * *", true), ("0 9-17 * * *", true), ("*/15 9-17 * * 1-5", true), ("nonsense", false),
            ("", false),
        ]
        for (s, often) in cases {
            #expect(CronJob(sample: "j", name: "J", prompt: "", schedule: s).runsOften == often, "\(s)")
        }
    }

    @Test func fewerAlertsStepsDown() {
        #expect(AlertMode.every.fewer == .changed)
        #expect(AlertMode.changed.fewer == .failures)
        #expect(AlertMode.failures.fewer == .never)
        #expect(AlertMode.never.fewer == .never)
        #expect(AlertMode.standard(for: CronJob(sample: "j", name: "J", prompt: "", schedule: "every 60m")) == .changed)
        #expect(AlertMode.standard(for: CronJob(sample: "j", name: "J", prompt: "", schedule: "0 8 * * *")) == .every)
    }

    @Test func anAutomationsAlertStacksAndOffersFewer() throws {
        let key = SealedAlert.newKey()
        let a = SealedAlert(
            id: "e1", kind: "cron", title: "Price watch", body: "$479", session: nil, board: nil, prompt: nil,
            generation: nil, job: "j1", thread: "j1")
        let plain = try JSONEncoder().encode(a)
        let box = try AES.GCM.seal(
            plain, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(), authenticating: Data("locked-alert-1".utf8))
        let text = box.combined!.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let c = UNMutableNotificationContent()
        c.userInfo = ["event": "e1", "e": text]
        #expect(SealedAlert.unlock(c, key: key))
        #expect(c.threadIdentifier == "j1")
        #expect(c.categoryIdentifier == "result")
        #expect(c.userInfo["job"] as? String == "j1")
    }
}

/// Every tester saw a scheduled run's chat show Hermes's own instructions to itself, on Today, in Chats and in Results.
struct ScheduledRunTests {
    private func row(_ id: String, source: String = "", preview: String = "") -> SessionRow {
        SessionRow(["id": .string(id), "source": .string(source), "preview": .string(preview), "title": "x"])!
    }

    @Test func aScheduledRunIsKnownByItsIdOrSource() {
        #expect(row("cron_ab12cd34ef56_20261220_115900").scheduledJobID == "ab12cd34ef56")
        #expect(row("cron_email_watch_20261220_115900").scheduledJobID == "email_watch")
        #expect(row("cron_ab12_20261220_115900").isScheduledRun)
        #expect(row("x1", source: "cron").isScheduledRun)
        #expect(row("x1", source: "cron").scheduledJobID == nil)
        #expect(!row("20261220_115900_abcd").isScheduledRun)
        #expect(!row("cron_").isScheduledRun)
        #expect(!row("cronut-recipes").isScheduledRun)
    }

    @Test func hermessInstructionsToItselfNeverShow() {
        let hint =
            "[IMPORTANT: You are running as a scheduled cron job. DELIVERY: Your final response will be automatically delivered to the user. SILENT: If there is genuinely nothing new to report, respond with exactly \"[SILENT]\" (nothing else). FAILURE: put [CRON_FAILURE] on the first line.]\n\n[CURRENT RUN TIME: Sunday, 2026-12-20 11:59 EST (UTC-05:00)]\n\nCheck my inbox for replies from employers."
        #expect(ScheduledPrompt.strip(hint) == "Check my inbox for replies from employers.")
        #expect(ScheduledPrompt.strip("[IMPORTANT: You are running as a scheduled cron job. DELIVERY…") == "")
        #expect(ScheduledPrompt.strip("Plain words [with a bracket] stay.") == "Plain words [with a bracket] stay.")
        #expect(ScheduledPrompt.isInstructions(hint))
        #expect(!ScheduledPrompt.isInstructions("Check my inbox"))
        #expect(SessionRow.clean(hint).hasPrefix("[IMPORTANT") == false)
    }
}

/// Sam's scheduled job found an employer asking for interview times; the question sat among routine results.
struct ScheduledQuestionTests {
    private func cron(_ body: String) -> InboxEvent {
        InboxEvent(id: "e", kind: .cron, title: "Inbox watch", body: body, jobID: "j", date: .now)
    }

    @Test func aScheduledResultThatAsksIsNeedsYou() {
        #expect(
            cron("Northwind replied: which times work for an interview? Let me know and I'll answer them.").asksForReply
        )
        #expect(cron("The landlord can come Tuesday. Should I book the plumber?").asksForReply)
        // A report that lists what needs the person is still a report: it reads as a result, not one question.
        #expect(
            !cron("Two things need you today, and everything scheduled ran.\n## Needs you\n- Reply with the code")
                .asksForReply)
        #expect(!cron("Jobs I've prepared: Northwind. I've filled the form and need your go-ahead.").asksForReply)
        #expect(
            !cron("Checked 14 emails. Nothing new. Any surprises?").asksForReply,
            "a question mark alone is not a request")
        #expect(!cron("Two meetings today, and rain after 4 pm.").asksForReply)
        #expect(InboxEvent(id: "e", kind: .cron, title: "x", body: "y", asks: true, date: .now).asksForReply)
    }

    @Test func theAnswerNamesTheJobAndQuotesWhatItFound() {
        let said = cron("Northwind asks which times work.").answer("Tuesday at 10")
        #expect(said.contains("“Inbox watch”"))
        #expect(said.contains("> Northwind asks which times work."))
        #expect(said.hasSuffix("My answer: Tuesday at 10"))
    }
}

/// Jordan came back to "Approval needed" for something Hermes had stopped waiting for, with no card and no word why.
struct ExpiredApprovalTests {
    @Test func anApprovalNobodyAnsweredSaysItRanOut() {
        let asked = Date(timeIntervalSince1970: 1_800_000_000)
        let e = InboxEvent(
            id: "a", kind: .approval, title: "Approval needed", body: "Delete x", sessionID: "s", date: asked)
        #expect(!e.isExpired(now: asked.addingTimeInterval(299)))
        #expect(e.isExpired(now: asked.addingTimeInterval(301)))
        #expect(e.expiredTitle == "Approval ran out")
        #expect(e.expiredDetail.contains("5 minutes"))
        #expect(e.waitsFor(now: asked.addingTimeInterval(60)) == 240)
        #expect(e.waitsFor(now: asked.addingTimeInterval(400)) == 0)
        let done = InboxEvent(id: "d", kind: .done, title: "x", body: "y", date: asked)
        #expect(!done.isExpired(now: asked.addingTimeInterval(9999)))
    }
}

/// Dana, Priya and Alex were told "Done" while a step had failed; the only sign was a small red triangle.
struct FailedStepTests {
    private func tool(_ id: String, _ name: String, _ state: ToolRun.State) -> ChatItem {
        ChatItem(id: id, content: .tool(ToolRun(name: name, detail: "", output: "", state: state, seconds: 0.03)))
    }
    private func say(_ id: String, _ t: String) -> ChatItem {
        ChatItem(id: id, content: .assistant(text: t, streaming: false))
    }
    private func ask(_ id: String) -> ChatItem {
        ChatItem(id: id, content: .user(text: "go", attachments: [], delivery: .sent))
    }

    @Test func aReplyAfterAFailedStepSaysSo() {
        let items = [ask("u"), tool("t1", "cronjob", .failed), say("a", "Done! Your automation is set.")]
        let f = Timing.failures(items)
        #expect(f["a"]?.count == 1)
        #expect(Timing.failureLine(f["a"]!) == "1 step didn’t work: the automation wasn’t changed.")
    }

    @Test func aStepThatWorkedOnTheSecondTryIsNotAFailure() {
        let items = [ask("u"), tool("t1", "terminal", .failed), tool("t2", "terminal", .done), say("a", "Fixed.")]
        #expect(Timing.failures(items)["a"] == nil)
    }

    @Test func onlyTheTurnsLastReplyCarriesItAndEachTurnIsItsOwn() {
        let items = [
            ask("u1"), tool("t1", "send_message", .failed), say("a1", "Sending."), say("a2", "Sent."),
            ask("u2"), tool("t2", "terminal", .done), say("a3", "All good."),
        ]
        let f = Timing.failures(items)
        #expect(f["a1"] == nil)
        #expect(Timing.failureLine(f["a2"]!) == "1 step didn’t work: a message wasn’t sent.")
        #expect(f["a3"] == nil)
        let two = Timing.failures([
            ask("u"), tool("x", "terminal", .failed), tool("y", "write_file", .failed), say("a", "Done"),
        ])
        #expect(
            Timing.failureLine(two["a"]!) == "2 steps didn’t work: a command didn’t finish, and a file wasn’t changed.")
    }
}

/// All five testers had to dig for what was new: routine checks crowded the results, and the badge counted them all.
struct TodayOrderTests {
    @Test func aRunThatFoundNothingNewIsRoutine() {
        let same = InboxEvent.parseLog(
            #"{"id":"a","kind":"cron","ts":"2026-12-20T10:00:00Z","title":"Inbox watch","body":"No new replies.","job_id":"j","same":true}"#
        )
        let board = InboxEvent.parseLog(
            #"{"id":"b","kind":"cron","ts":"2026-12-20T10:00:00Z","title":"Board: Jobs","body":"Updated.","job_id":"k","silent":true}"#
        )
        let news = InboxEvent.parseLog(
            #"{"id":"c","kind":"cron","ts":"2026-12-20T10:00:00Z","title":"Price watch","body":"$479","job_id":"p"}"#)
        #expect(same.first?.isRoutine == true)
        #expect(board.first?.isRoutine == true)
        #expect(news.first?.isRoutine == false)
        #expect(
            InboxEvent(id: "f", kind: .failed, title: "x failed", body: "y", jobID: "j", date: .now).isRoutine == false)
    }

    @Test func onlyWhatNeedsThePersonCountsOnTheBadge() {
        let now = Date.now
        #expect(InboxEvent(id: "1", kind: .failed, title: "x", body: "y", date: now).needsYou)
        #expect(InboxEvent(id: "2", kind: .approval, title: "x", body: "y", date: now).needsYou)
        #expect(
            !InboxEvent(id: "3", kind: .approval, title: "x", body: "y", date: now.addingTimeInterval(-900)).needsYou)
        #expect(InboxEvent(id: "4", kind: .cron, title: "x", body: "Please confirm the time.", date: now).needsYou)
        #expect(!InboxEvent(id: "5", kind: .cron, title: "x", body: "Two meetings today.", date: now).needsYou)
        #expect(!InboxEvent(id: "6", kind: .done, title: "x", body: "Done.", date: now).needsYou)
    }

    @Test func anApprovalThatRanOutSaysSoAndOffersAskAgain() throws {
        let key = SealedAlert.newKey()
        let a = SealedAlert(
            id: "e2", kind: "expired", title: "Approval ran out",
            body: "Hermes stopped waiting after 5 min, so it didn't run this: rm -rf ~/Downloads/old", session: "s1",
            board: nil, prompt: nil, generation: nil, job: nil, thread: "s1")
        let plain = try JSONEncoder().encode(a)
        let box = try AES.GCM.seal(
            plain, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(), authenticating: Data("locked-alert-1".utf8))
        let text = box.combined!.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let c = UNMutableNotificationContent()
        c.userInfo = ["event": "e1", "e": text]
        #expect(SealedAlert.unlock(c, key: key))
        #expect(c.title == "Approval ran out")
        #expect(c.categoryIdentifier == "expired", "Ask again, not Allow and Deny that can no longer work")
        #expect(c.userInfo["session"] as? String == "s1")
        #expect(InboxEvent.Kind(rawValue: "expired") == .expired)
    }
}
