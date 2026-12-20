import Foundation
import Testing

@testable import HermsightKit

private func ev(_ type: String, _ p: JSONValue = [:], _ seq: Int? = nil) -> GatewayEvent {
    GatewayEvent(type: type, sessionID: "s", payload: p, seq: seq, epoch: nil, generation: nil)
}
private func thoughts(_ t: Transcript) -> [String] {
    t.items.compactMap { if case .thought(let s, _) = $0.content { s } else { nil } }
}
private func tool(_ t: Transcript) -> ToolRun? {
    t.items.reversed().lazy.compactMap { if case .tool(let r) = $0.content { r } else { nil } }.first
}

@Suite struct WorkTests {
    @Test func thinkingIsShownOnce() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("reasoning.delta", ["text": "One "]))
        t.apply(ev("reasoning.delta", ["text": "two"]))
        t.apply(ev("message.delta", ["text": "Hi", "offset": 0]))
        t.apply(ev("reasoning.available", ["text": "One two"]))
        #expect(thoughts(t) == ["One two"])
        t.apply(ev("message.complete", ["text": "Hi"]))
        t.apply(ev("reasoning.available", ["text": "One two"]))
        #expect(!t.isRunning && thoughts(t) == ["One two"], "a late copy must not make the chat look busy")
    }

    @Test func wholeThoughtsArriveToo() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("reasoning.available", ["text": "A"]))
        t.apply(ev("tool.start", ["tool_id": "1", "name": "terminal", "args": ["command": "ls"]]))
        t.apply(ev("tool.complete", ["tool_id": "1", "name": "terminal", "result_text": "ok"]))
        t.apply(ev("reasoning.available", ["text": "B"]))
        #expect(thoughts(t) == ["A", "B"])
    }

    /// Hermes drives its browser with code. A step names the site it went to, and never shows a line of the code.
    @Test func aBrowserStepNamesTheSiteAndNeverTheCode() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(
            ev(
                "tool.start",
                [
                    "tool_id": "1", "name": "browser_exec",
                    "args": ["code": "new_tab(\"https://careers.example.com/apply?id=7\")\nwait_for_load()"],
                ]))
        #expect(tool(t)?.detail == "careers.example.com")
        #expect(tool(t)?.headline == "Visiting careers.example.com")
        t.apply(
            ev(
                "tool.start",
                [
                    "tool_id": "2", "name": "browser_exec", "args": ["code": "print(js(\"document.title\"))"],
                    "context": "print(js(\"document.title\"))",
                ]))
        #expect(tool(t)?.detail == "", "no site to name, so nothing of the code is shown")
        #expect(tool(t)?.headline == "Using the browser")
        t.apply(ev("tool.start", ["tool_id": "3", "name": "browser_exec", "context": "https://fares.example.com/x"]))
        #expect(tool(t)?.detail == "fares.example.com", "a step known only by its summary still names its site")
    }

    @Test func saysWhatIsHappening() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("tool.start", ["tool_id": "1", "name": "browser_navigate", "args": ["url": "https://ana.co.jp/x"]]))
        #expect(tool(t)?.kind == .browser && tool(t)?.detail == "ana.co.jp")
        #expect(t.live?.kind == .browser && t.live!.text.contains("ana.co.jp"))
        t.apply(ev("tool.progress", ["tool_id": "1", "percent": 250, "message": "Loading"]))
        #expect(tool(t)?.progress == 1)
        t.apply(
            ev("tool.complete", ["tool_id": "1", "name": "browser_navigate", "result_text": "\u{1B}[31mred\u{1B}[0m"]))
        #expect(tool(t)?.output == "red" && tool(t)?.progress == nil)
        #expect(t.steps.count == 1)
    }

    // Sam's Lock Screen said "Done" while two helpers were still working, then showed nothing.
    @Test func aChatWithHelpersStillWorkingIsNotDone() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("subagent.start", ["subagent_id": "a", "goal": "Check the site"]))
        t.apply(ev("subagent.start", ["subagent_id": "b", "goal": "Check the mail"]))
        t.apply(ev("message.complete", ["text": "I started two helpers."]))
        #expect(!t.isRunning)
        #expect(t.isBusy)
        #expect(t.cardStatus == "2 helpers working")
        t.apply(ev("subagent.complete", ["subagent_id": "a", "status": "completed", "summary": "Up"]))
        #expect(t.cardStatus == "1 helper working")
        t.apply(ev("subagent.complete", ["subagent_id": "b", "status": "completed", "summary": "Fine"]))
        #expect(!t.isBusy)
        #expect(t.cardStatus == "Done")
    }

    @Test func helpersDoNotComeBack() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(ev("subagent.start", ["subagent_id": "a", "goal": "Look"]))
        t.apply(ev("subagent.complete", ["subagent_id": "a", "status": "completed", "summary": "Found"]))
        t.apply(ev("subagent.tool", ["subagent_id": "a", "tool_name": "web_search"]))
        #expect(t.agents.count == 1 && t.agents[0].state == .done && t.agents[0].summary == "Found")
        for i in 0..<500 { t.apply(ev("subagent.start", ["subagent_id": .string("h\(i)"), "goal": "x"])) }
        #expect(t.agents.count == 64)
        t.apply(ev("message.start"))
        #expect(!t.agents.contains { $0.state == .done })
    }

    @Test func aFloodStaysFast() {
        var t = Transcript()
        t.apply(ev("message.start"))
        let start = ContinuousClock.now
        for i in 0..<5000 {
            let id = JSONValue.string("\(i)")
            t.apply(ev("tool.start", ["tool_id": id, "name": "terminal", "args": ["command": "ls"]]))
            t.apply(ev("tool.complete", ["tool_id": id, "name": "terminal", "result_text": "ok"]))
        }
        for _ in 0..<20_000 { t.apply(ev("reasoning.delta", ["text": "word "])) }
        #expect(t.steps.count == 5000)
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(thoughts(t).last!.count <= 40_000)
    }

    @Test func hoursOfOutputFitInMemory() {
        var t = Transcript()
        t.apply(ev("message.start"))
        let out = JSONValue.string(String(repeating: "x", count: 50_000))
        for i in 0..<2000 {
            let id = JSONValue.string("\(i)")
            t.apply(ev("tool.start", ["tool_id": id, "name": "terminal"]))
            t.apply(ev("tool.complete", ["tool_id": id, "name": "terminal", "result_text": out]))
        }
        let total = t.steps.reduce(0) { $0 + $1.output.utf8.count }
        #expect(total < 7_000_000, "\(total)")
        #expect(t.steps.last!.output.count == 20_000)
    }

    @Test func hugeOutputIsCut() {
        var t = Transcript()
        let big = String(repeating: "\u{1B}[1mx\u{1B}[0m", count: 300_000)
        t.apply(ev("message.start"))
        let start = ContinuousClock.now
        t.apply(ev("tool.complete", ["tool_id": "1", "name": "terminal", "result_text": .string(big)]))
        #expect(tool(t)!.output.count <= 20_000)
        #expect(ContinuousClock.now - start < .seconds(1))
    }
}

