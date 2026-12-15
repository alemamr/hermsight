import Foundation
import Testing

@testable import HermsightKit

/// The app shows text from an agent that reads the open web, over a network. Nothing it receives may crash it or hang it.
private struct Dice: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
private let odd: [JSONValue] = [
    .null, true, false, 0, -1, 1e308, -1e308, 1e19, 0.1, "", " ", "\u{0}", "é😀\u{200D}👩‍👩‍👧", "../../etc/passwd",
    "javascript:alert(1)", "2026-12-02", "9999999999999999999", [], [:], [[]], ["a", 1, .null], ["id": .null],
]
private func value(_ d: inout Dice, _ depth: Int = 0) -> JSONValue {
    if depth > 3 || Int.random(in: 0..<3, using: &d) > 0 { return odd.randomElement(using: &d)! }
    if Bool.random(using: &d) {
        return .array((0..<Int.random(in: 0..<5, using: &d)).map { _ in value(&d, depth + 1) })
    }
    return .object(
        Dictionary(
            (0..<Int.random(in: 0..<5, using: &d)).map { _ in
                (
                    [
                        "id", "type", "title", "items", "rows", "columns", "key", "kind", "label", "value", "x", "y",
                        "points", "series", "done", "date", "options", "editable", "text", "prompt", "url",
                    ].randomElement(using: &d)!, value(&d, depth + 1)
                )
            }, uniquingKeysWith: { $1 }))
}

private func ms(_ body: () -> Void) -> Double {
    let t = ContinuousClock().measure(body)
    return Double(t.components.seconds) * 1000 + Double(t.components.attoseconds) / 1e15
}

private func slowText() -> [String] {
    func many(_ x: String, _ n: Int) -> String { String(repeating: x, count: n) }
    var a = [
        many("|", 20_000), many("`", 20_000), many("> ", 10_000), many("*", 20_000), many("- ", 10_000),
        many("#", 20_000),
    ]
    a += [
        many("a", 300_000), many("|a|b|\n|-|-|\n", 4000), many("```\n", 8000), many("  - x\n", 8000),
        many("\n", 50_000),
    ]
    a += [many("\\", 20_000), many("[", 20_000), many("1. ", 10_000), many("é😀\u{301}", 20_000), many("| a \n", 8000)]
    var wide = "|"
    wide += many(" - |", 5000)
    wide += "\n|"
    wide += many("-|", 5000)
    a.append(wide)
    return a
}

@Suite struct HostileTests {
    @Test func boards() {
        var d = Dice(s: 1)
        var previous: Board?
        var h = BoardHistory()
        let types = [
            "stats", "table", "kanban", "chart", "list", "timeline", "checklist", "progress", "markdown", "actions",
            "nope", "",
        ]
        for _ in 0..<4000 {
            let widgets: [JSONValue] = (0..<Int.random(in: 0..<4, using: &d)).map { _ in
                var o = value(&d).object ?? [:]
                o["type"] = .string(types.randomElement(using: &d)!)
                for k in ["items", "rows", "columns", "series", "options", "editable", "group_by", "id"]
                where Bool.random(using: &d) { o[k] = value(&d) }
                return .object(o)
            }
            let doc: JSONValue = [
                "title": value(&d), "updated_at": value(&d), "summary": value(&d), "icon": value(&d),
                "widgets": Bool.random(using: &d) ? .array(widgets) : value(&d),
            ]
            guard let b = Board(id: "b", json: String(decoding: doc.data(), as: UTF8.self)) else { continue }
            let f = BoardFacts(b)
            for k in f.numbers.keys { _ = f.label(k) }
            h.record(from: previous, to: b)
            _ = BoardChanges(from: previous, to: b)
            _ = LooseEnd.find(boards: [b], history: ["b": h], unread: [], jobs: [])
            _ = BoardReminder.upcoming([b])
            for k in WatchRule.Kind.allCases {
                _ = WatchRule(board: "b", boardTitle: "", kind: k, field: "value", value: "x", number: 1).hits(
                    from: previous, to: b)
            }
            _ = BoardExport.html(b)
            _ = BoardExport.markdown(b)
            for w in b.widgets { if case .table(let t) = w.content { _ = BoardExport.csv(t) } }
            var e = BoardEdits()
            e.set(b.widgets.first?.id ?? "x", "1", "done", value(&d))
            _ = e.apply(to: b)
            _ = e.pruned(against: b)
            _ = Finder.search("a b", boards: [b], results: [], playbooks: [], jobs: [])
            previous = b
        }
        #expect(h.digests.count <= BoardHistory.limit)
    }

