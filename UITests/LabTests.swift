import XCTest

/// Against a real Hermes in the lab (docs/LAB.md), never sample data. Each test types a line the lab plays as
/// steps, so Hermes really asks, and checks on the lab computer that the command really ran or really didn't.
/// Run with: TEST_RUNNER_LAB_ADDRESS=http://lab.localhost:PORT TEST_RUNNER_LAB_HOME=<lab folder> tools/uitest.sh LabTests
@MainActor final class LabTests: XCTestCase {
    private var address: String { ProcessInfo.processInfo.environment["LAB_ADDRESS"] ?? "" }
    private var home: String { ProcessInfo.processInfo.environment["LAB_HOME"] ?? "" }
    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    override func setUp() async throws { continueAfterFailure = false }

    private func launch(clean: Bool = true) throws -> XCUIApplication {
        try XCTSkipIf(address.isEmpty || home.isEmpty, "needs a lab: LAB_ADDRESS and LAB_HOME")
        let a = XCUIApplication()
        a.launchArguments = ["-installed", "YES", "-demo", "NO", "-agreed", "YES"]
        a.launchEnvironment = ["HERMSIGHT_AUTOLOGIN": "\(address)|tester|lab-pass-1"]
        if clean { a.launchEnvironment["HERMSIGHT_CLEAN"] = "1" }
        a.launch()
        // Past the first-run screens, which a fresh sign-in shows. Alerts are turned on: the Lock Screen tests need them.
        let on = a.buttons["Turn on alerts"].firstMatch
        if on.waitForExistence(timeout: 8) {
            on.tap()
            let allow = springboard.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        // A simulator gets no address from Apple, so setup says so after a while and offers to go on. With alerts
        // allowed before, it starts here.
        let go = a.buttons["Continue"].firstMatch
        if go.waitForExistence(timeout: 5), waitFor(go.isEnabled) { go.tap() }
        for label in ["Not now", "Look around on my own"] {
            let b = a.buttons[label]
            if b.waitForExistence(timeout: 6) { b.tap() }
        }
        let live = springboard.alerts.buttons["Allow"]  // "Allow Live Activities", asked the first time one starts
        if live.exists { live.tap() }
        XCTAssertTrue(a.tabBars.buttons["Chats"].waitForExistence(timeout: 20), "signed in to the lab")
        return a
    }

    /// A folder made on the lab computer, so a test can see whether a command removed it.
    private func folder(_ name: String) -> String { home + "/Downloads/" + name }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder(name)) }
    private func waitFor(_ ok: @autoclosure () -> Bool, _ seconds: Double = 30) -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            if ok() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return ok()
    }

    /// The offer to make alerts ring can come a few seconds after sign-in, over whatever is on screen.
    private func alertsOn(_ a: XCUIApplication) {
        let on = a.buttons["Turn on alerts"].firstMatch
        guard on.waitForExistence(timeout: 2) else { return }
        on.tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        // Already answered once, iOS asks nothing and the sheet stays: go on past it.
        for label in ["Keep them quiet", "Continue", "Not now", "Look around on my own"] {
            let b = a.buttons[label]
            if b.waitForExistence(timeout: 2) { b.tap() }
        }
    }

    private func say(_ a: XCUIApplication, _ text: String) {
        alertsOn(a)
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        // Whichever kind of text box the chat shows, once it is there.
        let box = a.descendants(matching: .any).matching(identifier: "Message Hermes")
            .matching(
                NSPredicate(
                    format: "elementType == %d OR elementType == %d", XCUIElement.ElementType.textView.rawValue,
                    XCUIElement.ElementType.textField.rawValue)
            ).firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 15), "the message box")
        box.tap()
        box.typeText(text)
        a.buttons["Send"].firstMatch.tap()
    }

    private func card(_ a: XCUIApplication, says words: String) -> XCUIElement {
        let line = a.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the approval names the action and the place: \(words)")
        return line
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(
            to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    /// The chat says what was decided, in words, and keeps saying it.
    private func recorded(_ a: XCUIApplication, _ title: String, _ words: String) {
        let row = a.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, words)
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the chat keeps a line: \(title): \(words)")
    }

    /// The app started again, with the chat about this folder open.
    private func reopened(_ folder: String) throws -> XCUIApplication {
        let a = try launch(clean: false)
        a.tabBars.buttons["Chats"].tap()
        let chat = a.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", folder)).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 20), "the chat is in the list")
        chat.tap()
        return a
    }

    // MARK: In the app

    /// Hermes writes a small game in three files and hands it over. It runs, asks its questions, and gets nowhere
    /// outside its own folder.
    func testAGameHermesWroteRunsAndStaysInItsRoom() throws {
        let a = try launch()
        say(a, "Make me a rock garden game. DO MAKE level ;; MAKE script ;; MAKE page ;; MAKE show")
        let open = a.buttons["Open index.html"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 60), "the chat hands the game over")
        open.tap()
        let page = a.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Morning, 3 rocks"].waitForExistence(timeout: 20), "its script and level load")
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(page.staticTexts["4 rocks, 1 yours"].waitForExistence(timeout: 5), "a tap plays it")
        XCTAssertTrue(a.staticTexts["Some parts were left out"].waitForExistence(timeout: 5))
        XCTAssertTrue(a.navigationBars["Rock Garden"].exists, "the page’s own name")
        shot("game-1")
        page.buttons["Name my garden"].tap()
        XCTAssertTrue(a.alerts.textFields.firstMatch.waitForExistence(timeout: 5), "its question is asked")
        shot("game-2-question")
        a.alerts.buttons["OK"].tap()
        XCTAssertTrue(a.alerts.staticTexts["Call it Zen?"].waitForExistence(timeout: 5), "and the one after it")
        a.alerts.buttons["OK"].tap()
        XCTAssertTrue(page.staticTexts["Zen"].waitForExistence(timeout: 5), "the answers reach the page")
        page.links["About rocks"].tap()
        XCTAssertTrue(a.alerts["Open example.com in your browser?"].waitForExistence(timeout: 5))
        a.alerts.buttons["Stay"].tap()
        a.buttons["Done"].firstMatch.tap()

        a.navigationBars.buttons.firstMatch.tap()  // out of the chat, where the tabs are
        XCTAssertTrue(a.tabBars.buttons["Today"].waitForExistence(timeout: 5))
        a.tabBars.buttons["Today"].tap()
        a.buttons["Made for you"].firstMatch.tap()
        let row = a.staticTexts["Rock Garden"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the list has it, by the name it gives itself")
        shot("made-list")
        row.press(forDuration: 1.2)
        a.buttons["Open the chat it came from"].firstMatch.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 20), "and leads back to its chat")

        // The app is quit and started again. The game is where it was left, though this time a list opens it.
        a.terminate()
        let b = try launch(clean: false)
        b.tabBars.buttons["Today"].tap()
        b.buttons["Made for you"].firstMatch.tap()
        XCTAssertTrue(b.staticTexts["Rock Garden"].firstMatch.waitForExistence(timeout: 20))
        b.staticTexts["Rock Garden"].firstMatch.tap()
        let again = b.webViews.firstMatch
        XCTAssertTrue(again.staticTexts["4 rocks, 1 yours"].waitForExistence(timeout: 20), "the progress was kept")
        shot("game-3-kept")
        b.buttons["How to show it"].firstMatch.tap()
        b.buttons["Start over"].firstMatch.tap()
        XCTAssertTrue(b.alerts["Start over?"].waitForExistence(timeout: 5))
        shot("game-4-start-over")
        b.alerts.buttons["Start over"].tap()
        XCTAssertTrue(again.staticTexts["Morning, 3 rocks"].waitForExistence(timeout: 20), "and can be erased")
        let log = (try? String(contentsOfFile: home + "/../steps.log", encoding: .utf8)) ?? ""
        let near = (try? String(contentsOfFile: home + "/steps.log", encoding: .utf8)) ?? ""
        XCTAssertTrue((log + near).contains("make"), "the lab’s log was read")
        XCTAssertFalse((log + near).contains("LEAK"), "nothing the game asked for left the phone")
    }

    /// Sound, video and pictures from the computer open, and the file itself can be shared.
    func testFilesOfEveryKindOpen() throws {
        let a = try launch()
        a.tabBars.buttons["Today"].tap()
        a.buttons["Made for you"].firstMatch.tap()
        for name in ["Song", "Clip", "Chart", "Plan"] {
            let row = a.staticTexts[name].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), name)
            row.tap()
            XCTAssertTrue(
                a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Share'")).firstMatch.waitForExistence(
                    timeout: 20), "\(name) opens and can be shared")
            sleep(2)
            shot("file-" + name)
            XCTAssertFalse(a.staticTexts["Can’t preview this file"].exists, name)
            a.buttons["Done"].firstMatch.tap()
        }
    }

    func testAllowRunsTheCommandOnTheComputer() throws {
        let a = try launch()
        say(
            a,
            "Clean up the lab-allow folder in Downloads. DO RUN mkdir -p ~/Downloads/lab-allow ;; RUN rm -rf ~/Downloads/lab-allow ;; SAY Allowed. The lab-allow folder was deleted."
        )
        XCTAssertTrue(waitFor(self.exists("lab-allow")), "the folder is made first")
        _ = card(a, says: "Delete the lab-allow folder in Downloads")
        shot("approval-1-card")
        a.buttons["Allow once"].firstMatch.tap()
        XCTAssertTrue(waitFor(!self.exists("lab-allow")), "Allow ran it: the folder is gone on the computer")
        let reply = a.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH 'Allowed. The lab-allow'")
        ).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 30), "and Hermes went on")
        recorded(a, "You allowed this once", "Delete the lab-allow folder in Downloads")
        shot("approval-2-allowed")
        a.terminate()
        let again = try reopened("lab-allow")
        recorded(again, "You allowed this once", "Delete the lab-allow folder in Downloads")
        shot("approval-2-allowed-reopened")
    }

    func testDenyLeavesTheComputerAsItWas() throws {
        let a = try launch()
        say(
            a,
            "Clean up the lab-deny folder in Downloads. DO RUN mkdir -p ~/Downloads/lab-deny ;; RUN rm -rf ~/Downloads/lab-deny ;; SAY Denied. Nothing was changed."
        )
        XCTAssertTrue(waitFor(self.exists("lab-deny")))
        _ = card(a, says: "Delete the lab-deny folder in Downloads")
        a.buttons["Deny"].firstMatch.tap()
        XCTAssertFalse(a.buttons["Allow once"].waitForExistence(timeout: 5) && a.buttons["Allow once"].isHittable)
        Thread.sleep(forTimeInterval: 8)
        XCTAssertTrue(exists("lab-deny"), "Deny stopped it: the folder is still there")
        recorded(a, "You denied this", "Delete the lab-deny folder in Downloads")
        shot("approval-3-denied")
    }

    func testAlwaysAllowLetsTheSameKindThroughAndSaysSo() throws {
        let a = try launch()
        say(
            a,
            "Clean up the two lab folders in Downloads. DO RUN mkdir -p ~/Downloads/lab-a1 ~/Downloads/lab-a2 ;; RUN rm -rf ~/Downloads/lab-a1 ;; RUN rm -rf ~/Downloads/lab-a2 ;; SAY Both folders were deleted."
        )
        XCTAssertTrue(waitFor(self.exists("lab-a1") && self.exists("lab-a2")))
        _ = card(a, says: "Delete the lab-a1 folder in Downloads")
        a.buttons["More"].firstMatch.tap()
        let always = a.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Always allow this kind'")).firstMatch
        XCTAssertTrue(always.waitForExistence(timeout: 5))
        XCTAssertTrue(always.label.contains("won’t ask again"), "it says what it lets through: \(always.label)")
        shot("approval-4-always-says-what-it-covers")
        always.tap()
        XCTAssertTrue(waitFor(!self.exists("lab-a1") && !self.exists("lab-a2"), 40), "both deletes ran")
        XCTAssertFalse(
            a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'lab-a2'")).firstMatch.exists
                && a.buttons["Allow once"].exists,
            "the second of the same kind was not asked about")
        XCTAssertTrue(a.staticTexts["Both gone."].waitForExistence(timeout: 30))
    }

    // MARK: Permission

    private func lab(config says: String) -> Bool {
        let text = (try? String(contentsOfFile: home + "/.hermes/config.yaml", encoding: .utf8)) ?? ""
        return text.range(of: "approvals:\\s*\\{?\\s*\\n?\\s*mode:\\s*'?\(says)'?", options: .regularExpression) != nil
    }

    private func permission(_ a: XCUIApplication, _ title: String) -> XCUIElement {
        a.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Picks a permission in chat controls, then checks it stayed picked, on the phone and on the computer.
    private func pick(_ a: XCUIApplication, _ title: String, config: String) {
        let controls = a.buttons["Model, effort and permission"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        controls.tap()
        let row = permission(a, title)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(waitFor(self.lab(config: config), 15), "the lab computer's config now says \(config)")
        Thread.sleep(forTimeInterval: 4)  // anything that would put it back has had its chance
        XCTAssertTrue(permission(a, title).isSelected, "\(title) is still the one picked")
        a.buttons["Done"].tap()
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        XCTAssertTrue((controls.value as? String ?? "").contains(title), "the chat says \(title)")
        controls.tap()
        XCTAssertTrue(permission(a, title).waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(permission(a, title).isSelected, "opened again, \(title) is still picked")
        XCTAssertTrue(lab(config: config), "and the computer still says \(config)")
        a.buttons["Done"].tap()
    }

    func testAskMeStaysPickedInAChatThatHasRun() throws {
        let a = try launch()
        say(a, "Say hello. DO SAY Hello from the lab.")
        XCTAssertTrue(a.staticTexts["Hello from the lab."].waitForExistence(timeout: 30))
        pick(a, "Ask when it matters", config: "smart")
        pick(a, "Ask me", config: "manual")
        shot("permission-ask-me-stays")
    }

    /// Hermes refuses its /approvals command while a chat is working, which is when someone is most likely to want
    /// it changed. This is the case the owner hit, in the middle of a long task.
    func testAskMeStaysPickedWhileAChatIsRunning() throws {
        let a = try launch()
        say(a, "Take your time. DO RUN sleep 75 ;; SAY Finished waiting.")
        XCTAssertTrue(a.buttons["Stop"].firstMatch.waitForExistence(timeout: 30), "the chat is running")
        pick(a, "Ask when it matters", config: "smart")
        pick(a, "Ask me", config: "manual")
        XCTAssertTrue(a.buttons["Stop"].firstMatch.exists, "and it was running the whole time")
        shot("permission-ask-me-stays-while-running")
    }

    func testAskMeStaysPickedInANewChat() throws {
        let a = try launch()
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        pick(a, "Ask when it matters", config: "smart")
        pick(a, "Ask me", config: "manual")
    }

    // MARK: Hermes's plan

    /// When Hermes finished each write of its plan, from its own log: the moment the change exists to be shown.
    private func planWrites() -> [Date] {
        let text = (try? String(contentsOfFile: home + "/.hermes/logs/agent.log", encoding: .utf8)) ?? ""
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss,SSS"
        f.timeZone = .current
        return text.split(separator: "\n").compactMap { line -> Date? in
            guard line.contains("tool todo_list completed") else { return nil }
            return f.date(from: String(line.prefix(23)))
        }
    }

    /// Waits as closely as the accessibility snapshot allows, and says when it was first seen.
    private func firstSeen(_ e: XCUIElement, within seconds: Double) -> Date? {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end, !e.exists {}
        return e.exists ? .now : nil
    }

    /// Hermes writes a five-step plan and works through it over about half a minute, adding a step halfway. Each
    /// change is on screen within a second of Hermes making it, and nothing already checked comes unchecked.
    func testTheChecklistFollowsHermesWithinASecond() throws {
        let a = try launch()
        let before = planWrites().count
        say(
            a,
            "Set up monetization for my game. DO PLAN >Open the dashboard | Find Monetization | Add a pass | Set the price | Publish ;; WAIT 6 ;; PLAN +Open the dashboard | >Find Monetization | Add a pass | Set the price | Publish ;; WAIT 6 ;; PLAN +Open the dashboard | +Find Monetization | >Check the store page | Add a pass | Set the price | Publish ;; WAIT 6 ;; PLAN +Open the dashboard | +Find Monetization | +Check the store page | +Add a pass | >Set the price | Publish ;; WAIT 6 ;; PLAN +Open the dashboard | +Find Monetization | +Check the store page | +Add a pass | +Set the price | +Publish ;; SAY Monetization is set up."
        )
        let expected = ["0 of 5", "1 of 5", "2 of 6", "4 of 6"]
        for (n, words) in expected.enumerated() {
            let bar = a.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", words))
                .firstMatch
            let seen = firstSeen(bar, within: 30)
            XCTAssertNotNil(seen, "the chat says \(words)")
            let writes = planWrites().dropFirst(before)
            XCTAssertGreaterThan(writes.count, n, "Hermes made write \(n + 1)")
            if let seen, writes.count > n {
                let lag = seen.timeIntervalSince(writes[writes.startIndex + n])
                print("PLAN \(words): \(String(format: "%.2f", lag)) s")
                XCTAssertLessThan(lag, 1.0, "\(words) on screen \(String(format: "%.2f", lag)) s after Hermes wrote it")
            }
            shot("plan-\(n + 1)-\(words.replacingOccurrences(of: " ", with: "-"))")
            if n == 2 {
                // The step added halfway sits in the plan, and the two done before it are still checked.
                XCTAssertTrue(a.staticTexts["Check the store page"].exists, "the added step")
                XCTAssertTrue(
                    a.descendants(matching: .any).matching(
                        NSPredicate(format: "label CONTAINS 'Open the dashboard' AND value == 'Done'")
                    ).firstMatch.exists,
                    "checked before the plan changed, still checked")
            }
        }
        let summary = a.descendants(matching: .any)["plan.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 30), "when the turn ends it folds into one line")
        XCTAssertTrue(summary.label.contains("All 6 steps done"), summary.label)
        shot("plan-6-folded")
    }

    // MARK: The browser Hermes is pointed at

    private func shows(_ e: XCUIElement, _ value: String, _ seconds: Double) -> Bool {
        let p = NSPredicate(format: "value == %@", value)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: seconds)
            == .completed
    }

    /// Hermes set to drive a Chrome that was started by itself with a DevTools port, the way the owner's Mac runs
    /// one (browser.cdp_url). Run with LAB_CDP=<that port> as well, and that Chrome running.
    func testTakeControlOfTheChromeHermesIsPointedAt() throws {
        let port = ProcessInfo.processInfo.environment["LAB_CDP"] ?? ""
        try XCTSkipIf(port.isEmpty, "needs LAB_CDP and a Chrome with that DevTools port")
        let a = try launch()
        say(a, "Sign me in on the careers site. DO BROWSE sign-in ;; WAIT 60 ;; SAY Thanks, carrying on.")
        let card = a.buttons["browser.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 60), "the chat shows the browser while Hermes is in it")
        shot("cdp-1-chat-shows-the-browser")
        card.tap()
        let page = a.images["browser.page"]
        XCTAssertTrue(page.waitForExistence(timeout: 15))
        XCTAssertTrue(
            shows(page, "Sign in · Northwind Careers", 15), "the live picture is that Chrome's page")
        shot("cdp-2-watching")
        a.buttons["Take control"].tap()
        XCTAssertTrue(a.buttons["Give back control"].waitForExistence(timeout: 8), "control is the person's")
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        let field = a.textFields["browser.type"]
        XCTAssertTrue(field.waitForExistence(timeout: 8), "a tap on the code field raises the keyboard")
        field.typeText("482913\n")
        XCTAssertTrue(shows(page, "Signed in · Northwind Careers", 15), "the typing reached the page")
        shot("cdp-3-typed-into-that-chrome")
        // That Chrome itself says so, not only the picture of it.
        let titles =
            (try? String(contentsOf: URL(string: "http://127.0.0.1:\(port)/json/list")!, encoding: .utf8)) ?? ""
        XCTAssertTrue(titles.contains("Signed in · Northwind Careers"), "Chrome's own tab title changed")
        a.buttons["Give back control"].firstMatch.tap()
        let back = a.buttons["browser.handback"]
        if back.waitForExistence(timeout: 5) { back.tap() }
        XCTAssertTrue(a.buttons["Take control"].waitForExistence(timeout: 10), "handed back to Hermes")
        shot("cdp-4-handed-back")
    }

    // MARK: From the Lock Screen

    override func tearDown() async throws {
        // Leave the device unlocked for the next test.
        XCUIDevice.shared.press(.home)
        springboard.swipeUp()
    }

    /// The app is put away and the device locked; the approval waits on the Lock Screen.
    private func lockedWithApproval(folderName: String, reply: String) throws -> XCUIElement {
        let a = try launch()
        say(
            a,
            "Clean up the \(folderName) folder in Downloads. DO RUN mkdir -p ~/Downloads/\(folderName) ;; WAIT 4 ;; RUN rm -rf ~/Downloads/\(folderName) ;; SAY \(reply)"
        )
        XCTAssertTrue(waitFor(self.exists(folderName)))
        XCUIDevice.shared.press(.home)
        let words = "Delete the \(folderName) folder in Downloads"
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 40), "the approval arrives as an alert, in plain words")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.press(.home)  // wakes the Lock Screen without unlocking it
        let onLock = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words))
            .firstMatch
        XCTAssertTrue(onLock.waitForExistence(timeout: 15), "it is on the Lock Screen")
        // iOS asks once whether the app may show Live Activities.
        let allowCards = springboard.buttons["Allow"]
        if allowCards.exists { allowCards.tap() }
        shot("lock-\(folderName)-1-lock-screen")
        return onLock
    }

    // MARK: With the app not running

    /// What Hermes logged about one request: the choice it was answered with, if it was.
    private func hermesLogged(_ folder: String) -> String? {
        let log = (try? String(contentsOfFile: home + "/.hermes/logs/agent.log", encoding: .utf8)) ?? ""
        return log.split(separator: "\n").last { $0.contains("Approval wait ended") }.flatMap { line in
            line.range(of: "choice=[a-z]+", options: .regularExpression).map { String(line[$0].dropFirst(7)) }
        }
    }

    /// The owner's case: the app isn't running at all when the approval comes, the alert reaches the phone the way
    /// the relay sends it (LAB_SIM set for the lab, see live.to_simulator), and Allow is tapped on the Lock Screen.
    /// `mode` is how the alert arrives: "unlocked", "unreadable" (the alert extension can't read it), or "old" (as the
    /// relay sent it before the buttons and ids went in clear).
    private func allowWithTheAppKilled(_ folder: String, mode: String) throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LAB_SIM"] == nil, "needs LAB_SIM: the lab pushes to it")
        try mode.write(toFile: home + "/push-mode", atomically: true, encoding: .utf8)
        let a = try launch()
        say(
            a,
            "Clean up the \(folder) folder in Downloads. DO RUN mkdir -p ~/Downloads/\(folder) ;; WAIT 8 ;; RUN rm -rf ~/Downloads/\(folder) ;; SAY Allowed. The \(folder) folder was deleted."
        )
        XCTAssertTrue(waitFor(self.exists(folder)))
        a.terminate()  // not in the background: gone, as iOS leaves an app it has put away for long
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.press(.home)  // wakes the Lock Screen without unlocking it
        let alert = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'Approval needed' OR label CONTAINS 'Open Hermsight to see'")
        ).firstMatch
        XCTAssertTrue(
            alert.waitForExistence(timeout: 40), "the approval reaches the Lock Screen with the app not running")
        // iOS asks once whether the app may show Live Activities.
        let allowCards = springboard.buttons["Allow"]
        if allowCards.waitForExistence(timeout: 3) { allowCards.tap() }
        shot("killed-\(mode)-1-lock-screen")
        alert.press(forDuration: 1.5)
        let approve = springboard.buttons["Approve once"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10), "touch and hold shows Approve once")
        shot("killed-\(mode)-2-buttons")
        approve.tap()
        Thread.sleep(forTimeInterval: 1)
        springboard.swipeUp()  // iOS asks to unlock before it acts on an approval
        XCTAssertTrue(waitFor(!self.exists(folder), 40), "Hermes ran the command it was allowed to")
        XCTAssertEqual(hermesLogged(folder), "once", "Hermes logged the answer as once")
        XCTAssertFalse(a.state == .runningForeground, "answered without the app coming forward")
        let again = try reopened(folder)
        recorded(again, "You allowed this once", "Delete the \(folder) folder in Downloads")
        shot("killed-\(mode)-3-in-the-chat")
    }

    func testAllowFromTheLockScreenWithTheAppKilled() throws {
        try allowWithTheAppKilled("lab-killed-allow", mode: "unlocked")
    }

    func testAllowFromTheLockScreenWithTheAppKilledAndTheAlertUnreadable() throws {
        try allowWithTheAppKilled("lab-killed-unread", mode: "unreadable")
    }

    /// The same, as alerts were sent before 2026-12-21: expected to fail, and kept to show why the change was made.
    func testOldAlertsCouldNotBeAnsweredOnceTheyWereUnreadable() throws {
        XCTExpectFailure("before the buttons and ids went in clear, an alert the phone couldn't read had no Allow")
        try allowWithTheAppKilled("lab-killed-old", mode: "old")
    }

    /// The Lock Screen card's own Allow once button.
    func testApproveFromTheLockScreen() throws {
        _ = try lockedWithApproval(
            folderName: "lab-lock-allow", reply: "Allowed. The lab-lock-allow folder was deleted.")
        let allow = springboard.descendants(matching: .any)["Allow once"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "the Lock Screen card offers Allow once")
        allow.tap()
        // iOS asks to unlock before it acts on an approval: Face ID on a phone, a swipe up here.
        Thread.sleep(forTimeInterval: 1)
        springboard.swipeUp()
        XCTAssertTrue(
            waitFor(!self.exists("lab-lock-allow"), 40), "allowed from the Lock Screen, it ran on the computer")
        shot("lock-lab-lock-allow-2-done")
    }

    /// The alert itself: touch and hold, then Deny.
    func testDenyFromTheLockScreenAlert() throws {
        _ = try lockedWithApproval(folderName: "lab-lock-deny", reply: "Denied. Nothing was changed.")
        let alert = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Approval needed'")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "the alert itself")
        alert.press(forDuration: 1.5)
        let deny = springboard.buttons["Deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 10), "touch and hold shows Deny")
        shot("lock-lab-lock-deny-2-actions")
        deny.firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        springboard.swipeUp()
        Thread.sleep(forTimeInterval: 10)
        XCTAssertTrue(exists("lab-lock-deny"), "denied from the Lock Screen, the folder is still there")
    }

    /// The same alert answered with the phone unlocked: the app is put away and the alert comes down from the top.
    func testApproveFromTheAlertWithThePhoneUnlocked() throws {
        let a = try launch()
        say(
            a,
            "Clean up the lab-banner folder in Downloads. DO RUN mkdir -p ~/Downloads/lab-banner ;; WAIT 4 ;; RUN rm -rf ~/Downloads/lab-banner ;; SAY Allowed. The lab-banner folder was deleted."
        )
        XCTAssertTrue(waitFor(self.exists("lab-banner")))
        XCUIDevice.shared.press(.home)
        let alert = springboard.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Delete the lab-banner folder in Downloads'")
        ).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 40), "the approval arrives as an alert")
        alert.press(forDuration: 1.5)
        let approve = springboard.buttons["Approve once"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10), "touch and hold shows Approve once")
        shot("banner-1-actions")
        approve.tap()
        XCTAssertTrue(waitFor(!self.exists("lab-banner"), 40), "approved from the alert, it ran on the computer")
    }

    /// Hermes ends with a question, and the person answers with the alert's Reply, without opening the app.
    func testAnswerFromTheAlert() throws {
        let a = try launch()
        say(a, "Book the dentist for next week. DO WAIT 4 ;; SAY Which time works for the dentist?")
        XCUIDevice.shared.press(.home)
        let alert = springboard.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Which time works for the dentist'")
        )
        .firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 40), "the question arrives as an alert")
        alert.press(forDuration: 1.5)
        // With Reply its only action, touch and hold opens the reply box at once.
        let box = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "placeholderValue == 'Message Hermes' OR label == 'Message Hermes'")
        ).firstMatch
        if !box.waitForExistence(timeout: 5) {
            let reply = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Reply'"))
                .firstMatch
            XCTAssertTrue(reply.waitForExistence(timeout: 5), "touch and hold offers a reply")
            reply.tap()
        }
        springboard.typeText("Tuesday at 10")
        shot("reply-1-typed")
        springboard.buttons["Send"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 15)
        a.activate()
        let answer = a.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Tuesday at 10'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "the reply reached the chat")
        shot("reply-2-in-the-chat")
    }
}