@Suite struct CommandTests {
    let known = SlashCommand.parse([
        "categories": [
            ["name": "Session", "pairs": [["/plan", "Plan first (usage: /plan <text>)"], ["/skin", "x"]]]
        ],
        "skills": ["/trip": "x"], "pairs": [["/trip", "Plan a trip"], ["/plan", "again"]],
    ])

    @Test func catalog() {
        #expect(known.map(\.name) == ["/plan", "/trip"])
        #expect(known[0].usage == "/plan <text>" && known[0].needsText && known[1].isSkill)
        #expect(SlashCommand.matches(known, "/tr").map(\.name) == ["/trip"])
        #expect(SlashCommand.matches(known, "FIRST").map(\.name) == ["/plan"])
    }

    @Test(arguments: [
        ("/home/me/file.txt is broken", CommandRoute.message), ("// comment", .message), ("hello /plan", .message),
        ("/plan a trip", .run("/plan a trip")), ("/PLAN x", .run("/PLAN x")), ("/nope", .message), ("/", .message),
        ("/undo 3", .undo(3)), ("/undo -5", .undo(1)), ("/undo 999999999999999999999", .undo(1)), ("/bg", .help),
        ("/bg  clean up\nnow ", .background("clean up\nnow")), ("/clear", .newChat("")), ("/yolo", .run("/yolo")),
        ("/title", .run("/title")), ("/title New name", .rename("New name")), ("/q later", .queue("later")),
    ]) func routes(_ text: String, _ want: CommandRoute) { #expect(CommandRoute.of(text, known: known) == want) }

    @Test func answers() {
        #expect(CommandResult(["output": "\u{1B}[32mok\u{1B}[0m"], command: "/x") == .output("ok"))
        #expect(CommandResult([:], command: "/x") == .output("Done."))
        #expect(CommandResult(["type": "alias", "target": "/y"], command: "/x") == .again("/y"))
        #expect(CommandResult(["type": "skill", "message": "m"], command: "/x") == .submit("m", shown: "/x"))
    }
}

@Suite struct ManageTests {
    @Test func memoryIsPairedWithItsText() {
        let v: JSONValue = [
            "nodes": [
                ["id": "s", "kind": "skill"], ["id": "memory:user:0", "kind": "memory", "label": "Likes…"],
                ["id": "memory:memory:0", "kind": "memory", "label": "Uses…"],
            ],
            "memory": [["body": "Likes tea", "source": "profile"], ["body": "Uses git", "source": "memory"]],
        ]
        let m = MemoryNote.all(v)
        #expect(m.map(\.text) == ["Likes tea", "Uses git"] && m.map(\.aboutYou) == [true, false])
        #expect(m.map(\.id) == ["memory:user:0", "memory:memory:0"])
    }