    @Test func events() {
        var d = Dice(s: 2)
        let types = [
            "message.start", "message.delta", "message.interim", "message.complete", "thinking.delta",
            "tool.generating", "tool.start", "tool.progress", "tool.complete", "todo.updated", "approval.request",
            "clarify.request", "approval.settled", "approval.cancelled", "request.cancel", "session.info",
            "session.usage", "status.update", "error", "x", "reasoning.delta", "reasoning.available", "agent.step",
            "subagent.spawn_requested", "subagent.start", "subagent.tool", "subagent.thinking", "subagent.complete",
            "btw.complete", "background.complete", "review.summary", "preview.open", "notification.show",
            "moa.progress", "tool.output_risk", "session.control.update", "browser.progress", "session.title",
        ]
        for _ in 0..<60 {
            var t = Transcript()
            t.load(["display_messages": value(&d), "pending": value(&d), "prompts": value(&d), "todo_state": value(&d)])
            for _ in 0..<150 {
                var p = value(&d).object ?? [:]
                for k in [
                    "text", "offset", "segment", "turn_id", "tool_id", "name", "status", "result", "prompt_id",
                    "context_tokens", "context_length", "todos", "goal", "subagent_id", "percent", "message",
                    "findings", "url",
                    "kind", "level", "control", "iteration", "inline_diff", "args", "reasoning_effort",
                ] where Int.random(in: 0..<3, using: &d) == 0 { p[k] = value(&d) }
                t.apply(
                    GatewayEvent(
                        type: types.randomElement(using: &d)!, sessionID: "s", payload: .object(p),
                        seq: Bool.random(using: &d) ? Int.random(in: -5...400, using: &d) : nil,
                        epoch: ["E", "F", nil].randomElement(using: &d)!, generation: Int.random(in: -1...5, using: &d))
                )
            }
            #expect(Set(t.items.map(\.id)).count == t.items.count, "two messages with one id would confuse the screen")
            #expect(Set(t.agents.map(\.id)).count == t.agents.count && t.agents.count <= 64)
            _ = (t.live, t.steps, t.standing)
        }
    }

    @Test func wire() {
        var d = Dice(s: 3)
        for _ in 0..<3000 {
            let doc = value(&d)
            _ = WireFrame.decode(String(decoding: doc.data(), as: UTF8.self))
            _ = WireFrame.decode(
                String(
                    String.UnicodeScalarView(
                        (0..<40).compactMap { _ in Unicode.Scalar(UInt32.random(in: 1..<0x3000, using: &d)) })))
            _ = SessionRow(doc)
            _ = CronJob(doc)
            _ = CronRun(doc)
            _ = SkillRow(doc)
            _ = FileEntry(doc)
            _ = InboxEvent(doc)
            _ = SearchHit(doc)
            _ = (PluginRow(doc), PluginOffer(doc), ServerRow(doc), ServerOffer(doc), ToolsetRow(doc), ChannelRow(doc))
            _ = (Blueprint(doc), SkillOffer(doc), SignInFlow(doc), MemoryNote.all(doc), LongAction(doc))
            _ = (ProcessRow(doc), ContextUse(doc), SlashCommand.parse(doc), CommandResult(doc, command: "/x"))
            _ = ModelChoice.parse(doc)
            _ = PendingPrompt(prompt: doc)
            _ = ProState.decode(String(decoding: doc.data(), as: UTF8.self))
            _ = BoardEdits.decode(String(decoding: doc.data(), as: UTF8.self))
            _ = HermesDate.parse(doc)
            _ = CronJob.describe(doc.display)
            _ = BoardFacts.number(doc)
        }
    }

