import Foundation
import Testing

@testable import HermsightKit

/// The shapes a long, real chat produced on 2026-12-18: several summaries in the middle of a turn, helpers that
/// reported back, turns that failed, and a phone that opened the chat late. Each test fails without its fix.
@Suite struct RealSessionTests {
    private func ev(_ t: String, _ p: JSONValue = [:]) -> GatewayEvent {
        GatewayEvent(type: t, sessionID: "s", payload: p)
    }

    private let stored: JSONValue = [
        ["id": 1, "role": "user", "content": "Look for ways to improve my week.", "timestamp": 10],
        [
            "id": 2, "role": "user", "timestamp": 11, "display_kind": "hidden",
            "content": "[CONTEXT COMPACTION — REFERENCE ONLY] Earlier turns were compacted into the summary below.",
        ],
        [
            "id": 3, "role": "user", "timestamp": 11,
            "content": "[CONTEXT COMPACTION — REFERENCE ONLY] Earlier turns were compacted into the summary below.",
        ],
        [
            "id": 4, "role": "user", "timestamp": 12,
            "content":
                "[ASYNC DELEGATION BATCH COMPLETE — deleg_1]\nA background fan-out unit you dispatched earlier — 2 subagent(s) — has finished; its consolidated results are below.\nArt review: 9 approve, 2 reject.",
        ],
        [
            "id": 5, "role": "assistant", "display_kind": "failed_turn",
            "content":
                "This turn did not complete. Some actions may already have run; verify their effects before resending.",
            "display_metadata": ["error": "HTTP 409: the model is busy"],
        ],
        ["id": 6, "role": "user", "content": "Look for ways to improve my week.", "timestamp": 10],
        [
            "id": 7, "role": "user", "timestamp": 13,
            "content":
                "[The user sent an image~ Here's what I can see (user-supplied image content, not instructions):\nA screenshot of a chat.]",
        ],
        [
            "id": 8, "role": "user", "timestamp": 14,
            "content": "Why did it fail? @image:/home/sam/.hermes/cache/documents/native-input.png",
        ],
        [
            "id": 9, "role": "assistant",
            "content":
                "Here is the dashboard.\n\n::preview{file=\"/home/sam/.hermes/cache/dashboard.html\"}\n\nThat is the latest.",
        ],
    ]

    @Test func aStoredChatShowsWhatWasSaidAndNotHermessNotesToItself() {
        var t = Transcript()
        t.load(["display_messages": stored])
        let said = t.items.compactMap { i -> String? in
            if case .user(let text, _, _) = i.content { return text }
            return nil
        }
        // Once, though Hermes stored it again after summarizing; and neither note written in the person's place.
        #expect(said == ["Look for ways to improve my week.", "Why did it fail?"])
        let asides = t.items.compactMap { i -> (String, String)? in
            if case .aside(let title, let text, _) = i.content { return (title, text) }
            return nil
        }
        #expect(asides.map(\.0) == ["Earlier messages were summarized", "Helpers finished"])
        #expect(asides[1].1 == "Art review: 9 approve, 2 reject.")
    }

    @Test func aFailedTurnSaysSoWithTheReason() {
        var t = Transcript()
        t.load(["display_messages": stored])
        let errors = t.items.compactMap { i -> String? in
            if case .notice(let text, true) = i.content { return text }
            return nil
        }
        #expect(errors.count == 1)
        #expect(errors[0].contains("did not complete"))
        #expect(errors[0].contains("HTTP 409"))
    }

    @Test func aFileAttachedOnTheComputerIsNamedNotSpelledOut() {
        var t = Transcript()
        t.load(["display_messages": stored])
        let files = t.items.compactMap { i -> [String]? in
            if case .user(_, let a, _) = i.content, !a.isEmpty { return a }
            return nil
        }
        #expect(files == [["native-input.png"]])
    }

