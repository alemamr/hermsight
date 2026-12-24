import Foundation
import Testing

@testable import HermsightKit

/// "After I approve there's no log in the chat showing what I approved, it kind of just disappears."
struct DecisionTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func t(_ s: Double) -> Date { start.addingTimeInterval(s) }
    func d(_ p: String, _ s: Double, _ choice: String = "once", _ command: String = "rm -rf /home/sam/old") -> Decision
    {
        .init(prompt: p, choice: choice, command: command, at: t(s))
    }
    func said(_ id: String, _ s: Double) -> ChatItem {
        .init(id: id, content: .assistant(text: id, streaming: false), date: t(s))
    }
    func step(_ id: String, _ s: Double, _ command: String, _ state: ToolRun.State = .done) -> ChatItem {
        .init(id: id, content: .tool(.init(name: "terminal", detail: command, output: "", state: state)), date: t(s))
    }
    func ids(_ items: [ChatItem]) -> [String] { items.map(\.id) }

    @Test func itStandsWhereItWasDecided() {
        let items = [said("a", 0), said("b", 100)]
        #expect(ids(Decision.weave(items, [d("p1", 50), d("p2", 150)])) == ["a", "decision-p1", "b", "decision-p2"])
        #expect(Decision.weave(items, []) == items)
    }

    @Test func itComesBeforeTheStepItAllowedWhetherThatStepIsOpenOrRead() {
        let open = [said("a", 0), step("t", 10, "rm -rf /home/sam/old", .running)]
        #expect(ids(Decision.weave(open, [d("p1", 30)])) == ["a", "decision-p1", "t"])
        let read = [said("a", 0), step("t", 31, "rm -rf /home/sam/old")]
        #expect(ids(Decision.weave(read, [d("p1", 30)])) == ["a", "decision-p1", "t"])
        let finishedLive = [said("a", 0), step("t", 10, "rm -rf  /home/sam/old"), said("b", 60)]
        #expect(ids(Decision.weave(finishedLive, [d("p1", 30)])) == ["a", "decision-p1", "t", "b"])
        let another = [step("t0", 10, "ls"), step("t", 40, "rm -rf /home/sam/old")]
        #expect(ids(Decision.weave(another, [d("p1", 30)])) == ["t0", "decision-p1", "t"])
    }

    @Test func oneFromAPageNotLoadedYetIsNotPiledUpAtTheTop() {
        #expect(ids(Decision.weave([said("a", 100)], [d("old", 5)])) == ["a"])
        #expect(Decision.weave([], [d("old", 5)]).isEmpty)
    }

    @Test func itReadsWhatThePluginKeeps() throws {
        let v = try JSONValue.parse(
            #"{"prompt":"p1","choice":"deny","command":"rm -rf /home/sam/old","at":1800000050}"#)
        let got = try #require(Decision(v))
        #expect(got == d("p1", 50, "deny"))
        #expect(got.title == "You denied this" && !got.allowed)
        #expect(got.words.lowercased().contains("delete"), "in words, not as a command: \(got.words)")
        #expect(Decision(["choice": "once"]) == nil)
    }

    @Test func theComputersCopyReplacesThePhonesAndKeepsItsWords() {
        let here = Decision(prompt: "p1", choice: "once", command: "ls", reason: "why", at: t(1))
        let all = Decision.merged(
            [here, d("p0", 0)], [Decision(prompt: "p1", choice: "session", command: "", at: t(2))])
        #expect(all.map(\.prompt) == ["p0", "p1"])
        #expect(all[1].choice == "session" && all[1].command == "ls" && all[1].reason == "why" && all[1].at == t(2))
    }

    @Test func aQuestionIsNotADecision() {
        let q = PendingPrompt(id: "q", kind: .questions([]), route: .request)
        #expect(Decision(q, choice: "x", at: start) == nil)
        let a = PendingPrompt(id: "a", kind: .approval(command: "ls", reason: "", choices: []), route: .request)
        #expect(Decision(a, choice: "once", at: start)?.title == "You allowed this once")
    }
}
