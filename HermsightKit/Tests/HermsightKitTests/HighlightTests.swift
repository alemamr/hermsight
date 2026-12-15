import Foundation
import Testing

@testable import HermsightKit

private func marks(_ code: String, _ language: String) -> [String] {
    Highlight.spans(code, language: language).map { "\($0.tint):\(code[$0.range])" }
}

@Suite struct HighlightTests {
    @Test func swiftCode() {
        let got = marks("let n = 42 // count\nfunc go(_ s: String) -> Bool { \"a\\\"b\" }", "swift")
        #expect(
            got == [
                "keyword:let", "number:42", "comment:// count", "keyword:func", "type:String", "type:Bool",
                "string:\"a\\\"b\"",
            ])
    }

    @Test func pythonCode() {
        let got = marks("def f(x):\n    \"\"\"two\n    lines\"\"\"\n    return None  # done", "python")
        #expect(
            got == [
                "keyword:def", "string:\"\"\"two\n    lines\"\"\"", "keyword:return", "keyword:None", "comment:# done",
            ])
    }

    @Test func aStrayQuoteEndsWithItsLine() {
        let got = marks("echo \"open\nexit 1", "bash")
        #expect(got == ["string:\"open", "keyword:exit", "number:1"])
    }

    @Test func sqlIgnoresCase() {
        #expect(marks("SELECT id FROM t -- all", "sql") == ["keyword:SELECT", "keyword:FROM", "comment:-- all"])
    }

    @Test func diffLines() {
        let got = marks("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff")
        #expect(got == ["comment:--- a/x", "comment:+++ b/x", "section:@@ -1 +1 @@", "removed:-old", "added:+new"])
    }

    @Test func unknownAndHugeStayPlain() {
        #expect(marks("let x = 1", "klingon").isEmpty)
        #expect(marks("let x = 1", "").isEmpty)
        #expect(Highlight.spans(String(repeating: "let x = 1\n", count: 4000), language: "swift").isEmpty)
    }

    /// Whatever arrives, the spans stay inside the text, in order, and never overlap.
    @Test func neverBreaksOnOddText() {
        var rng = SystemRandomNumberGenerator()
        let pieces = [
            "\"", "'", "`", "/*", "*/", "//", "#", "\\", "\n", "let", "é", "👩‍💻", "0x1F", " ", "\"\"\"", "@@", "+", "-",
        ]
        for language in ["swift", "python", "js", "json", "sql", "bash", "diff", "rust", "go", "yaml"] {
            for _ in 0..<200 {
                let code = (0..<Int.random(in: 0...30, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }
                    .joined()
                var last = code.startIndex
                for s in Highlight.spans(code, language: language) {
                    #expect(s.range.lowerBound >= last && s.range.upperBound <= code.endIndex && !s.range.isEmpty)
                    last = s.range.upperBound
                }
            }
        }
    }

    @Test func whichFilesTheSystemViewerMayOpen() {
        #expect(FileKind.of("Chart.PNG") == .image)
        #expect(FileKind.of("report.pdf") == .text)
        #expect(FileKind.mayPreview("report.pdf") && FileKind.mayPreview("sheet.xlsx"))
        #expect(!FileKind.mayPreview("page.html") && !FileKind.mayPreview("logo.SVG"))
        #expect(FileKind.safeName("/tmp/a/Q3 report.pdf") == "Q3 report.pdf")
        #expect(FileKind.safeName("..") == "file" && FileKind.safeName("") == "file")
        #expect(!FileKind.safeName("a:b\nc.txt").contains(where: { $0 == ":" || $0.isNewline }))
    }
}

@Suite struct TimingTests {
    @Test func shortTimes() {
        #expect(Timing.short(0.015) == "15ms" && Timing.short(0.088) == "88ms" && Timing.short(0) == "0ms")
        #expect(Timing.short(0.9996) == "1s" && Timing.short(1.24) == "1.2s" && Timing.short(2.0) == "2s")
        #expect(Timing.short(9.96) == "10s" && Timing.short(48.4) == "48s")
        #expect(Timing.short(205) == "3m 25s" && Timing.short(7500) == "2h 5m")
        #expect(Timing.short(-3) == "0ms" && Timing.short(.nan) == "0ms" && Timing.short(.infinity) == "0ms")
    }