    @Test func onlySafePagesAreOpened() {
        #expect(SignInFlow(["flow_id": "a", "authorization_url": "https://x.com/a"])?.page != nil)
        #expect(SignInFlow(["flow_id": "a", "authorization_url": "javascript:alert(1)"])?.page == nil)
        #expect(ChannelRow(["id": "a", "docs_url": "file:///etc/passwd"])?.help == nil)
    }

    @Test func keysAreSecretUnlessHermesSaysOtherwise() {
        let c = ChannelRow([
            "id": "t", "env_vars": [["key": "A"], ["key": "B", "is_password": false, "is_set": true]],
        ])!
        #expect(c.keys.map(\.secret) == [true, false] && c.keys.map(\.isSet) == [false, true])
    }

    @Test func actionsEnd() {
        let a = LongAction(["running": false, "exit_code": 1, "lines": ["\u{1B}[1mbad\u{1B}[0m"]])
        #expect(!a.running && a.code == 1 && a.lines == ["bad"])
    }
}

/// The owner often saw "working" while Hermes did nothing. Reproduced in the lab: after a restart Hermes marked a chat
/// as running to deliver a helper's report, then never ran the turn. Hermes kept saying "running" for minutes.
struct PhantomWorkTests {
    private func ev(_ type: String, _ p: JSONValue = [:]) -> GatewayEvent {
        GatewayEvent(type: type, sessionID: "s", payload: p, seq: nil, epoch: nil, generation: nil)
    }

    @Test func aTurnThatSaysNothingForTwoMinutesIsNotCalledWorking() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var t = Transcript()
        t.apply(ev("message.start"), at: start)
        #expect(t.workingText(now: start.addingTimeInterval(30)) != "")
        #expect(!t.isStalled(now: start.addingTimeInterval(110)))
        #expect(t.isStalled(now: start.addingTimeInterval(130)))
        #expect(t.workingText(now: start.addingTimeInterval(4 * 60 + 10)) == "No activity for 4 min")
        // Hermes keeps saying how a running chat stands. That isn't progress, and in the lab it hid a silent turn.
        for type in ["status.update", "session.info", "session.usage", "session.control.update"] {
            t.apply(ev(type, ["running": true]), at: start.addingTimeInterval(200))
        }
        #expect(t.isStalled(now: start.addingTimeInterval(210)))
        // Real work from the computer for this chat means it is doing something again.
        t.apply(ev("message.delta", ["text": "Still here"]), at: start.addingTimeInterval(300))
        #expect(!t.isStalled(now: start.addingTimeInterval(320)))
    }

    @Test func aChatOpenedWhileHermesSaysRunningCountsFromItsLastMessage() {
        let now = Date.now
        var t = Transcript()
        t.load([
            "running": true,
            "display_messages": [
                [
                    "role": "user", "text": "Check the sites", "row_id": 1,
                    "timestamp": .number(now.timeIntervalSince1970 - 600),
                ]
            ],
        ])
        #expect(t.isRunning)
        #expect(t.isStalled(now: now))
        #expect(t.workingText(now: now) == "No activity for 10 min")
        #expect(t.cardStatus(now: now) == "No activity for 10 min")
    }

