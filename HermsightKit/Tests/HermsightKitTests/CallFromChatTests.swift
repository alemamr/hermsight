import Foundation
import Testing
import WebKit

@testable import HermsightKit

/// "I just meant a button when it asks confirmation beforehand like when I replied yes."
struct QuickAnswerTests {
    func q(_ choices: [String], many: Bool = false, _ text: String = "Go on?") -> PendingPrompt.Question {
        .init(id: "a", text: text, choices: choices, multiSelect: many)
    }

    @Test func shortChoicesAnswerWithOneTap() {
        let a = q(["Call (Recommended)", "Don't Call"]).quickAnswers
        #expect(a.map(\.label) == ["Call", "Don't Call"])
        #expect(a.map(\.value) == ["Call (Recommended)", "Don't Call"], "Hermes gets back what it offered")
        #expect(a.map(\.isMain) == [true, false])
    }

    @Test func anythingThatTakesReadingIsPickedFirst() {
        #expect(q(["Yes", "No"], many: true).quickAnswers.isEmpty)
        #expect(q([]).quickAnswers.isEmpty)
        #expect(q(["Yes"]).quickAnswers.isEmpty)
        #expect(q(["One", "Two", "Three", "Four"]).quickAnswers.isEmpty)
        #expect(q(["Yes, draft them and I'll review before sending", "No"]).quickAnswers.isEmpty)
    }

    @Test func whatComesWithItIsUnderIt() {
        let a = q([], "Call (216) 555-0123?\nMission: Ask when they close\nLanguage: Spanish")
        #expect(a.headline == "Call (216) 555-0123?")
        #expect(a.details == "Mission: Ask when they close\nLanguage: Spanish")
        #expect(q([]).headline == "Go on?" && q([]).details.isEmpty)
    }
}

struct ChatNoteTests {
    /// The screenshot said "Run <terminal> on (plugin".
    @Test func anAnsweredPluginQuestionKeepsThePluginsWords() {
        let mark = "<terminal> (plugin approval rule)"
        let said = Decision(prompt: "p", choice: "once", command: mark, reason: "Sam would call now", at: .now)
        #expect(said.words == "Sam would call now")
        #expect(!Decision(prompt: "p", choice: "once", command: mark, at: .now).words.contains("<"))
        #expect(CommandExplainer.summary("rm -rf ~/old").isEmpty == false)
    }

    /// The screenshot showed the whole note Hermes gets when a call ends, in green, as if the person had said it.
    @Test func aBackgroundCommandThatEndedIsOneLine() throws {
        let note = """
            [IMPORTANT: Background process proc_1a2b completed normally (exit code 0).
            Command: "/home/sam/venv/bin/python" -I "/home/sam/hermes_call.py" --to "216-555-0123"
            Output:
            {"ok": true}]
            """
        var t = Transcript()
        t.load(["display_messages": [["role": "user", "text": .string(note), "row_id": 4]]])
        guard case .aside(let title, let text, _) = try #require(t.items.first).content else {
            Issue.record("shown as something the person said")
            return
        }
        #expect(title == "Background task finished")
        #expect(!text.contains("proc_") && !text.contains("{") && !text.contains("/home"))
        t.load([
            "display_messages": [
                [
                    "role": "user", "row_id": 5, "display_kind": "process_complete",
                    "text": .string(
                        note.replacingOccurrences(of: "completed normally (exit code 0)", with: "exited (exit code 1)")),
                ]
            ]
        ])
        guard case .aside(let bad, _, _) = try #require(t.items.first).content else {
            Issue.record("shown as something the person said")
            return
        }
        #expect(bad == "Background task failed")
    }
}

/// "The button for opening the link works but it's still a browser window."
struct OwnPageTests {
    let hermes = URL(string: "https://mac.example.ts.net:44300")!
    func own(_ s: String) -> Bool { OwnPage.isOwn(URL(string: s)!, server: hermes) }

    @Test func onlyPagesOnTheSameComputer() {
        #expect(own("https://mac.example.ts.net:44301"))
        #expect(own("https://MAC.example.ts.net/listen?x=1"))
        #expect(!own("http://mac.example.ts.net:44301"))
        #expect(!own("https://example.ts.net:44301"))
        #expect(!own("https://mac.example.ts.net.evil.example.com"))
        #expect(!own("https://mac.example.ts.net@evil.example.com/"))
        #expect(!OwnPage.isOwn(URL(string: "https://mac.example.ts.net")!, server: nil))
    }

    @Test func itStaysThere() {
        let page = URL(string: "https://mac.example.ts.net:44301/")!
        #expect(OwnPage.stays(URL(string: "https://mac.example.ts.net:44301/more")!, on: page))
        #expect(!OwnPage.stays(URL(string: "https://mac.example.ts.net:44300/")!, on: page), "nor on to Hermes itself")
        #expect(!OwnPage.stays(URL(string: "https://example.com/")!, on: page))
    }

    @MainActor @Test func theEngineTakesTheRules() async throws {
        let json = OwnPage.blocking(to: URL(string: "https://mac.example.ts.net:44301/")!)
        #expect(json.contains(#"mac\\.example\\.ts\\.net:44301"#))
        let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "own-page-test", encodedContentRuleList: json)
        #expect(list != nil)
    }
}