    private func item(_ id: String, _ c: ChatItem.Content, _ at: Double?) -> ChatItem {
        ChatItem(id: id, content: c, date: at.map { Date(timeIntervalSince1970: 1_000_000 + $0) })
    }

    @Test func howLongEachTurnTook() {
        let tool = ChatItem.Content.tool(ToolRun(name: "read_file", detail: "a.py"))
        let items = [
            item("u1", .user(text: "go", attachments: [], delivery: .sent), 0),
            item("k1", .thought("hm", streaming: false), 2),
            item("t1", tool, 5),
            item("a1", .assistant(text: "First I looked.", streaming: false), 60),
            item("t2", tool, 100),
            item("a2", .assistant(text: "Done.", streaming: false), 205),
            item("u2", .user(text: "more", attachments: [], delivery: .sent), 300),
            item("t3", tool, 310),
            item("a3", .assistant(text: "Still going", streaming: true), 320),
        ]
        // The reply that ended the first turn carries its whole length; the running turn has none yet.
        #expect(Timing.worked(items, running: true) == ["a2": 205])
        #expect(Timing.worked(items, running: false) == ["a2": 205, "a3": 20])
        #expect(Timing.latestWork(items) == ["t3"])
        #expect(Timing.latestWork(Array(items.prefix(6))) == ["k1", "t1", "t2"])
    }

    @Test func turnsWithoutTimesSayNothing() {
        let items = [
            item("u1", .user(text: "go", attachments: [], delivery: .sent), nil),
            item("a1", .assistant(text: "ok", streaming: false), 9),
            item("u2", .user(text: "go", attachments: [], delivery: .sent), 20),
            item("a2", .assistant(text: "ok", streaming: false), 20.2),
            item("u3", .user(text: "go", attachments: [], delivery: .sent), 30),
            item("a3", .assistant(text: "ok", streaming: false), 10),
        ]
        #expect(Timing.worked(items, running: false).isEmpty)
        #expect(Timing.worked([], running: false).isEmpty && Timing.latestWork([]).isEmpty)
    }
}

@Suite struct WorkLineTests {
    private func tool(
        _ id: String, _ name: String, _ detail: String, _ state: ToolRun.State = .done, _ s: Double? = nil
    )
        -> ChatItem
    {
        ChatItem(id: id, content: .tool(ToolRun(name: name, detail: detail, state: state, seconds: s)))
    }

    @Test func commandsInARowBecomeOneLine() {
        let items = [
            ChatItem(id: "k1", content: .thought("First look around.", streaming: false)),
            tool("t1", "read_file", "infosources.py"),
            tool("t2", "read_file", "daytrader.py"),
            tool("t3", "terminal", "cat .env.example", .done, 0.088),
            tool("t4", "terminal", "ls", .done, 0.015),
            tool("t5", "terminal", "wc -l *.py", .failed, 0.2),
            ChatItem(id: "k2", content: .thought("Now the tools.", streaming: false)),
            tool("t6", "terminal", "pwd", .running),
        ]
        let lines = WorkLine.lines(items)
        #expect(lines.map(\.id) == ["k1", "t1", "t2", "ct3", "k2", "t6"])
        guard case .commands(_, let runs, _) = lines[3] else {
            Issue.record("three commands in a row should be one line")
            return
        }
        #expect(WorkLine.title(runs) == "Ran cat .env.example + 2 commands")
        #expect(WorkLine.state(runs) == .failed)
        #expect(abs((WorkLine.seconds(runs) ?? 0) - 0.303) < 0.0001)
        // One command alone stays an ordinary step, and so does anything that isn't a command.
        if case .step = lines[5] {} else { Issue.record("a lone command is a step") }
        if case .step = lines[1] {} else { Issue.record("reading a file is a step") }
    }

    @Test func titlesAndStates() {
        let a = ToolRun(name: "terminal", detail: "make", state: .running)
        let b = ToolRun(name: "terminal", detail: "", state: .done)
        #expect(WorkLine.title([a]) == "Ran make" && WorkLine.title([a, b]) == "Ran make + 1 command")
        #expect(WorkLine.title([b, a]) == "Ran a command + 1 command" && WorkLine.title([]) == "")
        #expect(WorkLine.state([a, b]) == .running && WorkLine.state([b]) == .done)
        #expect(WorkLine.seconds([a, b]) == nil && WorkLine.lines([]).isEmpty)
    }
}

