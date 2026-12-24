import Foundation
import Testing

@testable import HermsightKit

/// What a real task said at 9:52 PM on 2026-12-23, when the computer had no memory left for the model.
struct FailedTurnTests {
    static let raw = """
        custom reported it was overloaded on all 3 attempts — it looks temporarily unavailable. Wait a minute and send \
        /retry, or switch models with /model. To avoid this in future, add a backup provider with `hermes fallback add`.

        Provider said: HTTP 400: oMLX prefill memory guard rejected this prompt: Prefill would require ~38.52 GB peak \
        (current 36.36 GB + KV+SDPA 2.16 GB) but the prefill limit is 36.59 GB. Close other apps to free RAM (macOS

        This turn did not complete. Some actions may already have run; verify their effects before resending.
        """
    static let plain =
        "The model ran out of memory on your computer. Close other apps there to free memory, then tap Continue."

    func notices(_ t: Transcript) -> [String] {
        t.items.compactMap { if case .notice(let s, true) = $0.content { s } else { nil } }
    }
    func answers(_ t: Transcript) -> [String] {
        t.items.compactMap { if case .assistant(let s, _) = $0.content { s } else { nil } }
    }

    @Test func aFailureIsSaidOnceInPlainWords() {
        var t = Transcript()
        t.apply(.init(type: "message.start", sessionID: "s", payload: [:]))
        t.apply(
            .init(
                type: "message.complete", sessionID: "s",
                payload: ["text": .string(Self.raw), "status": "error", "error": "overloaded"]))
        #expect(notices(t) == [Self.plain])
        #expect(answers(t).isEmpty)
    }

    @Test func itReadsTheSameWhenTheChatIsOpenedAgain() {
        for kind in ["failed_turn", ""] {
            var row: [String: JSONValue] = ["role": "assistant", "text": .string(Self.raw), "row_id": 4]
            if !kind.isEmpty { row["display_kind"] = .string(kind) }
            var t = Transcript()
            t.load(["display_messages": [.object(row)]])
            #expect(notices(t) == [Self.plain])
            #expect(answers(t).isEmpty)
        }
    }

    @Test func otherFailuresAreNamedWithoutCommandsOrCodes() {
        for (text, expected) in [
            ("custom rate-limited every one of 3 attempts — wait.\n\nProvider said: HTTP 429", "limiting requests"),
            ("custom didn't respond in time on any of 3 attempts — x\n\nProvider said: timeout", "in time"),
            ("This turn did not complete. Some actions may already have run; verify.", "stopped before finishing"),
            ("overloaded", "too busy"),
        ] {
            let s = HermesStatus.failedTurn(text) ?? ""
            #expect(s.contains(expected), "\(text)")
            #expect(!s.contains("/") && !s.contains("HTTP") && !s.contains("custom"))
        }
    }

    @Test func anAnswerAboutFailuresIsStillAnAnswer() {
        #expect(HermesStatus.failedTurn("The server was overloaded last night because of a backup.") == nil)
        #expect(HermesStatus.failedTurn("Bluevine is the best pick.") == nil)
    }
}
