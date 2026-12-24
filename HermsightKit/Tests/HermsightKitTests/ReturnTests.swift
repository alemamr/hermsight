import Foundation
import Testing

@testable import HermsightKit

/// Coming back to a chat that kept working. On 2026-12-23 one said "No activity for 32 min" and "Still thinking 31:58"
/// over steps that had just loaded, and "Working" two seconds later.
struct ReturnTests {
    let left = Date(timeIntervalSince1970: 1_800_000_000)
    var back: Date { left.addingTimeInterval(32 * 60) }
    func ev(_ type: String, _ p: JSONValue = [:]) -> GatewayEvent { .init(type: type, sessionID: "s", payload: p) }

    /// A hidden think was under way when the phone went away.
    func away() -> Transcript {
        var t = Transcript()
        t.apply(ev("message.start"), at: left)
        t.apply(ev("thinking.delta", ["text": "◉_◉ cogitating..."]), at: left)
        t.lookedAway()
        return t
    }

    @Test func nothingIsClaimedUntilTheChatHasCaughtUp() {
        let t = away()
        #expect(!t.isStalled(now: back))
        #expect(WorkState.of(listed: true, confirmed: true, transcript: t, now: back) == .checking)
        #expect(t.live?.text == "Catching up…")
        #expect(t.live?.stepStartedAt == nil && t.live?.startedAt == nil, "no clock runs from before")
    }

    @Test func afterCatchingUpTheClockIsTheComputers() {
        var t = away()
        t.replay(ev("tool.start", ["tool_id": "a", "name": "read_file", "args": ["path": "a.txt"]]))
        #expect(t.unsure, "a fetched event is news, not proof of what is happening now")
        t.heardFromComputer(busy: true, quietFor: 14, at: back)
        #expect(!t.isStalled(now: back))
        #expect(t.live?.stepStartedAt == back.addingTimeInterval(-14))
        #expect(WorkState.of(listed: true, confirmed: true, transcript: t, now: back).isWorking)
    }

    @Test func aTurnThatReallyWentSilentStillSaysSo() {
        var t = away()
        t.heardFromComputer(busy: false, quietFor: 32 * 60, at: back)
        #expect(t.workingText(now: back) == "No activity for 32 min")
    }

    @Test func withoutThePluginItCountsFromTheReturn() {
        var t = away()
        t.caughtUp(at: back)
        #expect(!t.isStalled(now: back.addingTimeInterval(100)))
        #expect(t.live?.stepStartedAt == nil, "how long the think has taken isn't known")
        #expect(t.isStalled(now: back.addingTimeInterval(130)))
    }

    @Test func aLiveEventEndsTheDoubt() {
        var t = away()
        t.apply(ev("tool.start", ["tool_id": "a", "name": "read_file", "args": ["path": "a.txt"]]), at: back)
        #expect(!t.unsure)
        #expect(!t.isStalled(now: back))
    }

    /// The thought has its own row while it streams; the live row must not say it again.
    @Test func aThoughtOnScreenIsNotSaidTwice() {
        var t = Transcript()
        t.apply(ev("message.start"), at: left)
        t.apply(ev("reasoning.delta", ["text": "Let me compare the fees"]), at: left)
        #expect(t.live?.thoughtShown == true)
        t.apply(ev("tool.start", ["tool_id": "a", "name": "read_file", "args": ["path": "a.txt"]]), at: left)
        #expect(t.live?.thoughtShown == false)
    }