@Suite struct TunnelTests {
    private func ip(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 { a << 24 | b << 16 | c << 8 | d }

    /// Tailscale hands out 100.64.0.0 to 100.127.255.255. Anything else on a tunnel is another VPN.
    @Test func whichTunnelAddressesAreTailscale() {
        #expect(Doctor.isTailscale(address: ip(100, 64, 0, 1)) && Doctor.isTailscale(address: ip(100, 127, 255, 254)))
        #expect(!Doctor.isTailscale(address: ip(100, 63, 255, 255)) && !Doctor.isTailscale(address: ip(100, 128, 0, 0)))
        #expect(!Doctor.isTailscale(address: ip(10, 8, 0, 2)) && !Doctor.isTailscale(address: ip(198, 18, 0, 1)))
    }

    @Test func aNameThatCannotBeLookedUpMentionsDNSApps() {
        #expect(Diagnosis.otherAccount.steps.contains { $0.contains("AdGuard") && $0.contains("Tailscale DNS") })
    }
}

@Suite struct StarterTests {
    @Test func readyAutomationsAreDistinctAndFillIn() {
        let all = ReadyAutomation.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.title)).count == all.count)
        for a in all {
            #expect(!a.prompt.isEmpty && !a.schedule.isEmpty && !a.when.isEmpty && !a.summary.isEmpty)
            let filled = a.filled(Dictionary(uniqueKeysWithValues: a.blanks.map { ($0, "X") }))
            #expect(!filled.contains("{{") && !filled.contains("}}"))
        }
        #expect(all.flatMap(\.blanks).allSatisfy { !ReadyAutomation.example(for: $0).isEmpty })
        let price = all.first { $0.id == "ready-price" }!
        #expect(price.blanks == ["item", "price"])
        #expect(price.filled(["item": "an RTX 4090", "price": "$1,200"]).contains("an RTX 4090"))
    }

    @Test func startersAndPersonalitiesHaveNoDuplicates() {
        #expect(Set(Playbook.starters.map(\.id)).count == Playbook.starters.count && Playbook.starters.count >= 15)
        #expect(Set(PersonalityTemplate.all.map(\.id)).count == PersonalityTemplate.all.count)
        #expect(PersonalityTemplate.all.allSatisfy { $0.text.count > 60 })
    }

    @Test func namesAndDescriptionsReadLikeWords() {
        #expect(Wording.title("advanced-delegation") == "Advanced delegation")
        #expect(Wording.title("turn_done_notify") == "Turn done notify")
        #expect(Wording.title("github-pr-workflow") == "GitHub PR workflow")
        #expect(Wording.title("youtube_content") == "YouTube content" && Wording.title("") == "")
        #expect(
            Wording.title("owner/hermes-web-search") == "Hermes web search" && Wording.title("MCP-tools") == "MCP tools"
        )
        let p = Wording.paragraphs(
            "Two extra delegation modes for `delegate_task`, next to the built-in default. Model routes (`delegation.backend: model_map`): the agent picks one. Needs Hermes 0.22.5 or newer."
        )
        #expect(p.lead == "Two extra delegation modes for `delegate_task`, next to the built-in default.")
        #expect(p.rest.count == 2 && p.rest[1] == "Needs Hermes 0.22.5 or newer.")
        #expect(Wording.paragraphs("").lead.isEmpty && Wording.paragraphs("One line").rest.isEmpty)
    }
}

@Suite struct UsageFactsTests {
    @Test func addsUpWhatHermesReports() {
        let facts = UsageFacts([
            "daily": [
                ["day": "2026-12-10", "input_tokens": 1000, "output_tokens": 500, "sessions": 2],
                ["day": "2026-12-11", "input_tokens": 4000, "output_tokens": 2000, "sessions": 3],
                ["day": "2026-12-12", "input_tokens": 0, "output_tokens": 0, "sessions": 0],
                ["day": "2026-12-13", "input_tokens": 100, "output_tokens": 100, "sessions": 1],
            ],
            "totals": ["total_sessions": 6, "total_input": 5100, "total_output": 2600, "total_estimated_cost": 0.42],
            "tools": [
                ["tool_name": "read_file", "count": 30], ["tool_name": "terminal", "count": 12],
                ["tool_name": "search_files", "count": 5],
            ],
            "skills": ["top_skills": [["skill": "plan", "total_count": 7]]],
            "by_model": [["model": "local/qwen3", "sessions": 5], ["model": "", "sessions": 1]],
        ])
        #expect(facts.chats == 6 && facts.tokens == 7700 && facts.cost == 0.42)
        #expect(facts.activeDays == 3 && facts.streak == 2 && facts.busiest?.day == "2026-12-11")
        #expect(facts.work.first?.count ?? 0 >= 30 && facts.skills == [.init(name: "plan", count: 7)])
        #expect(facts.models == [.init(name: "qwen3", count: 5)])
        #expect(facts.pages == 7)  // 2,600 tokens out is about 1,950 words
    }