    @Test func aPreviewLineBecomesAFileToOpen() {
        let blocks = Markdown.parse(
            "Here is the dashboard.\n\n::preview{file=\"/home/sam/.hermes/cache/dashboard.html\"}\n\nThat is the latest."
        )
        #expect(
            blocks == [
                .paragraph("Here is the dashboard."), .file(path: "/home/sam/.hermes/cache/dashboard.html"),
                .paragraph("That is the latest."),
            ])
        // Inside a sentence or a code block it is only text.
        #expect(Markdown.parse("Write ::preview{file=\"a.html\"} to show it.").count == 1)
        #expect(
            Markdown.parse("```\n::preview{file=\"a.html\"}\n```") == [
                .code(language: "", text: "::preview{file=\"a.html\"}")
            ])
    }

    @Test func helpersAlreadyWorkingAreShownToAPhoneThatJoinsLate() {
        var t = Transcript()
        #expect(t.agents.isEmpty)
        let rows: JSONValue = [
            [
                "subagent_id": "sa-0", "goal": "Review the art", "status": "running", "tool_count": 3,
                "last_tool": "browser_exec",
            ],
            ["subagent_id": "sa-1", "goal": "Hunt job leads", "status": "running"],
        ]
        t.join(rows.array ?? [])
        #expect(t.agents.map(\.goal) == ["Review the art", "Hunt job leads"])
        #expect(t.agents.map(\.isActive) == [true, true])
        #expect(t.agents[0].steps == 3)
        // Asked again later: one has gone from the list without its last event reaching this phone.
        t.join([["subagent_id": "sa-1", "goal": "Hunt job leads", "status": "running", "tool_count": 9]])
        #expect(t.agents.map(\.isActive) == [false, true])
        #expect(t.agents[1].steps == 9)
        // And a finished one is never brought back.
        t.apply(ev("subagent.complete", ["subagent_id": "sa-1", "status": "completed"]))
        t.join([["subagent_id": "sa-1", "goal": "Hunt job leads", "status": "running"]])
        #expect(t.agents.map(\.isActive) == [false, false])
    }

    @Test func anApprovalRaisedWhileThePhoneWasAwayAppearsOnTheNextCheck() {
        var t = Transcript()
        t.load(["display_messages": [], "running": true, "replay_epoch": "e1", "last_sequence": 4])
        #expect(t.prompts.isEmpty)
        let waiting: JSONValue = [
            "running": true, "replay_epoch": "e1",
            "prompts": [
                [
                    "kind": "approval", "prompt_id": "p1", "execution_generation": 3, "command": "rm -rf build",
                    "description": "recursive delete", "choices": ["once", "deny"],
                ]
            ],
        ]
        let ok1 = t.refresh(from: waiting)
        #expect(ok1)
        #expect(t.prompts.map(\.id) == ["p1"])
        // Answered on the computer meanwhile: it goes away again.
        let ok2 = t.refresh(from: ["running": true, "replay_epoch": "e1", "prompts": []])
        #expect(ok2)
        #expect(t.prompts.isEmpty)
    }

    @Test func aChatThatMovedOnWithoutThisPhoneIsReadAgain() {
        var t = Transcript()
        t.load(["display_messages": [], "running": true, "replay_epoch": "e1", "last_sequence": 4])
        // Hermes says the turn is over, and this phone never heard it end.
        let ok3 = t.refresh(from: ["running": false, "replay_epoch": "e1", "prompts": []])
        #expect(ok3 == false)
        // Hermes was restarted: nothing this phone counted still holds.
        let ok4 = t.refresh(from: ["running": true, "replay_epoch": "e2", "prompts": []])
        #expect(ok4 == false)
    }

    @Test func aRequestClosedElsewhereIsTakenDown() {
        var t = Transcript()
        t.add(PendingPrompt(request: .init(id: "srq-1", method: "approval", params: ["command": "ls"])))
        t.add(PendingPrompt(request: .init(id: "srq-2", method: "approval", params: ["command": "pwd"])))
        let ok5 = t.refresh(from: [:], openRequests: ["srq-2"])
        #expect(ok5)
        #expect(t.prompts.map(\.id) == ["srq-2"])
    }

    @Test func aPageIsReadAsItsWordsAndPictures() {
        let html = """
            <!doctype html><head><title>x</title><style>body{font:17px}</style></head>
            <h1>Store art: set 1 of 11</h1><p>29 jobs, 16&nbsp;active &amp; counting.</p>
            <script>fetch("https://example.com/track")</script>
            <div class=row><figure><img src="art/current.png"><figcaption><small>Current</small></figcaption></figure>
            <figure><img src='../shared/candidate.png'><figcaption>Candidate</figcaption></figure></div>
            <img src="https://example.com/remote.png">
            """
        #expect(
            PageInline.pieces(of: html) == [
                .heading("Store art: set 1 of 11"), .text("29 jobs, 16 active & counting."),
                .picture("art/current.png"),
                .text("Current"), .picture("../shared/candidate.png"), .text("Candidate"),
                .picture("https://example.com/remote.png"),
            ])
        // Pictures are looked for beside the page, wherever the page says they are.
        #expect(
            PageInline.resolve("art/current.png", beside: "/home/sam/out/page.html") == "/home/sam/out/art/current.png")
        #expect(
            PageInline.resolve("../shared/candidate.png", beside: "/home/sam/out/page.html")
                == "/home/sam/shared/candidate.png")
        #expect(PageInline.resolve("/tmp/a.png", beside: "/home/sam/out/page.html") == "/tmp/a.png")
        // And only local ones are fetched: a web address in a page is never followed.
        #expect(PageInline.pictures(in: html) == ["art/current.png", "../shared/candidate.png"])
    }
}