    @Test func catchingUpOnOpeningIsNotNewActivity() {
        let now = Date.now
        var t = Transcript()
        t.load([
            "running": true,
            "display_messages": [
                [
                    "role": "user", "text": "Check the sites", "row_id": 1,
                    "timestamp": .number(now.timeIntervalSince1970 - 400),
                ]
            ],
        ])
        t.replay(ev("message.start"))
        t.replay(ev("message.delta", ["text": "Starting"]))
        #expect(t.isStalled(now: now), "what happened minutes ago, fetched now, is not activity now")
    }

    @Test func aRealTurnStaysWorking() {
        var t = Transcript()
        t.apply(ev("message.start"))
        #expect(!t.isStalled(now: .now))
        #expect(t.workingText(now: .now) != "No activity for 0 min")
    }
}

/// The ways a chat could be called working in daily use while Hermes was doing nothing. Each was seen to fail
/// before the rule in WorkState was written.
struct PhantomCausesTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func ev(_ type: String, _ p: JSONValue = [:]) -> GatewayEvent {
        GatewayEvent(type: type, sessionID: "s", payload: p, seq: nil, epoch: nil, generation: nil)
    }
    private func midTurn() -> Transcript {
        var t = Transcript()
        t.apply(ev("message.start"), at: start)
        t.apply(
            ev("tool.start", ["tool_id": "1", "name": "terminal", "context": "ls"]), at: start.addingTimeInterval(5))
        return t
    }

    @Test func backFromTheBackgroundItChecksBeforeSayingWorking() {
        // The turn ended while the app was suspended. The list and the chat are both as they were when it left.
        let s = WorkState.of(listed: true, confirmed: false, transcript: midTurn(), now: start.addingTimeInterval(20))
        #expect(s == .checking)
    }

    @Test func afterHermesReloadsMidTurnAStaleChatIsNotWorking() {
        // Hermes restarted and the turn is gone. Until the app looks again it can't tell; once it has, it's idle.
        let t = midTurn()
        #expect(
            WorkState.of(listed: true, confirmed: false, transcript: t, now: start.addingTimeInterval(40)) == .checking)
        #expect(WorkState.of(listed: false, confirmed: true, transcript: t, now: start.addingTimeInterval(45)) == .idle)
    }

    @Test func withTheConnectionLostItSaysCheckingNotWorking() {
        let s = WorkState.of(listed: true, confirmed: false, transcript: midTurn(), now: start.addingTimeInterval(10))
        #expect(s.text == "Checking…")
        #expect(!s.isWorking)
    }

    @Test func aHelperThatWasKilledDoesNotKeepTheChatWorking() {
        var t = Transcript()
        t.apply(ev("message.start"), at: start)
        t.apply(ev("subagent.start", ["subagent_id": "a", "goal": "Check the site"]), at: start.addingTimeInterval(5))
        t.apply(ev("message.complete", ["text": "A helper is checking."]), at: start.addingTimeInterval(8))
        // Its process was killed: no word from it again, and Hermes lists nothing running.
        let later = start.addingTimeInterval(3 * 60)
        #expect(WorkState.of(listed: false, confirmed: true, transcript: t, now: later) == .idle)
        #expect(!t.isBusy(now: later), "the Lock Screen card ends too")
        // A helper heard from a moment ago is still working.
        #expect(
            WorkState.of(listed: false, confirmed: true, transcript: t, now: start.addingTimeInterval(30)).isWorking)
    }

    @Test func runningAndHeardFromLatelyIsWorking() {
        let t = midTurn()
        #expect(WorkState.of(listed: true, confirmed: true, transcript: t, now: start.addingTimeInterval(30)).isWorking)
        #expect(
            WorkState.of(listed: true, confirmed: true, transcript: t, now: start.addingTimeInterval(200))
                == .quiet("No activity for 3 min"))
        #expect(WorkState.of(listed: true, confirmed: true, transcript: nil) == .checking, "not heard from yet")
    }

    @Test func aCardEndsOnlyWhenHermesAndTheChatAgree() {
        let t = midTurn()
        #expect(!WorkState.cardEnds(listed: false, transcript: t, now: start.addingTimeInterval(10)), "list lagging")
        #expect(!WorkState.cardEnds(listed: true, transcript: t, now: start.addingTimeInterval(10)))
        var done = t
        done.apply(ev("message.complete", ["text": "Done."]), at: start.addingTimeInterval(20))
        #expect(WorkState.cardEnds(listed: false, transcript: done, now: start.addingTimeInterval(25)))
        #expect(WorkState.cardEnds(listed: false, transcript: nil))
    }
}