    /// Seen on 2026-12-23: Stop during a retry left "Operation interrupted: waiting for the provider to recover (cycle
    /// 3/5)." as if it were Hermes's answer.
    @Test func aStoppedTurnHasNoMadeUpAnswer() {
        let words = "Operation interrupted: waiting for the provider to recover (cycle 3/5)."
        var t = Transcript()
        t.apply(ev("message.start"), at: left)
        t.apply(ev("message.complete", ["text": .string(words), "status": "interrupted"]), at: left)
        #expect(t.items.map(\.content) == [.notice("Stopped", isError: false)])
        var stored = Transcript()
        stored.load(["display_messages": [["role": "assistant", "text": .string(words), "row_id": 3]]])
        #expect(stored.items.map(\.content) == [.notice("Stopped", isError: false)])
        var real = Transcript()
        real.load([
            "display_messages": [
                ["role": "assistant", "text": "Operation interrupted: what the log means", "row_id": 3]
            ]
        ])
        #expect(
            real.items.first?.content == .assistant(text: "Operation interrupted: what the log means", streaming: false)
        )
    }

    /// The Mac knew it was out of memory; the phone said only that "the model's service is unavailable".
    @Test func aRetrySaysWhatTheComputerKnows() {
        var t = Transcript()
        t.apply(ev("message.start"), at: left)
        t.apply(
            ev("thinking.delta", ["text": "⏳ provider temporarily unavailable — retrying in 30s (cycle 2/5)"]), at: left
        )
        #expect(t.isRetrying)
        t.heardFromComputer(
            busy: false, quietFor: 1, at: left,
            status: "Waiting for the model: out of memory on your computer, retrying (try 2 of 3)")
        #expect(t.live?.text == "Your computer is low on memory, retrying in 30 s (round 2 of 5)")
        t.apply(ev("message.delta", ["text": "Here"]), at: left)
        #expect(!t.isRetrying)
        #expect(t.live?.text == "Writing the answer")
    }
}

/// The app was closed and opened again in the middle of a real task. What Hermes had already said was on the screen
/// twice, and the clock had started over.
struct ReopenTests {
    func ev(_ type: String, _ p: JSONValue = [:]) -> GatewayEvent { .init(type: type, sessionID: "s", payload: p) }
    let said = "Good data so far, three clean online options."

    func saved() -> Transcript {
        var t = Transcript()
        t.load([
            "running": true,
            "display_messages": [
                ["role": "user", "text": "Compare banks"],
                ["role": "assistant", "text": .string(said)],
                ["role": "tool", "tool_id": "t1", "name": "web_search", "text": "found"],
            ],
        ])
        return t
    }

    func turn() -> [GatewayEvent] {
        [
            ev("message.start"), ev("message.delta", ["text": "Good data so far, "]),
            ev("message.delta", ["text": "three clean online options."]),
            ev("tool.start", ["tool_id": "t1", "name": "web_search"]),
            ev("tool.complete", ["tool_id": "t1", "name": "web_search", "result": "found"]),
        ]
    }

    func texts(_ t: Transcript) -> [String] {
        t.items.compactMap { if case .assistant(let s, _) = $0.content { s } else { nil } }
    }

    @Test func whatIsSavedIsNotShownAgain() {
        var t = saved()
        #expect(texts(t) == [said])
        t.replayTurn(turn())
        #expect(texts(t) == [said])
    }

    @Test func theAnswerBeingWrittenStillAppears() {
        var t = saved()
        t.replayTurn(turn() + [ev("message.delta", ["text": "I would pick "]), ev("message.delta", ["text": "Blue"])])
        #expect(texts(t) == [said, "I would pick Blue"])
        t.apply(ev("message.delta", ["text": "vine"]))
        #expect(texts(t) == [said, "I would pick Bluevine"])
    }

    @Test func aLongTurnWhoseStartIsOutOfReachIsStillCaughtUp() {
        var t = saved()
        t.replayTurn(Array(turn().dropFirst(2)) + [ev("message.delta", ["text": "I would pick Bluevine"])])
        #expect(texts(t) == [said, "I would pick Bluevine"])
    }

    @Test func theClockIsNotStartedByWhatHappenedEarlier() {
        var t = saved()
        t.replayTurn(turn())
        #expect(t.unsure)
        let now = Date.now
        t.heardFromComputer(busy: true, quietFor: 70, at: now)
        #expect(
            t.live?.startedAt == now.addingTimeInterval(-70) || t.live?.stepStartedAt == now.addingTimeInterval(-70))
    }

    @Test func aModelIsNamedTheWayAPersonWould() {
        #expect(Transcript.modelName("Qwen4-35B-A3B-Uncensored-oQ4e-mtp") == "Qwen4 35B")
        #expect(Transcript.modelName("mlx-community/Llama-4-8B-Instruct-4bit") == "Llama 4 8B")
        #expect(Transcript.modelName("gpt-oss-GGUF-Q4_K_M") == "Gpt Oss")
        #expect(Transcript.modelName("some_model") == "Some Model")
        #expect(Transcript.modelName("4bit") == "4bit", "never nothing")
    }
}
