import XCTest

/// The app with the sample data as a real, untidy Hermes produces it: jobs named for programs, reports laid out for
/// a chat app, a script that died with a traceback, results nobody opened, a helper asking for a code by way of a
/// note. Every screen is walked, and every word on it has to be one a person would write. See docs/UX-BAR.md.
@MainActor final class ReadableTests: XCTestCase {
    private var wrong: [String] = []

    private func launch() -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-installed", "YES", "-demo", "YES"]
        a.launchEnvironment = ["HERMSIGHT_CLEAN": "1", "HERMSIGHT_DEMO_ROUGH": "1"]
        a.launch()
        return a
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        let file = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
    }

    /// The same checks as `HumanText.problems` in the kit, which this target can't link.
    private func problems(in label: String) -> [String] {
        var out: [String] = []
        let low = label.lowercased()
        for word in ["traceback", "stderr", "stdout", "errno", "exited with code", "exit code", "exit status"]
        where low.contains(word) {
            out.append("says “\(word)”")
        }
        if label.range(of: #"(^|[\s(“"'])(~/|/)[\w.\-]+/[\w.\-/]+"#, options: .regularExpression) != nil {
            out.append("shows a file path")
        }
        if label.range(of: #"\b[A-Z][a-z]+(?:[A-Z][a-z]+)*(?:Error|Exception)\b"#, options: .regularExpression) != nil {
            out.append("names a program error")
        }
        if label.range(of: #"\b[0-9a-f]{12,}\b"#, options: .regularExpression) != nil { out.append("shows an id") }
        for token in label.split(whereSeparator: { $0.isWhitespace || ",;:()“”\"".contains($0) }) {
            let w = token.trimmingCharacters(in: CharacterSet(charactersIn: ".!?'’"))
            guard w.count > 3, w == w.lowercased(), w.contains(where: \.isLetter) else { continue }
            let hyphens = w.filter { $0 == "-" }.count
            if w.contains("_") || hyphens >= 2 { out.append("shows the program’s name “\(w)”") }
        }
        return out
    }

    /// Reads every label on screen. The one line that states a job's name on the computer does so on purpose.
    private func check(_ a: XCUIApplication, _ screen: String) {
        let texts = a.staticTexts.allElementsBoundByIndex + a.buttons.allElementsBoundByIndex
        for e in texts where e.exists {
            let label = e.label
            if label.isEmpty || label.hasPrefix("On your computer it is called")
                || label.hasPrefix("Name on your computer")
            {
                continue
            }
            for p in problems(in: label) {
                let line = "\(screen): “\(label.prefix(90))” \(p)"
                if !wrong.contains(line) { wrong.append(line) }
            }
        }
    }

    private func bring(_ e: XCUIElement, in a: XCUIApplication) {
        let clear = a.windows.firstMatch.frame.maxY - 260
        for _ in 0..<8 where !e.exists || e.frame.maxY > clear || e.frame.minY < 150 {
            if e.exists, e.frame.minY < 150 { a.swipeDown(velocity: .slow) } else { a.swipeUp(velocity: .slow) }
        }
    }

    func testEveryScreenReadsAsWrittenForAPerson() throws {
        let a = launch()
        XCTAssertTrue(a.tabBars.buttons["Today"].waitForExistence(timeout: 15))

        // Today: a request that came as a note is under "Needs you", with a way to answer it.
        let ask = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dexi needs a 6-digit code'")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "the request for a code is shown as something that needs you")
        XCTAssertTrue(ask.label.contains("Enter the code"))
        check(a, "Today")
        shot("readable-today")
        ask.tap()
        XCTAssertTrue(a.navigationBars["Hermes is asking"].waitForExistence(timeout: 5))
        XCTAssertTrue(a.buttons["Send to Hermes"].exists)
        XCTAssertFalse(a.buttons["Send to Hermes"].isEnabled, "nothing typed yet")
        check(a, "Answering a request")
        shot("readable-answer")
        a.buttons["Cancel"].tap()

        // A suggestion says what it is and why, does it in one tap, and stays turned down.
        let fix = a.staticTexts["Fix “Manager job report”"]
        bring(fix, in: a)
        XCTAssertTrue(fix.exists, "a failing automation is offered a fix")
        check(a, "Today, suggestions")
        shot("readable-suggestions")
        a.buttons["Not now: Fix “Manager job report”"].tap()
        XCTAssertTrue(fix.waitForNonExistence(timeout: 3), "turned down, it is gone")

        // Results are named for a person and summed up, and each line of the rest of Today is checked on the way.
        // A report is led by what it calls itself, with the job's name beneath and what is in it below that.
        // Results sit above the suggestions, so the walk goes back up for them.
        for _ in 0..<6 { a.swipeDown(velocity: .fast) }
        let good = a.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Two things need you today, and everything scheduled ran.'")
        ).firstMatch
        bring(good, in: a)
        XCTAssertTrue(good.exists, "a well-written report is titled by its own first sentence")
        XCTAssertTrue(good.label.contains("Manager status relay"), "with the job it came from: \(good.label)")
        XCTAssertTrue(good.label.contains("Needs you: 2 · Done for you: 2 · Still moving: 1"), good.label)
        let report = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Job search — daily brief'")).firstMatch
        bring(report, in: a)
        XCTAssertTrue(report.exists, "a report laid out for chat is titled by its heading")
        XCTAssertTrue(report.label.contains("Proactive brief"), "under a readable job name: \(report.label)")
        XCTAssertTrue(report.label.contains("Needs you (2)"), "its preview says what is in it: \(report.label)")
        check(a, "Today, results")
        for _ in 0..<4 {
            a.swipeUp(velocity: .slow)
            check(a, "Today, further down")
        }
        for _ in 0..<5 { a.swipeDown() }

        // The result itself: headings and lists, not one paragraph.
        bring(report, in: a)
        report.tap()
        XCTAssertTrue(a.navigationBars["Scheduled result"].waitForExistence(timeout: 5))
        XCTAssertTrue(a.staticTexts["🔴 Needs you (2)"].waitForExistence(timeout: 5), "a section has its own heading")
        XCTAssertTrue(
            a.staticTexts["Choose a location for the second role: Columbus (about 2h) or wait"].exists,
            "an item is a line of its own")
        // Everything to be done with it is in view, not behind a trip to another tab.
        for action in ["Ask Hermes about this", "Run again", "Open the automation", "Share", "Keep as new"] {
            let button = a.buttons[action].firstMatch
            bring(button, in: a)
            XCTAssertTrue(button.exists, "a result’s page offers “\(action)”")
        }
        check(a, "A scheduled result")
        shot("readable-result")
        a.navigationBars.buttons.firstMatch.tap()

        // A failure: what happened, why, what to do. The computer's words only on request.
        let failed = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Manager job report'")).firstMatch
        bring(failed, in: a)
        failed.tap()
        XCTAssertTrue(a.navigationBars["A run that failed"].waitForExistence(timeout: 5))
        XCTAssertTrue(a.staticTexts["The script behind it stopped partway."].exists)
        XCTAssertTrue(a.buttons["Ask Hermes to fix it"].exists)
        XCTAssertTrue(a.buttons["Run again"].exists)
        check(a, "A run that failed")
        shot("readable-failure")
        a.buttons["Show details"].tap()
        let raw = a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Traceback'")).firstMatch
        XCTAssertTrue(raw.waitForExistence(timeout: 3), "the error itself is there for whoever asks")
        a.navigationBars.buttons.firstMatch.tap()

        // The brief: every line readable, and every line goes somewhere.
        for _ in 0..<6 { a.swipeDown() }
        a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Your brief'")).firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Your brief"].waitForExistence(timeout: 5))
        check(a, "The brief")
        shot("readable-brief")
        let slipping = a.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Manager job report, The data it reads has changed shape'")
        ).firstMatch
        bring(slipping, in: a)
        check(a, "The brief, further down")
        XCTAssertTrue(slipping.exists, "a failing job is in the brief in plain words")
        slipping.tap()
        XCTAssertTrue(a.navigationBars["Not working"].waitForExistence(timeout: 5), "a line of the brief opens")
        // What it is, why it is listed, since when, what it came from, and more than one way to settle it.
        XCTAssertTrue(a.staticTexts["Manager job report"].exists)
        for fact in ["Why it’s here", "Since", "From the automation", "Runs again"] {
            let line = a.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", fact))
            XCTAssertTrue(line.firstMatch.exists, "a loose end says “\(fact)”")
        }
        for action in [
            "Ask Hermes to fix it", "Run it again", "Open the automation", "Mark as done", "Remind me in 3 days",
        ] {
            XCTAssertTrue(a.buttons[action].firstMatch.exists, "a failing automation offers “\(action)”")
        }
        check(a, "A loose end")
        shot("readable-loose-end")
        a.buttons["Close"].tap()
        a.navigationBars.buttons.firstMatch.tap()

        // A result nobody opened for days: what it says, and a way straight to it.
        for _ in 0..<6 { a.swipeDown() }
        let all = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All ' AND label ENDSWITH 'loose ends'"))
            .firstMatch
        bring(all, in: a)
        all.tap()
        let old = a.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Manager status relay, Unread for 4 days.'")
        ).firstMatch
        bring(old, in: a)
        XCTAssertTrue(old.exists, "an unread result says how long and what it is")
        check(a, "Loose ends")
        old.tap()
        XCTAssertTrue(a.navigationBars["Not read yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(a.staticTexts["What it says"].exists, "its content is shown without opening it")
        for action in ["Open the result", "Ask Hermes about it", "Mark as read", "Remind me in 3 days"] {
            XCTAssertTrue(a.buttons[action].firstMatch.exists, "an unread result offers “\(action)”")
        }
        check(a, "An unread result")
        shot("readable-unread")
        a.buttons["Open the result"].firstMatch.tap()
        XCTAssertTrue(a.navigationBars["Scheduled result"].waitForExistence(timeout: 5), "and opens the result itself")
        a.navigationBars.buttons.firstMatch.tap()
        a.navigationBars.buttons.firstMatch.tap()

        // A result's row gives the same choices on touch and hold.
        let held = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Two things need you today'")).firstMatch
        for _ in 0..<6 { a.swipeDown() }
        bring(held, in: a)
        XCTAssertTrue(held.exists, "a result not opened yet is still listed as new")
        held.press(forDuration: 1.2)
        for action in ["Open", "Ask Hermes about this", "Run again", "Open the automation", "Rename"] {
            XCTAssertTrue(a.buttons[action].firstMatch.waitForExistence(timeout: 5), "a row’s menu offers “\(action)”")
        }
        shot("readable-row-menu")
        // And they work from there: marked as read, it leaves the new results without being opened.
        a.buttons["Mark as read"].firstMatch.tap()
        XCTAssertTrue(held.waitForNonExistence(timeout: 5), "an action taken from the row’s menu takes effect")

        // Automations: the list and the failing job's own page.
        // Scrolled down, the tab bar folds to the one tab in use. A tap on that opens it out again.
        let tab = a.tabBars.buttons["Automations"]
        if !tab.exists { a.tabBars.buttons.firstMatch.tap() }
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        let job = a.staticTexts["Manager job report"].firstMatch
        bring(job, in: a)
        XCTAssertTrue(job.exists)
        check(a, "Automations")
        job.tap()
        XCTAssertTrue(a.staticTexts["The script behind it stopped partway."].waitForExistence(timeout: 5))
        check(a, "A failing automation")
        shot("readable-automation")
        a.navigationBars.buttons.firstMatch.tap()

        // Touch and hold a job to call it what you like. The name follows it to every screen.
        let relay = a.staticTexts["Manager status relay"].firstMatch
        bring(relay, in: a)
        relay.press(forDuration: 1.2)
        XCTAssertTrue(a.buttons["Rename"].waitForExistence(timeout: 5), "touch and hold offers Rename")
        XCTAssertTrue(a.buttons["Run now"].exists && a.buttons["Pause"].exists, "and what else can be done with it")
        a.buttons["Rename"].tap()
        let field = a.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Manager status relay", "it starts from the name shown now")
        // A tap in the middle of the words puts the cursor there, and deleting then leaves the end behind.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "Session manager")
        // The keyboard is still settling when the last letter lands, and a tap then can miss the button.
        let save = a.alerts.buttons["Save"]
        for _ in 0..<6 where field.exists {
            save.tap()
            _ = field.waitForNonExistence(timeout: 2)
        }
        XCTAssertFalse(field.exists, "Save closes the question")
        XCTAssertTrue(a.staticTexts["Session manager"].waitForExistence(timeout: 10), "the list shows the new name")
        XCTAssertFalse(a.staticTexts["Manager status relay"].exists)
        shot("readable-renamed")
        let today = a.tabBars.buttons["Today"]
        if !today.exists { a.tabBars.buttons.firstMatch.tap() }
        today.tap()
        let renamed = a.buttons.matching(NSPredicate(format: "label CONTAINS 'Session manager'")).firstMatch
        bring(renamed, in: a)
        XCTAssertTrue(renamed.exists, "and so do its results on Today")
        check(a, "Today, after renaming")

        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) lines a person wouldn’t write:\n" + wrong.joined(separator: "\n"))
    }
}