    @Test func nothingReportedIsNothing() {
        let facts = UsageFacts(.null)
        #expect(
            facts.tokens == 0 && facts.streak == 0 && facts.busiest == nil && facts.perActiveDay == 0
                && facts.pages == 0)
    }
}

@Suite struct ConnectTests {
    @Test func everyListedAppIsWellFormed() {
        let all = ConnectableApp.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.address)).count == all.count)
        for a in all {
            #expect(a.id.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "-" }, "\(a.id)")
            #expect(URL(string: a.address)?.scheme == "https" && URL(string: a.address)?.host() != nil, "\(a.id)")
            #expect(!a.summary.isEmpty && a.summary.hasSuffix("."))
            if case .key(let steps, let page) = a.access {
                #expect(steps.count >= 2 && URL(string: page)?.scheme == "https")
            }
        }
    }

    @Test func connectedAppsAreNotOfferedAgain() {
        let servers = [
            ServerRow(["name": "notion", "url": "https://mcp.notion.com/mcp"]),
            ServerRow(["name": "issues", "url": "https://mcp.linear.app/sse"]),
        ].compactMap { $0 }
        let left = ConnectableApp.missing(from: servers).map(\.id)
        #expect(!left.contains("notion") && !left.contains("linear") && left.contains("github"))
        #expect(left.count == ConnectableApp.all.count - 2)
    }

    @Test func channelFieldsAreSortedForPeople() {
        let slack = ChannelRow([
            "id": "slack", "name": "Slack",
            "env_vars": [
                [
                    "key": "SLACK_BOT_TOKEN", "prompt": "Slack Bot Token (xoxb-...)", "required": true,
                    "help": "Copy it.", "url": "https://api.slack.com/apps",
                ],
                ["key": "SLACK_APP_TOKEN", "prompt": "Slack App Token (xapp-...)", "required": true],
                [
                    "key": "SLACK_ALLOWED_USERS", "prompt": "Allowed Slack member IDs", "is_list": true,
                    "is_password": false,
                ],
                [
                    "key": "SLACK_HOME_CHANNEL", "prompt": "SLACK_HOME_CHANNEL", "is_password": false,
                    "url": "http://insecure.example",
                ],
            ],
        ])!
        #expect(slack.needed.map(\.name) == ["SLACK_BOT_TOKEN", "SLACK_APP_TOKEN"])
        #expect(
            slack.people.map(\.name) == ["SLACK_ALLOWED_USERS"] && slack.extras.map(\.name) == ["SLACK_HOME_CHANNEL"])
        #expect(slack.needed[0].steps == "Copy it." && slack.needed[0].page?.host() == "api.slack.com")
        #expect(slack.extras[0].page == nil)  // only https pages are offered
        #expect(Wording.field("SLACK_HOME_CHANNEL", channel: "slack") == "Home channel")
        #expect(Wording.field("NTFY_TOPIC", channel: "ntfy") == "Topic")
        #expect(Wording.field("BLUEBUBBLES_SERVER_URL", channel: "bluebubbles") == "Server address")
        #expect(Wording.field("Slack Bot Token (xoxb-...)", channel: "slack") == "Slack Bot Token (xoxb-...)")
        #expect(ChannelGuide.of("telegram", summary: "").before.count == 3)
        #expect(ChannelGuide.of("something-new", summary: "From a plugin").what == "From a plugin")
    }

    @Test func telegramLinkMustBeTelegrams() {
        #expect(
            TelegramPairing(["pairing_id": "p1", "deep_link": "https://t.me/HermesSetupBot?start=abc"])?.id == "p1")
        #expect(TelegramPairing(["pairing_id": "p1", "deep_link": "javascript:alert(1)"]) == nil)
        #expect(TelegramPairing(["deep_link": "https://t.me/x"]) == nil)
    }
}