    @Test func links() {
        var d = Dice(s: 4)
        let parts = [
            "hermsight", "://", "pair", "?", "u=", "https", "http", "%3A", "%2F", "&c=", "&k=",
            String(repeating: "a", count: 43), String(repeating: "b", count: 64), "@", "evil.example", "127.0.0.1",
            ":99999", "%", "\u{202E}", "#", "user:pw@", "[::1]", "xn--", " ",
        ]
        for _ in 0..<8000 {
            let s = (0..<Int.random(in: 1..<12, using: &d)).map { _ in parts.randomElement(using: &d)! }.joined()
            if let l = PairLink(s) {
                #expect(l.base.scheme == "https" || ServerAddress.isThisMachine(l.base.host() ?? ""))
                #expect(l.base.user == nil)
            }
            if let u = ServerAddress.normalize(s) {
                #expect(u.scheme == "https" || ServerAddress.isLocal(u.host() ?? ""))
                #expect(u.path.isEmpty || u.path == "/")
            }
            if let u = BoardWidget.safeURL(s) {
                #expect(["https", "http", "mailto"].contains(u.scheme?.lowercased() ?? ""))
            }
        }
        for s in [
            "http://127.0.0.1.evil.example", "http://localhost.evil.example", "http://10.evil.example",
            "http://100.64.evil", "http://192.168.1.1.evil.example", "http://0x7f.1", "https://a@b",
            "http://evil.example#.local", "http://evil.example/.local",
        ] { #expect(ServerAddress.normalize(s) == nil || ServerAddress.normalize(s)!.scheme == "https", "\(s)") }
    }
    /// Text chosen to be slow for a careless parser.
    @Test(arguments: slowText()) func markdownStaysQuick(_ s: String) {
        var blocks = 0
        let t = ms { blocks = Markdown.parse(s).count }
        #expect(t < 900, "\(Int(t)) ms for \(s.prefix(12))… (\(blocks) blocks)")
        var m = StreamingMarkdown()
        let c = Array(s)
        var worst = 0.0
        for n in stride(from: 0, to: c.count, by: max(1, c.count / 12)) {
            let p = String(c[..<n])
            worst = max(worst, ms { m.update(p) })
        }
        #expect(worst < 900, "streaming \(Int(worst)) ms for \(s.prefix(12))…")
    }

    @Test func streamingEndsWhereParsingDoes() {
        var d = Dice(s: 5)
        let bits = [
            "# h\n", "\n", "\n\n", "text ", "**b** ", "- item\n", "  - sub\n", "1. one\n", "> q\n", "```\n",
            "```swift\ncode\n", "| a | b |\n|---|---|\n", "| 1 | 2 |\n", "---\n", "`x` ", "    indented\n",
            "- [x] done\n",
        ]
        for _ in 0..<400 {
            let s = (0..<Int.random(in: 1..<25, using: &d)).map { _ in bits.randomElement(using: &d)! }.joined()
            var m = StreamingMarkdown()
            var i = s.startIndex
            while i < s.endIndex {
                i = s.index(i, offsetBy: Int.random(in: 1..<9, using: &d), limitedBy: s.endIndex) ?? s.endIndex
                m.update(String(s[..<i]))
            }
            #expect(m.blocks == Markdown.parse(s), "\(s.debugDescription)")
        }
    }

    @Test func idsFromLinksCannotSteerAPath() {
        for ok in ["20261202_101500_ab12cd", "demo-jobs", "job.search:2"] { #expect(PairLink.plainID(ok)) }
        for bad in [
            "", ".", "..", "../config", "a/b", "a?b", "a#b", "a%2fb", "é", "a b", String(repeating: "a", count: 201),
        ] { #expect(!PairLink.plainID(bad)) }
    }
}
