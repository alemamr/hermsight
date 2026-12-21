import Foundation
import Testing

@testable import HermsightKit

private func ev(_ type: String, _ p: JSONValue = [:]) -> GatewayEvent {
    GatewayEvent(type: type, sessionID: "s", payload: p, seq: nil, epoch: nil, generation: nil)
}

private func plan(_ items: [(String, String)]) -> JSONValue {
    .array(
        items.enumerated().map { i, x in ["id": .string("\(i + 1)"), "content": .string(x.0), "status": .string(x.1)] })
}

struct PlanTests {
    /// The checklist shows the moment Hermes writes it, from the step that writes it.
    @Test func aPlanShowsAsSoonAsHermesWritesIt() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(
            ev(
                "tool.start",
                [
                    "tool_id": "1", "name": "todo",
                    "args": ["todos": plan([("Open the dashboard", "in_progress"), ("Find Monetization", "pending")])],
                ]))
        #expect(t.todos.map(\.text) == ["Open the dashboard", "Find Monetization"])
        #expect(t.live?.planLine == "0 of 2 · Open the dashboard")
    }

    /// Hermes rewrote its plan halfway: a step added and the order changed. What was checked stays checked.
    @Test func aChangedPlanKeepsTheStepsAlreadyDone() {
        var t = Transcript()
        t.apply(ev("message.start"))
        t.apply(
            ev(
                "todo.updated",
                [
                    "todos": plan([
                        ("Open the dashboard", "completed"), ("Find Monetization", "in_progress"),
                        ("Add a pass", "pending"),
                    ])
                ]))
        t.apply(
            ev(
                "todo.updated",
                [
                    "todos": plan([
                        ("Find Monetization", "in_progress"), ("Open the dashboard", "pending"),
                        ("Check the price", "pending"), ("Add a pass", "pending"),
                    ])
                ]))
        #expect(t.todos.map(\.text) == ["Find Monetization", "Open the dashboard", "Check the price", "Add a pass"])
        #expect(t.todos.first { $0.text == "Open the dashboard" }?.isDone == true, "still checked")
        #expect(t.live?.planLine == "1 of 4 · Find Monetization")
    }

    @Test func aMergedWriteChangesOnlyWhatItNames() {
        let old = TodoItem.update(
            [], with: plan([("A", "completed"), ("B", "in_progress"), ("C", "pending")]), merge: false)
        let new = TodoItem.update(old, with: [["id": "2", "content": "B", "status": "completed"]], merge: true)
        #expect(new.map(\.status) == ["completed", "completed", "pending"])
    }

    @Test func aSkippedStepIsNotCountedAsDoneOrNext() {
        let p = TodoItem.update(
            [], with: plan([("A", "completed"), ("B", "cancelled"), ("C", "pending")]), merge: false)
        #expect(p[1].isSkipped && !p[1].isDone)
    }
}

struct PlainStepTests {
    @Test func aCommandIsNamedForWhatItDoesNeverShown() {
        let s = ToolRun(name: "terminal", detail: "ln -sfn ~/.hermes/hermes-agent/venv ~/.hermes/venv", state: .running)
        #expect(!s.headline.contains("ln -sfn"), "\(s.headline)")
        #expect(!s.headline.isEmpty)
    }

    @Test func theScreenSaysWhatItIsDoing() {
        #expect(ToolRun(name: "computer_use", detail: "wait", state: .running).headline == "Waiting for the page")
        #expect(ToolRun(name: "computer_use", detail: "capture", state: .done).headline == "Looked at the screen")
        #expect(WorkKind.glance(tool: "computer_use", action: "scroll") == "Scrolling")
        #expect(WorkKind.glance(tool: "terminal", action: nil) == "Running a command")
    }

    @Test func screenApprovalsAreInPlainWords() {
        #expect(CommandExplainer.summary("computer_use: scroll down x4") == "Scroll down on the screen")
        #expect(CommandExplainer.summary("computer_use: click element #12") == "Click on the screen")
        #expect(
            CommandExplainer.summary("computer_use: type 'create.roblox.com/dashboard'")
                == "Type “create.roblox.com/dashboard”")
        #expect(CommandExplainer.summary("computer_use: focus 'Google Chrome'") == "Switch to Google Chrome")
        #expect(CommandExplainer.summary("Allow computer_use to perform `scroll`?") == "Scroll on the screen")
        #expect(!CommandExplainer.summary("computer_use: key 'cmd+l'").contains("computer_use"))
    }

    /// The Lock Screen card says the same words whether the app or the computer wrote them.
    @Test func theCardSaysWhatThePluginSays() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../bridge/hermsight-push/live.py").standardized
        let python = try String(contentsOf: file, encoding: .utf8)
        for (action, words) in WorkKind.screen {
            #expect(python.contains("\"\(action)\": \"\(words.0)\""), "live.py says \(words.0) for \(action)")
        }
    }
}

/// Hermes drives its Chrome with DevTools commands. Each says what it did to the page.
struct BrowserStepTests {
    private func step(_ method: String, _ params: JSONValue = [:], done: Bool = true) -> String {
        var t = Transcript()
        t.apply(GatewayEvent(type: "message.start", sessionID: "s", payload: [:]))
        t.apply(
            GatewayEvent(
                type: "tool.start", sessionID: "s",
                payload: [
                    "tool_id": "b", "name": "browser_cdp", "args": ["method": .string(method), "params": params],
                ]))
        if done {
            t.apply(
                GatewayEvent(
                    type: "tool.complete", sessionID: "s",
                    payload: ["tool_id": "b", "name": "browser_cdp", "result": "{}"]))
        }
        return t.steps.last?.headline ?? ""
    }

    @Test func eachDevToolsStepSaysWhatItDid() {
        #expect(
            step(
                "Page.navigate",
                ["url": "https://create.roblox.com/dashboard/creations/experiences/8123456/monetization/passes"])
                == "Opened Monetization › Passes on create.roblox.com")
        #expect(
            step(
                "Page.navigate",
                ["url": "https://create.roblox.com/dashboard/creations/experiences/8123456/monetization/passes"],
                done: false)
                == "Opening Monetization › Passes on create.roblox.com")
        #expect(step("Runtime.evaluate", ["expression": "document.body.innerText"]) == "Read the page")
        #expect(
            step("Runtime.evaluate", ["expression": "[...document.querySelectorAll('button')].map(b => b.innerText)"])
                == "Checked the page for buttons and links")
        #expect(
            step("Input.dispatchMouseEvent", ["type": "mousePressed", "x": 120, "y": 300]) == "Clicked on the page")
        #expect(step("Input.insertText", ["text": "my secret"]) == "Typed on the page")
        #expect(step("Target.activateTarget", ["targetId": "A1"]) == "Switched tab")
    }

    @Test func neverAMethodNameOrScript() {
        for (m, p) in [
            ("Runtime.evaluate", JSONValue.object(["expression": "document.querySelector('#x').innerText"])),
            ("Page.navigate", ["url": "https://example.com/a/b"]), ("DOM.getDocument", [:]), ("Some.newThing", [:]),
        ] {
            let h = step(m, p)
            #expect(
                !h.contains(m) && !["Runtime", "Page.", "Input.", "DOM.", "Target."].contains(where: h.contains),
                "\(m): \(h)")
            #expect(!h.contains("document") && !h.contains("querySelector"), "\(m): \(h)")
        }
    }
}
