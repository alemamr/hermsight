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
        let on = a.buttons["Turn on alerts"]
        if on.waitForExistence(timeout: 8) {
            on.tap()
            let allow = springboard.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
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

    private func say(_ a: XCUIApplication, _ text: String) {
        a.tabBars.buttons["Chats"].tap()
        a.buttons["New chat"].firstMatch.tap()
        let box = a.textViews["Message Hermes"].exists ? a.textViews["Message Hermes"] : a.textFields["Message Hermes"]
        XCTAssertTrue(box.waitForExistence(timeout: 10))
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

    // MARK: In the app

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
        XCTAssertTrue(a.staticTexts["Cleared the folder."].waitForExistence(timeout: 30))
        shot("approval-2-allowed")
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

    /// The Lock Screen card's own Allow once button.
    func testApproveFromTheLockScreen() throws {
        _ = try lockedWithApproval(
            folderName: "lab-lock-allow", reply: "Allowed. The lab-lock-allow folder was deleted.")
        let allow = springboard.buttons["Allow once"]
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
