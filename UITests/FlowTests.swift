import UIKit
import XCTest

/// Whole journeys through the app, and a lot of careless tapping.
@MainActor final class FlowTests: XCTestCase {
    private func launch(demo: Bool, _ environment: [String: String] = [:]) -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-installed", "YES", "-demo", demo ? "YES" : "NO"] + (demo ? [] : ["-agreed", "NO"])
        a.launchEnvironment = environment.merging(["HERMSIGHT_CLEAN": "1"]) { $1 }
        a.launch()
        return a
    }

    private func audit(_ a: XCUIApplication, _ name: String) throws {
        var problems: [String] = []
        try a.performAccessibilityAudit(for: [.dynamicType, .sufficientElementDescription, .hitRegion, .trait]) { i in
            let type = i.element?.elementType
            if type == .navigationBar || type == .keyboard || i.compactDescription.contains("partially unsupported") {
                return true
            }
            problems.append("\(name): \(i.compactDescription) [\(i.element?.label.prefix(50) ?? "")]")
            return true
        }
        XCTAssertEqual(problems, [])
    }

    func testAgreesBeforeSettingUp() throws {
        let a = launch(demo: false)
        XCTAssertTrue(a.buttons["Get started"].waitForExistence(timeout: 15))
        a.buttons["Get started"].tap()
        XCTAssertTrue(a.staticTexts["Where what you send goes"].waitForExistence(timeout: 5))
        XCTAssertFalse(a.staticTexts["Step 1 of 3"].exists)
        try audit(a, "Consent")
        a.buttons["Agree and continue"].tap()
        XCTAssertTrue(a.staticTexts["Step 1 of 3"].waitForExistence(timeout: 5))
    }

    func testReportsAProblem() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Settings"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Settings"].tap()
        let report = a.buttons["Report a problem"].firstMatch
        for _ in 0..<8 where !report.isHittable { a.swipeUp() }
        report.tap()
        XCTAssertTrue(a.navigationBars["Report a problem"].waitForExistence(timeout: 5))
        let copy = a.buttons["Copy the report"].firstMatch
        for _ in 0..<4 where !copy.exists { a.swipeUp() }
        XCTAssertFalse(copy.isEnabled, "an empty report can’t be sent")
        for _ in 0..<4 { a.swipeDown(velocity: .slow) }
        if !a.navigationBars["Report a problem"].exists { return XCTFail("the sheet closed while scrolling") }
        try audit(a, "Report")
        let box = a.descendants(matching: .any).matching(
            NSPredicate(
                format: "elementType IN %@",
                [XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue])
        ).firstMatch
        box.tap()
        box.typeText("The board stopped updating")
        a.swipeUp()
        for _ in 0..<4 where !copy.isHittable { a.swipeUp() }
        XCTAssertTrue(copy.isEnabled)
        copy.tap()
        XCTAssertTrue(a.buttons["Copied"].waitForExistence(timeout: 3))
        a.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    /// A picture of the screen, kept only when a folder is named: `TEST_RUNNER_SHOTS=/some/folder tools/uitest.sh …`.
    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        let file = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
    }

    /// What a scheduled job reported opens in full from the results list, with a way on to the job itself.
    func testOpensAScheduledResult() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Today"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Today"].tap()
        // The row is led by what the report says first, with the job's name beneath it.
        let row = a.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Two meetings today' AND label CONTAINS 'Morning brief'")
        ).firstMatch
        if !row.waitForExistence(timeout: 4) {
            let all = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All results'")).firstMatch
            for _ in 0..<6 where !all.exists { a.swipeUp() }
            XCTAssertTrue(all.waitForExistence(timeout: 5))
            all.tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the scheduled result is listed")
        row.tap()
        XCTAssertTrue(a.navigationBars["Scheduled result"].waitForExistence(timeout: 5), "it opens in full")
        XCTAssertTrue(a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Design review'")).firstMatch.exists)
        XCTAssertTrue(a.buttons["Copy"].exists)
        shot("scheduled-result")
        try audit(a, "scheduled result")
        a.buttons["Open the automation"].tap()
        XCTAssertTrue(a.tabBars.buttons["Automations"].isSelected, "and leads on to the job")
        XCTAssertTrue(a.navigationBars["Morning brief"].waitForExistence(timeout: 5), "the job itself, not the list")
    }

    /// Every tester saw each scheduled run listed as a chat that began with Hermes's instructions to itself, on Today,
    /// in Chats and in Results, and counted as new.
    func testAScheduledRunNeverShowsHermessInstructions() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Today"].waitForExistence(timeout: 15))
        let leak = NSPredicate(
            format:
                "label CONTAINS[c] 'scheduled cron job' OR label CONTAINS 'CURRENT RUN TIME' OR label CONTAINS 'email-watch'"
        )
        func look(_ place: String) {
            for _ in 0..<5 {
                XCTAssertEqual(a.descendants(matching: .any).matching(leak).count, 0, "\(place) shows a run as a chat")
                a.swipeUp()
            }
            for _ in 0..<6 { a.swipeDown() }  // back to the top, where the whole tab bar shows again
        }
        a.tabBars.buttons["Today"].tap()
        look("Today")
        let all = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All results'")).firstMatch
        for _ in 0..<6 where !all.exists { a.swipeUp() }
        if all.exists {
            all.tap()
            look("Results")
        }
        a.tabBars.buttons["Chats"].tap()
        look("Chats")
        // The run's own result is still on Today, under its job's name.
        a.tabBars.buttons["Today"].tap()
        let brief = a.buttons.matching(NSPredicate(format: "label CONTAINS 'Morning brief'")).firstMatch
        for _ in 0..<5 where !brief.exists { a.swipeUp() }
        XCTAssertTrue(brief.exists, "what a scheduled job found is still a result")
    }

    /// Stop sits where Send does, so a tap asks first. Voices and speed are offered where reading aloud is set up.
    func testGuardsStopAndOffersVoices() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        a.staticTexts["Find the best flight to Tokyo"].firstMatch.tap()
        let stop = a.buttons["Stop"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        let question = a.staticTexts["Stop what Hermes is doing?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5), "a tap on Stop asks first")
        shot("stop-asks")
        // A tap anywhere else is "no".
        a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Hermes is still working after the question is turned down")
        a.navigationBars.buttons.firstMatch.tap()
        a.tabBars.buttons["Settings"].tap()
        a.staticTexts["Manage Hermes"].firstMatch.tap()
        let voice = a.staticTexts["Voice"].firstMatch
        for _ in 0..<4 where !voice.isHittable { a.swipeUp() }
        voice.tap()
        XCTAssertTrue(a.navigationBars["Voice"].waitForExistence(timeout: 5))
        shot("voice-iphone")
        // The second pair of choices is for reading aloud; the first is for dictation.
        let named = NSPredicate(format: "label == 'Hermes'")
        let kinds = [a.buttons, a.cells, a.switches, a.otherElements].map { $0.matching(named) }
        guard let hermes = kinds.first(where: { $0.count > 0 }) else {
            return XCTFail("no Hermes choice: \(a.debugDescription.suffix(3000))")
        }
        hermes.element(boundBy: hermes.count - 1).tap()
        let other = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Storyteller'")).firstMatch
        for _ in 0..<3 where !other.isHittable { a.swipeUp() }
        XCTAssertTrue(other.waitForExistence(timeout: 5), "the voices Hermes has are listed")
        other.tap()
        XCTAssertTrue(other.isSelected, "the voice that was tapped is the one in use")
        let faster = a.buttons["1.5 times"].firstMatch
        for _ in 0..<3 where !faster.isHittable { a.swipeUp() }
        faster.tap()
        XCTAssertTrue(faster.isSelected)
        shot("voice-hermes")
        try audit(a, "Voice")
        a.buttons["1 times"].firstMatch.tap()
    }

    /// After a message is sent in a chat longer than the screen, the message is in view, not an empty stretch below it.
    func testStaysOnTheLatestMessage() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields["Message Hermes"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        let window = a.windows.firstMatch.frame
        for n in 1...10 {
            box.tap()
            box.typeText("Message number \(n) with enough words in it to wrap onto a second line of its bubble")
            a.buttons["Send"].firstMatch.tap()
            let mine = a.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Message number \(n) "))
                .firstMatch
            XCTAssertTrue(mine.waitForExistence(timeout: 5), "message \(n) is drawn after it is sent")
            Thread.sleep(forTimeInterval: 0.7)
            shot("send-\(n)")
            let last = a.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Message number'"))
            let frames = (0..<last.count).map { last.element(boundBy: $0).frame }
            XCTAssertTrue(
                frames.contains { window.contains(CGPoint(x: $0.midX, y: $0.midY)) } || a.staticTexts.count > 3,
                "something of the conversation is on screen after message \(n)")
            XCTAssertTrue(mine.exists && window.intersects(mine.frame), "message \(n) is in view: \(mine.frame)")
        }
    }

    /// Sending folds the steps of the turn before into one line, which makes the chat much shorter at a stroke. The
    /// view has to end up on the new message, not on the empty stretch where the steps used to be.
    func testStaysOnTheMessageWhenOlderStepsFold() throws {
        let a = launch(demo: true, ["HERMSIGHT_DEMO_STEPS": "70"])
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        a.staticTexts["Find the best flight to Tokyo"].firstMatch.tap()
        let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        box.typeText("And one for the way back")
        shot("fold-before")
        a.buttons["Send"].firstMatch.tap()
        // The plan and the helpers come last in this chat, so they are what should be in view.
        let end = a.staticTexts["2 helpers"].firstMatch
        for (wait, name) in [(0.8, "sent"), (6, "answered")] {
            Thread.sleep(forTimeInterval: wait)
            shot("fold-\(name)")
            XCTAssertTrue(end.exists, "the end of the chat is drawn once the message is \(name)")
            XCTAssertTrue(
                end.frame.minY > 80 && end.frame.maxY < box.frame.minY,
                "the end of the chat is in view once the message is \(name): \(end.frame), box at \(box.frame.minY)")
        }
    }

    /// An automation that has no board is offered one on the Boards tab, and the offer can be taken or turned down.
    /// Two of the sample chats opened to a bare white screen: they were listed with a preview and held nothing.
    /// A reviewer trying the app without a computer would have met that on the second tap.
    func testEverySampleChatOpensWithAConversation() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        let chats = [
            ("Apply to remote product roles", "I applied to"), ("Plan a weekend in Lisbon", "Tram 28"),
            ("Fix the checkout bug", "The total ignored the discount"),
        ]
        for (title, words) in chats {
            let row = a.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            // Clear of the bar at the bottom, which would take the tap.
            let clear = a.windows.firstMatch.frame.maxY - 260
            for _ in 0..<6 where !row.exists || row.frame.maxY > clear {
                a.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(row.waitForExistence(timeout: 5), "“\(title)” is in the list")
            row.tap()
            let said = a.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words))
                .firstMatch
            XCTAssertTrue(said.waitForExistence(timeout: 5), "“\(title)” opens with what was said")
            if title == "Fix the checkout bug" { shot("sample-chat") }
            a.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 5))
        }
    }

    /// A yes is one tap, and what it is a yes to is on the card.
    func testSaysYesWithOneTap() throws {
        let a = launch(demo: true, ["HERMSIGHT_DEMO_YES": "1"])
        openTheQuestion(a)
        let call = a.buttons["Call"].firstMatch
        XCTAssertTrue(call.waitForExistence(timeout: 5))
        XCTAssertTrue(a.staticTexts["Call (216) 555-0123?"].exists)
        XCTAssertTrue(
            a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Ask what time they close'")).firstMatch.exists)
        XCTAssertTrue(a.buttons["Don't Call"].isHittable)
        try audit(a, "A question one tap answers")
        shot("yes-button")
        let field =
            a.textFields["Or type something else"].firstMatch.exists
            ? a.textFields["Or type something else"].firstMatch : a.textViews["Or type something else"].firstMatch
        field.tap()
        a.typeText("Ask about parking too")
        XCTAssertTrue(a.buttons["Send"].firstMatch.waitForExistence(timeout: 3), "words can be sent instead")
        shot("yes-typed")
        a.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 21))
        XCTAssertTrue(call.waitForExistence(timeout: 3))
        call.tap()
        XCTAssertTrue(call.waitForNonExistence(timeout: 5), "one tap was enough")
        shot("yes-sent")
    }

    private func openTheQuestion(_ a: XCUIApplication) {
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        XCTAssertTrue(a.staticTexts["Plan my week"].firstMatch.waitForExistence(timeout: 10))
        a.staticTexts.matching(NSPredicate(format: "label == 'Plan my week'")).allElementsBoundByIndex.last?.tap()
    }

    /// A page on the person's own computer fills the screen. Needs a real one:
    /// TEST_RUNNER_PAGE=https://mac.example.ts.net tools/uitest.sh FlowTests/testAPageOnYourComputerFillsTheScreen
    func testAPageOnYourComputerFillsTheScreen() throws {
        guard let page = ProcessInfo.processInfo.environment["PAGE"] else { throw XCTSkip("No page to open") }
        let a = launch(demo: true, ["HERMSIGHT_DEMO_YES": "1", "HERMSIGHT_DEMO_PAGE": page])
        openTheQuestion(a)
        let link = a.buttons["Open Listen to the Call, on your computer"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        shot("own-link")
        link.tap()
        XCTAssertTrue(a.webViews.staticTexts.firstMatch.waitForExistence(timeout: 20), "the page is there")
        sleep(3)
        shot("own-page")
        let close = a.buttons["Close"].firstMatch
        XCTAssertTrue(close.isHittable)
        try audit(a, "A page on your computer")
        if let then = ProcessInfo.processInfo.environment["PAGE_THEN"] {
            XCTAssertTrue(a.webViews.staticTexts[then].waitForExistence(timeout: 30), "it follows what happens there")
            shot("own-page-then")
        }
        close.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5))
    }

    /// Five questions at once, as a real model asked them. Before, the card ran off both ends of the screen and
    /// could be neither scrolled nor sent.
    func testAnswersFiveQuestionsOneAtATime() throws {
        let a = launch(demo: true, ["HERMSIGHT_DEMO_ASK": "1"])
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        // The chat is named twice: on the card that says it is waiting, and in the list. The list row opens it.
        XCTAssertTrue(a.staticTexts["Plan my week"].firstMatch.waitForExistence(timeout: 10))
        let named = a.staticTexts.matching(NSPredicate(format: "label == 'Plan my week'")).allElementsBoundByIndex
        named.last?.tap()
        let screen = a.windows.firstMatch.frame
        let picks = [
            "Job search momentum: follow-ups and new openings nearby", "Yes, draft and send automatically",
            "Park them until January", "", "C-corp",
        ]
        for (n, pick) in picks.enumerated() {
            XCTAssertTrue(
                a.staticTexts["Question \(n + 1) of 5"].waitForExistence(timeout: 5), "question \(n + 1) is shown")
            let last = n == picks.count - 1
            let go = a.buttons[last ? "Send answers" : "Next"].firstMatch
            XCTAssertTrue(go.exists)
            // The whole point: the way forward is on the screen, whatever the question's length.
            XCTAssertTrue(go.frame.minY > 90 && go.frame.maxY < screen.maxY, "the button is on screen: \(go.frame)")
            XCTAssertFalse(go.isEnabled, "nothing chosen yet for question \(n + 1)")
            if n == 0 { shot("questions-1") }
            if pick.isEmpty {
                let field =
                    a.textFields["Your answer"].firstMatch.exists
                    ? a.textFields["Your answer"].firstMatch : a.textViews.firstMatch
                field.tap()
                field.typeText("Sam Example")
            } else {
                let choice = a.buttons[pick].firstMatch
                XCTAssertTrue(choice.waitForExistence(timeout: 3), "the choice “\(pick)” is shown")
                XCTAssertTrue(choice.isHittable, "the choice can be tapped")
                choice.tap()
            }
            XCTAssertTrue(go.isEnabled)
            XCTAssertTrue(go.frame.maxY < screen.maxY, "still on screen with the keyboard up: \(go.frame)")
            if last { shot("questions-5") }
            if n == 1 {
                // Going back keeps what was chosen.
                a.buttons["Back"].firstMatch.tap()
                XCTAssertTrue(a.staticTexts["Question 1 of 5"].waitForExistence(timeout: 3))
                XCTAssertTrue(a.buttons["Next"].firstMatch.isEnabled)
                a.buttons["Next"].firstMatch.tap()
                XCTAssertTrue(a.staticTexts["Question 2 of 5"].waitForExistence(timeout: 3))
            }
            go.tap()
        }
        XCTAssertTrue(a.staticTexts["Question 5 of 5"].waitForNonExistence(timeout: 5))
        let sent = a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Park them until January'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 5), "the answers were sent")
        XCTAssertTrue(sent.label.contains("Sam Example") && sent.label.contains("C-corp"))
        shot("questions-sent")
    }

    func testSuggestsABoardForAnAutomation() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Boards"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Boards"].tap()
        let make = a.buttons["Make a board for Morning brief"].firstMatch
        for _ in 0..<4 where !make.exists { a.swipeUp() }
        XCTAssertTrue(make.waitForExistence(timeout: 5), "the automation without a board is suggested")
        XCTAssertFalse(a.buttons["Make a board for Board: Job search"].exists, "a job that keeps a board is not")
        XCTAssertFalse(a.buttons["Make a board for Weekly backup check"].exists, "nor is a paused one")
        shot("idea")
        make.tap()
        XCTAssertTrue(a.navigationBars["Board from an automation"].waitForExistence(timeout: 5))
        XCTAssertTrue(a.staticTexts["Every day"].firstMatch.exists, "it updates at the automation's own pace")
        shot("idea-sheet")
        a.buttons["Cancel"].tap()
        a.buttons["Don’t suggest Morning brief"].firstMatch.tap()
        XCTAssertTrue(make.waitForNonExistence(timeout: 3), "turned down, it is not offered again")
        // The automation's own page still offers it.
        a.tabBars.buttons["Automations"].tap()
        a.staticTexts["Morning brief"].firstMatch.tap()
        XCTAssertTrue(a.buttons["Make a board from this"].waitForExistence(timeout: 5))
        a.tabBars.buttons["Settings"].tap()
        a.staticTexts["Notifications"].firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Notifications"].waitForExistence(timeout: 5))
        shot("alerts")
    }

    /// A chat with a long history shows its last message as soon as it opens, without the reader touching it.
    func testOpensALongChatAtItsEnd() throws {
        let a = launch(demo: true, ["HERMSIGHT_DEMO_LONG": ProcessInfo.processInfo.environment["LONG"] ?? "120"])
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        let row = a.staticTexts["A long history"].firstMatch
        let end = a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'That is everything so far'")).firstMatch
        for round in 1...3 {
            // The sample chat is an hour old. Just after midnight that puts it under "Yesterday", further down
            // the list than the screen shows, so look for it instead of assuming where it is.
            for _ in 0..<4 where !row.waitForExistence(timeout: round == 1 ? 4 : 2) { a.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.tap()
            let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields.firstMatch
            XCTAssertTrue(box.waitForExistence(timeout: 10))
            for (wait, name) in [(0.5, "early"), (1.6, "settled")] {
                Thread.sleep(forTimeInterval: wait)
                shot("long-\(round)-\(name)")
                guard end.exists else {
                    XCTFail("the last message is drawn, \(name), time \(round)")
                    continue
                }
                XCTAssertTrue(
                    end.frame.minY > 80 && end.frame.maxY < box.frame.minY,
                    "the last message is in view, \(name), time \(round): \(end.frame), box at \(box.frame.minY)")
            }
            a.navigationBars.buttons.firstMatch.tap()
        }
    }

    /// A picture on the clipboard goes into the message through the box's own Paste, and iOS never asks to allow it.
    func testPastesAPicture() throws {
        let size = CGSize(width: 80, height: 60)
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: size).image { c in
            UIColor.systemTeal.setFill()
            c.fill(CGRect(origin: .zero, size: size))
        }
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields["Message Hermes"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        // iOS asks before an app reads what another app copied by itself. Paste chosen in the box is never asked about.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        let chip = a.staticTexts["Pasted 1.jpg"]
        box.tap()
        let paste = a.menuItems["Paste"].firstMatch
        for _ in 0..<3 where !paste.exists {
            box.tap()
            if !paste.waitForExistence(timeout: 2) { box.press(forDuration: 1.2) }
            _ = paste.waitForExistence(timeout: 2)
        }
        shot("paste-menu")
        XCTAssertTrue(paste.exists, "the box offers Paste for a picture")
        paste.tap()
        Thread.sleep(forTimeInterval: 0.6)
        shot("paste-chosen")
        XCTAssertTrue(chip.waitForExistence(timeout: 8), "the picture is attached from the box's own Paste")
        XCTAssertFalse(allow.exists, "pasting a picture asks no permission")
        shot("pasted")
        // A file comes in the same way.
        UIPasteboard.general.setData(Data("%PDF-1.4 a small file".utf8), forPasteboardType: "com.adobe.pdf")
        for _ in 0..<3 where !paste.exists {
            box.tap()
            if !paste.waitForExistence(timeout: 2) { box.press(forDuration: 1.2) }
            _ = paste.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(paste.exists, "the box offers Paste for a file")
        paste.tap()
        let file = a.staticTexts.matching(NSPredicate(format: "label ENDSWITH '.pdf'")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 8), "the file is attached")
        XCTAssertFalse(allow.exists, "pasting a file asks no permission")
        // Nothing under + reads the clipboard, so nothing there can bring the question up either.
        a.buttons["Attach"].firstMatch.tap()
        XCTAssertTrue(a.buttons["Photos"].waitForExistence(timeout: 3))
        XCTAssertFalse(a.buttons["Paste"].exists, "there is no second Paste that iOS would ask about")
        shot("pasted-file")
    }

    func testSendsMessagesInOrder() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields["Message Hermes"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        for n in 1...3 {
            box.tap()
            box.typeText("Message number \(n)")
            a.buttons["Send"].firstMatch.tap()
        }
        let last = a.staticTexts["Message number 3"]
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        // Read once the chat has stopped moving: a reply still arriving scrolls it between one reading and the next.
        var y: [CGFloat] = []
        for _ in 0..<12 {
            let now = (1...3).map { a.staticTexts["Message number \($0)"].frame.minY }
            if now == y { break }
            y = now
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertEqual(y, y.sorted())
    }

    /// The sample data holds two boards, two goals, two playbooks and an alert. One more of each has to open.
    func testNothingIsHeldBack() throws {
        let a = launch(demo: true)
        func shows(_ title: String) { XCTAssertTrue(a.navigationBars[title].waitForExistence(timeout: 5), title) }
        func choose(_ item: String) {
            a.navigationBars.buttons["More"].firstMatch.tap()
            XCTAssertTrue(a.buttons[item].firstMatch.waitForExistence(timeout: 5), item)
            a.buttons[item].firstMatch.tap()
        }
        // Older simulators list the tabs as plain buttons rather than inside a tab bar.
        let boards = a.tabBars.buttons["Boards"].exists ? a.tabBars.buttons["Boards"] : a.buttons["Boards"].firstMatch
        XCTAssertTrue(boards.waitForExistence(timeout: 60))
        boards.tap()
        a.buttons["New board"].firstMatch.tap()
        shows("New board")
        a.buttons["Cancel"].firstMatch.tap()
        a.staticTexts["Job search"].firstMatch.tap()
        for (tool, add, editor) in [("Goals", "Set a goal", "Goal"), ("Alerts", "Add an alert", "Alert")] {
            choose(tool)
            XCTAssertTrue(a.buttons[add].firstMatch.waitForExistence(timeout: 5), add)
            a.buttons[add].firstMatch.tap()
            shows(editor)
            a.buttons["Cancel"].firstMatch.tap()
            shows(tool)
            a.navigationBars.buttons.firstMatch.tap()
        }
        choose("History")
        XCTAssertTrue(a.buttons["All"].firstMatch.waitForExistence(timeout: 5), "the whole history can be chosen")
        a.navigationBars.buttons.firstMatch.tap()
        choose("Export")
        shows("Export")
        a.buttons["Done"].firstMatch.tap()
        a.tabBars.buttons["Today"].tap()
        a.buttons["Playbooks"].firstMatch.tap()
        shows("Playbooks")
        a.buttons["New playbook"].firstMatch.tap()
        shows("New playbook")
    }

    /// A page Hermes made runs: it is tapped and it answers. Its words and its source are a tap away.
    func testAPageHermesMadeRuns() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.buttons["Made for you"].firstMatch.waitForExistence(timeout: 60))
        a.buttons["Made for you"].firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Made for you"].waitForExistence(timeout: 5))
        try audit(a, "Made for you")
        a.staticTexts["Lisbon weekend"].firstMatch.tap()
        let page = a.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["0 of 6 done"].waitForExistence(timeout: 20), "the page’s own code ran")
        page.descendants(matching: .any)["Lunch at the market"].firstMatch.tap()
        XCTAssertTrue(page.staticTexts["1 of 6 done"].waitForExistence(timeout: 5), "a tap reached it")
        try audit(a, "Page")
        a.buttons["How to show it"].firstMatch.tap()
        a.buttons["Words only"].firstMatch.tap()
        XCTAssertTrue(
            a.staticTexts["Two days, mostly on foot. Tap things as you do them."].waitForExistence(timeout: 5))
        a.buttons["How to show it"].firstMatch.tap()
        a.buttons["Source"].firstMatch.tap()
        XCTAssertTrue(
            a.staticTexts.matching(NSPredicate(format: "label CONTAINS '<!doctype html>'")).firstMatch
                .waitForExistence(timeout: 5))
        a.buttons["How to show it"].firstMatch.tap()
        a.buttons["Page"].firstMatch.tap()
        XCTAssertTrue(page.staticTexts["1 of 6 done"].waitForExistence(timeout: 5), "and it is where it was left")
        a.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Made for you"].waitForExistence(timeout: 5))
    }

    /// A link on a line of its own is a button that says where it leads. It opens over the chat, and closing it leads
    /// back to the same place.
    func testALinkOpensOverTheChat() throws {
        let a = launch(demo: true)
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 15))
        a.tabBars.buttons["Chats"].tap()
        let row = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Plan a weekend in Lisbon'")).firstMatch
        let clear = a.windows.firstMatch.frame.maxY - 260
        for _ in 0..<6 where !row.exists || row.frame.maxY > clear { a.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let link = a.buttons["Open Tram 28 times and tickets, on example.com"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the button names the site")
        try audit(a, "Chat with a link")
        shot("link-button")
        link.tap()
        let close = a.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 15), "the page opened inside the app")
        XCTAssertEqual(a.state, .runningForeground)
        shot("link-open")
        close.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5), "back in the chat")
        XCTAssertTrue(link.isHittable)
    }

    /// Hundreds of random taps, swipes, rotations and trips to the Home Screen. Seeded, so a failure can be repeated:
    /// TEST_RUNNER_SEED=7 tools/uitest.sh FlowTests/testSurvivesCarelessTapping
    func testSurvivesCarelessTapping() {
        let a = launch(demo: true)
        XCTAssertTrue(a.buttons["Today"].firstMatch.waitForExistence(timeout: 15))
        var seed = ProcessInfo.processInfo.environment["SEED"].flatMap(UInt64.init) ?? 20_261_202
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(n))
        }
        let device = XCUIDevice.shared
        for step in 0..<250 {
            switch random(20) {
            case 0: a.swipeUp(velocity: .fast)
            case 1: a.swipeDown(velocity: .fast)
            case 2: a.swipeRight()
            case 3: device.orientation = [.portrait, .landscapeLeft, .landscapeRight][random(3)]
            case 4:
                device.press(.home)
                a.activate()
            default:
                let x = 0.04 + Double(random(920)) / 1000
                let y = 0.07 + Double(random(860)) / 1000
                a.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            }
            // Links and share sheets lead elsewhere; come back.
            if a.state != .runningForeground {
                XCTAssertNotEqual(a.state, .notRunning, "stopped at step \(step)")
                a.activate()
            }
        }
        device.orientation = .portrait
        XCTAssertTrue(a.wait(for: .runningForeground, timeout: 10))
    }

    /// Only with a throwaway Hermes: TEST_RUNNER_HERMSIGHT_AUTOLOGIN="address|name|password".
    private func launchConnected() throws -> XCUIApplication {
        let login = ProcessInfo.processInfo.environment["HERMSIGHT_AUTOLOGIN"]
        try XCTSkipIf(login == nil)
        let a = launch(demo: false, ["HERMSIGHT_AUTOLOGIN": login ?? ""])
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 30))
        // The short steps after the first connection.
        let ways = ["Keep them quiet", "Not now", "Continue", "Look around on my own"]
        let end = Date(timeIntervalSinceNow: 40)
        while !a.tabBars.buttons["Chats"].isHittable, Date.now < end {
            let b = ways.map { a.buttons[$0].firstMatch }.first { $0.exists && $0.isEnabled }
            b?.tap()
            _ = a.tabBars.buttons["Chats"].waitForExistence(timeout: 1)
        }
        return a
    }

    /// Messages written while the connection keeps breaking. Run it through something that breaks it, with MESSAGES set.
    func testWritesThroughABadConnection() throws {
        let count = ProcessInfo.processInfo.environment["MESSAGES"].flatMap(Int.init) ?? 0
        try XCTSkipIf(count == 0)
        let a = try launchConnected()
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields["Message Hermes"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        for n in 1...count {
            _ = box.waitForExistence(timeout: 5)
            box.tap()
            box.typeText("Chaos \(n)")
            a.buttons["Send"].firstMatch.tap()
            // Now and then the phone is put away in the middle of it.
            if n == count / 2, ProcessInfo.processInfo.environment["KILL"] != nil {
                a.terminate()
                a.launchEnvironment = [:]
                a.launch()
                XCTAssertTrue(
                    box.waitForExistence(timeout: 2) || a.tabBars.buttons["Chats"].waitForExistence(timeout: 20))
                a.tabBars.buttons["Chats"].tap()
                break
            }
            if n % 4 == 0 {
                XCUIDevice.shared.press(.home)
                sleep(3)
                a.activate()
            }
        }
        XCTAssertTrue(a.staticTexts["Waiting to send"].waitForNonExistence(timeout: 120))
        XCTAssertFalse(a.buttons["Try again"].exists)
        sleep(ProcessInfo.processInfo.environment["KILL"] != nil ? 45 : 3)
    }

    /// The sign-in stops working in the middle of a chat. Run it with something that does that, and RESIGN set to the password.
    func testSignsInAgainInTheMiddle() throws {
        let password = ProcessInfo.processInfo.environment["RESIGN"] ?? ""
        try XCTSkipIf(password.isEmpty)
        let a = try launchConnected()
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        func send(_ s: String) {
            let box = a.textFields["Message Hermes"].firstMatch
            XCTAssertTrue(box.waitForExistence(timeout: 5))
            box.tap()
            box.typeText(s)
            a.buttons["Send"].firstMatch.tap()
        }
        send("Resign before")
        XCTAssertTrue(a.navigationBars["Sign in again"].waitForExistence(timeout: 90))
        let secret = a.secureTextFields["Password"].firstMatch
        XCTAssertTrue(secret.waitForExistence(timeout: 5))
        secret.tap()
        secret.typeText(password)
        a.buttons["Connect"].firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Sign in again"].waitForNonExistence(timeout: 30))
        // Still the same chat, and it still works.
        send("Resign after")
        XCTAssertTrue(a.staticTexts["Waiting to send"].waitForNonExistence(timeout: 30))
        XCTAssertTrue(a.staticTexts["You said: Resign after"].waitForExistence(timeout: 20))
    }

    func testAgainstARealGateway() throws {
        let a = try launchConnected()
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        let box = a.textViews.firstMatch.exists ? a.textViews.firstMatch : a.textFields["Message Hermes"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        for n in 1...3 {
            box.tap()
            box.typeText("Real message \(n)")
            a.buttons["Send"].firstMatch.tap()
        }
        XCTAssertTrue(a.staticTexts["Waiting to send"].waitForNonExistence(timeout: 30))
        XCTAssertFalse(a.buttons["Try again"].exists)
        // The replies push the first message out of sight.
        for _ in 0..<8 where !a.staticTexts["Real message 1"].exists { a.swipeDown(velocity: .fast) }
        XCTAssertTrue(a.staticTexts["Real message 1"].exists)
        a.navigationBars.buttons.firstMatch.tap()
        a.tabBars.buttons["Settings"].tap()
        let out = a.buttons["Sign out"].firstMatch
        for _ in 0..<8 where !out.isHittable { a.swipeUp() }
        let row = out.frame
        out.tap()
        // The same words, in the question that has now appeared.
        XCTAssertTrue(a.staticTexts["Sign out?"].waitForExistence(timeout: 5))
        let all = a.buttons.matching(NSPredicate(format: "label == 'Sign out'")).allElementsBoundByIndex
        all.first { $0.frame != row }?.tap()
        XCTAssertTrue(a.buttons["Get started"].waitForExistence(timeout: 15))
    }
}
