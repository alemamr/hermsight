import XCTest

/// Hermes's browser, watched and taken over from the phone. The sample data comes with a browser that answers
/// the same calls the plugin does, and can be asked to act out each kind of trouble, so what is checked here is
/// the screen itself: what it says, what it offers, and that a touch reaches the page.
@MainActor final class BrowserViewTests: XCTestCase {
    private func launch(_ stage: String = "") -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-installed", "YES", "-demo", "YES"]
        a.launchEnvironment = ["HERMSIGHT_CLEAN": "1", "HERMSIGHT_DEMO_BROWSER": stage]
        a.launch()
        XCTAssertTrue(a.tabBars.buttons["Today"].waitForExistence(timeout: 20))
        return a
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private func says(_ a: XCUIApplication, _ words: String, _ seconds: TimeInterval = 8) -> Bool {
        a.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.waitForExistence(
            timeout: seconds)
    }

    /// Opens the live view from the place that is always there, whatever the browser is doing.
    private func openFromSettings(_ a: XCUIApplication) {
        a.tabBars.buttons["Settings"].tap()
        let manage = a.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Manage Hermes")).firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 8))
        manage.tap()
        let row = a.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Watch Hermes’s browser live")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
    }

    private func place(_ page: XCUIElement, _ x: Double, _ y: Double) -> XCUICoordinate {
        page.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func testWatchingTakingControlTypingAndHandingBack() {
        let a = launch()
        // Today shows the browser while Hermes is in it, with where it is.
        let card = a.buttons["browser.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the browser is on Today while Hermes is using it")
        XCTAssertTrue(
            card.label.contains("Hermes is using its browser") && card.label.contains("air.example.com"), card.label)
        shot("browser-1-today-card")
        card.tap()

        // Looking comes first. Nothing can be touched yet, and the screen says who has it.
        let page = a.images["browser.page"]
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        XCTAssertTrue(says(a, "Hermes has control"))
        XCTAssertEqual(page.value as? String, "Confirm it’s you")
        place(page, 0.5, 0.45).tap()
        XCTAssertTrue(says(a, "Tap Take control to use the page yourself"), "a tap while watching explains itself")
        XCTAssertEqual(page.value as? String, "Confirm it’s you", "and does nothing to the page")
        shot("browser-2-hermes-has-control")

        a.buttons["Take control"].tap()
        XCTAssertTrue(says(a, "You have control"))
        XCTAssertTrue(a.buttons["Give back control"].waitForExistence(timeout: 5))
        shot("browser-3-you-have-control")

        // A tap lands on the field under the finger and raises the keyboard. The field wants a code, so it is the
        // number pad, with a way to paste the code.
        place(page, 0.5, 0.45).tap()
        let field = a.textFields["browser.type"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "a tap on a field raises the keyboard")
        XCTAssertTrue(a.buttons["Press Enter"].exists, "a code field gets the number pad, which has no Enter key")
        field.typeText("482913")
        shot("browser-4-typing-into-the-page")
        a.buttons["Press Enter"].tap()
        let signedIn = NSPredicate(format: "value == %@", "You’re signed in")
        wait(for: [expectation(for: signedIn, evaluatedWith: page)], timeout: 10)

        // Handing back offers to tell the chat, and says which chat.
        a.buttons["Give back control"].firstMatch.tap()
        XCTAssertTrue(a.switches["Tell Hermes to carry on"].waitForExistence(timeout: 5))
        XCTAssertTrue(says(a, "Find the best flight to Tokyo"), "it names the chat that will be told")
        shot("browser-5-handing-back")
        a.buttons["browser.handback"].tap()
        XCTAssertTrue(says(a, "Hermes has the browser again"))
        XCTAssertTrue(a.buttons["Take control"].waitForExistence(timeout: 5))
        shot("browser-6-hermes-resumed")

        // The chat was told, in words Hermes can act on.
        a.buttons["Close"].tap()
        a.tabBars.buttons["Chats"].tap()
        let row = a.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Find the best flight to Tokyo"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(says(a, "I used the browser myself and have handed it back"))
    }

    func testTabsAreListedByTitleAndSiteAndCanBeLookedAt() {
        let a = launch()
        let card = a.buttons["browser.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let page = a.images["browser.page"]
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        a.buttons["Tabs, 2 open"].tap()
        XCTAssertTrue(says(a, "Take control to close tabs"), "closing a tab is a touch, so it needs control")
        shot("browser-7-tabs")
        a.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fares from Cleveland")).firstMatch.tap()
        let fares = NSPredicate(format: "value == %@", "Fares from Cleveland")
        wait(for: [expectation(for: fares, evaluatedWith: page)], timeout: 10)
    }

    func testAClosedBrowserSaysSoAndOffersNothingToTake() {
        let a = launch("closed")
        XCTAssertFalse(a.buttons["browser.card"].waitForExistence(timeout: 4), "no card for a browser that isn't open")
        openFromSettings(a)
        XCTAssertTrue(says(a, "Hermes’s browser isn’t open"))
        XCTAssertTrue(says(a, "opens when Hermes next uses the browser"))
        XCTAssertFalse(a.buttons["Take control"].isEnabled)
        shot("browser-8-closed")
        a.buttons["Close"].tap()
        XCTAssertTrue(a.tabBars.buttons["Today"].waitForExistence(timeout: 5), "and the way out works")
    }

    func testAPictureThatStopsComingSaysHowOldItIs() {
        let a = launch("frozen")
        openFromSettings(a)
        XCTAssertTrue(says(a, "Picture from", 20), "an old picture is never passed off as now")
        XCTAssertTrue(says(a, "The browser didn’t answer"))
        XCTAssertFalse(
            a.buttons["Take control"].isEnabled, "a tap on an old picture could land on something that has moved")
        XCTAssertTrue(a.buttons["Try again"].exists)
        shot("browser-9-stale")
    }

    func testAnOlderPluginIsNamedWithTheCommandThatFixesIt() {
        let a = launch("old")
        openFromSettings(a)
        XCTAssertTrue(says(a, "Your computer needs the newer plugin"))
        XCTAssertTrue(a.buttons["Copy the command"].exists)
        XCTAssertFalse(a.buttons["Take control"].isEnabled)
        shot("browser-10-older-plugin")
    }

    func testThePersonsOwnChromeIsNeverShown() {
        let a = launch("real")
        openFromSettings(a)
        XCTAssertTrue(says(a, "No view of this browser"))
        XCTAssertTrue(says(a, "only ever shows the browser Hermes keeps for itself"))
        XCTAssertFalse(a.buttons["Take control"].isEnabled)
        shot("browser-11-own-chrome-not-shown")
    }

    func testControlGoesBackByItselfWhenThePageIsNotTouched() {
        let a = launch("idle")  // the sample hands it back after seconds, not minutes
        let card = a.buttons["browser.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(a.buttons["Take control"].waitForExistence(timeout: 10))
        a.buttons["Take control"].tap()
        XCTAssertTrue(says(a, "You have control"))
        XCTAssertTrue(says(a, "Hermes has control", 20), "nobody touched the page, so Hermes has it again")
        XCTAssertTrue(a.buttons["Take control"].waitForExistence(timeout: 5))
        shot("browser-12-went-back-by-itself")
    }

    func testItSaysWhenHermesWasTurnedAwayAndCanTellItToCarryOn() {
        let a = launch("away")  // the sample has Hermes try its browser while the person holds it
        let card = a.buttons["browser.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(a.buttons["Take control"].waitForExistence(timeout: 10))
        a.buttons["Take control"].tap()
        XCTAssertTrue(a.buttons["Give back control"].waitForExistence(timeout: 5))
        sleep(3)
        a.buttons["Give back control"].firstMatch.tap()
        XCTAssertTrue(says(a, "Hermes tried to use the browser while you had it"))
        XCTAssertEqual(
            a.switches["Tell Hermes to carry on"].value as? String, "1", "telling it is the default when it is waiting")
        shot("browser-13-hermes-is-waiting")
        a.buttons["Keep control"].tap()
        XCTAssertTrue(a.buttons["Give back control"].waitForExistence(timeout: 5), "keeping control keeps it")
        // Told once is told: the offer to tell it does not come back for the same wait.
        a.buttons["Give back control"].firstMatch.tap()
        a.buttons["browser.handback"].tap()
        XCTAssertTrue(says(a, "the chat has been told"))
        XCTAssertTrue(a.buttons["Take control"].waitForExistence(timeout: 5))
        XCTAssertFalse(a.buttons["Tell Hermes to carry on"].exists)
    }

    func testACodeRequestOffersToDoItByHand() {
        let a = XCUIApplication()
        a.launchArguments = ["-installed", "YES", "-demo", "YES"]
        a.launchEnvironment = ["HERMSIGHT_CLEAN": "1", "HERMSIGHT_DEMO_ROUGH": "1"]
        a.launch()
        // A helper asks for a code that was texted. Typing it is one way; doing it on the page is the other.
        let ask = a.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Enter the code")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 20))
        ask.tap()
        let myself = a.buttons["Open the browser and do it myself"]
        XCTAssertTrue(myself.waitForExistence(timeout: 8), "offered because Hermes’s browser is open")
        shot("browser-14-code-request-offers-the-browser")
        myself.tap()
        XCTAssertTrue(a.images["browser.page"].waitForExistence(timeout: 10), "and it opens the page, ready to take")
        XCTAssertTrue(a.buttons["Take control"].exists)
    }
}
