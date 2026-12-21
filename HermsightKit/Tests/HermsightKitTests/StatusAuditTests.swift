import Foundation
import Testing

@testable import HermsightKit

/// Hermes's own source, where it is on this computer. Skipped where it isn't, as on CI.
private let source: URL? = {
    let path =
        ProcessInfo.processInfo.environment["HERMES_SOURCE"]
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes/hermes-agent").path
    return FileManager.default.fileExists(atPath: path + "/tui_gateway/contracts/events.py")
        ? URL(fileURLWithPath: path) : nil
}()

private func ev(_ type: String, _ p: JSONValue = [:]) -> GatewayEvent {
    GatewayEvent(type: type, sessionID: "s", payload: p, seq: nil, epoch: nil, generation: nil)
}

private func matches(_ pattern: String, in text: String) -> [String] {
    let re = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
        Range($0.range(at: 1), in: text).map { String(text[$0]) }
    }
}

struct StatusAuditTests {
    /// Every event Hermes says it sends, from its own contract and the gateway code that sends them, is either
    /// shown by the app or left out on purpose with a reason. A new one fails here until it is decided on.
    @Test(.enabled(if: source != nil)) func everyEventHermesSendsIsDecidedOn() throws {
        let root = source!
        var found = Set<String>()
        let contract = try String(
            contentsOf: root.appendingPathComponent("tui_gateway/contracts/events.py"), encoding: .utf8)
        found.formUnion(matches(#"^event\(\s*"([a-z_]+(?:\.[a-z_]+)*)""#, in: contract))
        let gateway = root.appendingPathComponent("tui_gateway")
        for f in try FileManager.default.contentsOfDirectory(atPath: gateway.path) where f.hasSuffix(".py") {
            let text = try String(contentsOf: gateway.appendingPathComponent(f), encoding: .utf8)
            found.formUnion(matches(#"_emit\(\s*"([a-z_]+(?:\.[a-z_]+)*)""#, in: text))
        }
        let client = try String(contentsOf: root.appendingPathComponent("hermes_cli/gateway_agent.py"), encoding: .utf8)
        if let r = client.range(of: "_HANDLERS = {") {
            found.formUnion(
                matches(#"^\s+"([a-z_]+(?:\.[a-z_]+)+)":"#, in: String(client[r.lowerBound...].prefix(4000))))
        }
        #expect(found.count > 50, "read Hermes's list (\(found.count))")
        let undecided = found.filter { !GatewayEvents.isKnown($0) }.sorted()
        #expect(undecided.isEmpty, "not decided on: \(undecided.joined(separator: ", "))")
    }

    /// What happened at 21:58 on 2026-12-20: oMLX's memory guard refused the prompt with a 400, Hermes waited and
    /// tried again, and its desktop app said so while the phone said "Writing the answer".
    @Test func theMemoryGuardRetryReadsAsHermesSaysIt() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("tool.start", ["tool_id": "1", "name": "computer_use", "args": ["action": "wait"]]))
        t.apply(ev("tool.complete", ["tool_id": "1", "name": "computer_use", "result": "waited 2.00s"]))
        t.apply(ev("thinking.delta", ["text": "◉_◉ pondering..."]))
        #expect(t.live?.text == "Thinking", "the spinner's noise is only thinking")
        t.apply(ev("thinking.delta", ["text": "⏳ waiting on provider — retrying in 2s (attempt 1/3)"]))
        #expect(t.live?.text == "Waiting for the model, retrying in 2 s (try 1 of 3)")
        #expect(t.cardStatus == "Waiting for the model, retrying in 2 s (try 1 of 3)", "the Lock Screen says the same")
        t.apply(ev("thinking.delta", ["text": "⏳ waiting on provider — retrying in 5s (attempt 2/3)"]))
        #expect(t.live?.text == "Waiting for the model, retrying in 5 s (try 2 of 3)")
        t.apply(ev("status.update", ["kind": "status", "text": "⚠️ Max retries (3) exhausted — trying fallback..."]))
        #expect(t.live?.text == "The model failed 3 times. Trying the backup model")
        t.apply(
            ev(
                "error",
                [
                    "message":
                        "Error code: 400 - {'error': {'message': 'oMLX prefill memory guard: Prefill would require ~36.38 GB (limit 35.40 GB). Close other apps to free RAM'}}"
                ]))
        let said = t.items.compactMap { i -> String? in
            if case .notice(let s, _) = i.content { return s }
            return nil
        }
        #expect(said.last?.hasPrefix("The model ran out of memory on your computer") == true, "\(said)")
        #expect(t.items.allSatisfy { if case .notice(let s, _) = $0.content { !s.contains("{'error'") } else { true } })
    }

    /// The owner's rule on the computer turns computer_use away from websites, pointing Hermes at its browser.
    /// That is a change of tool, not a failure, and never looks like one.
    @Test func aStepARuleTurnedAwayIsSaidPlainlyNeverAsAFailure() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("tool.start", ["tool_id": "9", "name": "computer_use", "args": ["action": "click"]]))
        let block =
            "Blocked: websites must use the browser tool (browser_navigate, browser_snapshot, browser_click, browser_type, browser_cdp ...), which drives Hermes's own real Google Chrome directly."
        t.apply(ev("tool.complete", ["tool_id": "9", "name": "computer_use", "result": ["error": .string(block)]]))
        let run = t.steps.first { $0.name == "computer_use" }
        #expect(run?.state == .done, "not a failed step")
        #expect(run?.headline == "Using Hermes’s browser instead")
        #expect(!t.items.contains { if case .notice(_, true) = $0.content { true } else { false } }, "no error shown")
        // Since 22:33 the rule sends the first click on a website to the browser tool and lets a repeat through.
        t.apply(ev("tool.start", ["tool_id": "11", "name": "computer_use", "args": ["action": "type"]]))
        t.apply(
            ev(
                "tool.complete",
                [
                    "tool_id": "11", "name": "computer_use",
                    "result": [
                        "error":
                            "Redirected: by default, click and type in websites with the browser tool (browser_click, browser_type). Repeat this call within 3 minutes to use the screen on purpose."
                    ],
                ]))
        let typed = t.steps.last { $0.name == "computer_use" }
        #expect(
            typed?.state == .done && typed?.headline == "Using Hermes’s browser instead", "\(String(describing: typed))"
        )
        // A step that really failed still says so.
        t.apply(ev("tool.start", ["tool_id": "10", "name": "terminal", "args": ["command": "ls /nope"]]))
        t.apply(
            ev(
                "tool.complete",
                [
                    "tool_id": "10", "name": "terminal", "result": ["error": "No such file or directory"],
                    "is_error": true,
                ]))
        #expect(t.steps.first { $0.name == "terminal" }?.state == .failed)
    }

    /// 22:16 on 2026-12-20, the owner's screenshots. Hermes thought for minutes after reading a file; its window
    /// said "Thinking …Let me read it… 25s" while the phone said "No activity for 4 min" and "Reading files 18:40".
    @Test func aLongThinkIsActivityAndReadsAsThinkingTimedFromWhenItBegan() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var t = Transcript()
        t.apply(ev("session.info", ["model": "Qwen4-35B-A3B-Uncensored-oQ4e-mtp"]), at: t0)
        t.apply(ev("message.start"), at: t0)
        t.apply(
            ev("tool.start", ["tool_id": "r1", "name": "read_file", "args": ["path": "notes/toolcall9f18257e.txt"]]),
            at: t0.addingTimeInterval(5))
        // Its end never reached the phone. Then Hermes thinks, out loud, for over three minutes.
        let began = t0.addingTimeInterval(20)
        for k in 0..<20 {
            t.apply(
                ev(
                    "reasoning.delta",
                    ["text": k == 19 ? "…toolcall9f18257e.txt. Let me read it…" : "Looking at the file. "]),
                at: began.addingTimeInterval(Double(k) * 10))
        }
        let now = began.addingTimeInterval(200)
        let state = WorkState.of(listed: true, confirmed: true, transcript: t, now: now)
        #expect(state.isWorking, "thinking is activity: \(state)")
        #expect(state.text?.contains("No activity") == false)
        #expect(t.between(now: now).hasPrefix("Thinking"), "\(t.between(now: now))")
        #expect(
            t.between(now: now).contains("Let me read it"), "with a short look at the thought, as the desktop shows")
        #expect(!t.steps.contains { $0.state == .running }, "the read that never said it ended is not still running")
        #expect(t.live?.stepStartedAt == began, "timed from when the think began, not the turn")
        #expect(t.cardStatus(now: now) == "Thinking", "the thought itself stays off the Lock Screen")
    }

    /// The same think, sent nowhere the phone can hear: only the plugin on the computer knows the model is at it.
    @Test func aThinkThePhoneCantHearIsStillWorkWhenTheComputerSaysSo() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var t = Transcript()
        t.apply(ev("message.start"), at: t0)
        t.apply(ev("tool.start", ["tool_id": "r1", "name": "read_file", "args": ["path": "a.txt"]]), at: t0)
        t.apply(
            ev("tool.complete", ["tool_id": "r1", "name": "read_file", "result": "ok"]), at: t0.addingTimeInterval(2))
        let later = t0.addingTimeInterval(240)
        #expect(t.isStalled(now: later), "with nothing heard, four minutes is silence")
        t.heardFromComputer(busy: true, quietFor: 0, at: later)
        #expect(!t.isStalled(now: later), "the computer says the model is at work")
        #expect(WorkState.of(listed: true, confirmed: true, transcript: t, now: later).isWorking)
    }

    /// Between steps, the words of Hermes's window, by its own timings.
    @Test func betweenStepsTheDesktopsWordsByItsTimings() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var t = Transcript()
        t.apply(ev("session.info", ["model": "Qwen4-35B-A3B-Uncensored-oQ4e-mtp"]), at: t0)
        t.apply(ev("message.start"), at: t0)
        #expect(t.between(now: t0.addingTimeInterval(3)) == "Waiting for Qwen4 35B A3B Uncensored OQ4e Mtp")
        #expect(
            t.between(now: t0.addingTimeInterval(12)) == "Waiting for Qwen4 35B A3B Uncensored OQ4e Mtp · first token")
        t.apply(
            ev("tool.start", ["tool_id": "c1", "name": "computer_use", "args": ["action": "capture"]]),
            at: t0.addingTimeInterval(14))
        let done = t0.addingTimeInterval(15)
        t.apply(ev("tool.complete", ["tool_id": "c1", "name": "computer_use", "result": "ok"]), at: done)
        #expect(t.between(now: done.addingTimeInterval(10)) == "Reviewing tool output")
        #expect(t.between(now: done.addingTimeInterval(30)) == "Continuing with Qwen4 35B A3B Uncensored OQ4e Mtp")
        #expect(
            t.between(now: done.addingTimeInterval(50))
                == "Waiting for Qwen4 35B A3B Uncensored OQ4e Mtp · taking longer than usual")
        #expect(t.live?.stepStartedAt == done, "the timer counts from the end of the last step")
        t.apply(ev("thinking.delta", ["text": "◉_◉ pondering..."]), at: done.addingTimeInterval(60))
        #expect(t.between(now: done.addingTimeInterval(70)) == "Thinking")
        #expect(t.between(now: done.addingTimeInterval(90)) == "Still thinking")
    }

    @Test func writingTheAnswerOnlyWhileTheAnswerStreams() {
        var t = Transcript()
        t.apply(ev("message.start"))
        #expect(t.live?.text != "Writing the answer")
        t.apply(ev("message.delta", ["text": "Here"]))
        #expect(t.live?.text == "Writing the answer")
    }

    @Test(arguments: [
        (
            "⏳ rate limited — resets in 2m, retrying in 30s (attempt 2/3)",
            "The model’s service is limiting requests until it resets in 2m, retrying in 30 s (try 2 of 3)"
        ),
        (
            "⏳ Provider temporarily unavailable — retrying automatically in 18s (cycle 1/5); press Esc to stop",
            "The model’s service is unavailable, retrying in 18 s (round 1 of 5)"
        ),
        (
            "⏳ loading Qwen3.6-35B-A3B into memory — 42% (responses start once the model is loaded)",
            "Loading Qwen3.6-35B-A3B into memory, 42%"
        ),
        ("⚙ processing prompt — 31%", "Reading the conversation, 31%"),
        (
            "⏳ still waiting on gpt-5.5 — 290s waiting for the first provider event (auto-reconnect: TTFB watchdog in 10s)",
            "Still waiting for gpt-5.5, 290 s without a reply"
        ),
        ("⏳ waiting on local-model — 30s with no output yet", "Waiting for local-model, 30 s with no reply yet"),
    ])
    func hermesWaitLinesInPlainWords(_ line: String, _ words: String) {
        #expect(HermesStatus.wait(line) == words)
    }

    @Test func aLineItDoesntKnowIsHermessOwnWordsCleaned() {
        let w = HermesStatus.wait("⏳ warming the cache at /home/someone/.hermes/cache/x for 3f9a8b7c6d5e4f3a2b1c")
        #expect(
            w?.contains("/home") == false && w?.contains("3f9a8b7c6d5e4f3a2b1c") == false
                && w?.contains("warming") == true)
    }
}
