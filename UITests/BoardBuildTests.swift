import XCTest

/// A board that Hermes is building. On 2026-12-19 a finished board went on being drawn as "building" until the
/// app was closed and opened again: the tile for the build and the tile for the board shared an id, and the grid
/// kept the old one. The sample data acts out a build here, so the screen itself is what is checked.
@MainActor final class BoardBuildTests: XCTestCase {
    private func launch() -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-installed", "YES", "-demo", "YES"]
        a.launchEnvironment = ["HERMSIGHT_CLEAN": "1", "HERMSIGHT_DEMO_BUILDS": "1"]
        a.launch()
        XCTAssertTrue(a.tabBars.buttons["Boards"].waitForExistence(timeout: 20))
        a.tabBars.buttons["Boards"].tap()
        return a
    }

    private func tile(_ a: XCUIApplication, _ words: String) -> XCUIElement {
        a.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// Asks for a board from the "Something else" form, where the name is free.
    private func ask(_ a: XCUIApplication, named name: String) {
        a.buttons["New board"].firstMatch.tap()
        XCTAssertTrue(a.buttons["Something else"].waitForExistence(timeout: 5))
        a.buttons["Something else"].tap()
        let fields = a.textFields
        XCTAssertTrue(fields["Name"].waitForExistence(timeout: 5))
        fields["Name"].tap()
        fields["Name"].typeText(name)
        let about = fields.element(boundBy: 1)
        about.tap()
        about.typeText("Anything at all")
        a.buttons["Create"].tap()
    }

    func testABoardBeingBuiltBecomesTheBoardWithoutClosingTheApp() {
        let a = launch()
        ask(a, named: "Reading list")
        let building = tile(a, "Gathering what it needs")
        XCTAssertTrue(building.waitForExistence(timeout: 5), "while it is built, the tile says what Hermes is doing")
        XCTAssertTrue(building.label.contains("Reading list"))
        XCTAssertTrue(building.label.contains("Started"), "and how long it has been at it")
        // Three seconds later the board is saved. The tile for it must take the place of the one for the build.
        let board = tile(a, "Built just now.")
        XCTAssertTrue(board.waitForExistence(timeout: 15), "the finished board is on the screen")
        XCTAssertTrue(board.label.contains("Reading list"))
        XCTAssertFalse(tile(a, "Gathering what it needs").exists, "and nothing still says it is being built")
        XCTAssertEqual(
            a.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reading list")).count, 1,
            "one tile for one board")
    }

    func testABuildThatSavedNothingSaysSoAndCanBeTriedAgain() {
        let a = launch()
        ask(a, named: "Fail once")
        let failed = tile(a, "Finished without saving a board")
        XCTAssertTrue(failed.waitForExistence(timeout: 15), "an honest ending, not a spinner")
        failed.tap()
        XCTAssertTrue(
            a.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "I could not reach the site")).firstMatch
                .waitForExistence(timeout: 5), "with what Hermes said about it")
        for name in ["Try again", "Ask Hermes what went wrong", "See what Hermes said", "Remove"] {
            XCTAssertTrue(a.buttons[name].exists, "\(name) is offered")
        }
        a.buttons["Try again"].tap()
        XCTAssertTrue(tile(a, "Built just now.").waitForExistence(timeout: 15), "the second try is seen through")
        XCTAssertFalse(tile(a, "Finished without saving a board").exists)
    }

    func testABuildThatDragsOnOrNeverStartedOffersAWayOut() {
        let a = launch()
        ask(a, named: "Slow one")
        let slow = tile(a, "Still working after 15 min")
        XCTAssertTrue(slow.waitForExistence(timeout: 15))
        slow.tap()
        for name in ["Watch it work", "Try again", "Stop and remove"] {
            XCTAssertTrue(a.buttons[name].waitForExistence(timeout: 5), "\(name) is offered")
        }
        a.buttons["Stop and remove"].tap()
        // The question names the board and says what goes with it. Its button has the same words.
        XCTAssertTrue(a.staticTexts["Stop building “Slow one”?"].waitForExistence(timeout: 5))
        a.buttons.matching(identifier: "Stop and remove").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(slow.waitForNonExistence(timeout: 5), "removed, it is gone")

        ask(a, named: "Lost one")
        let lost = tile(a, "Nothing has happened for 15 min")
        XCTAssertTrue(lost.waitForExistence(timeout: 15))
        XCTAssertTrue(lost.label.contains("Tap for what you can do"))

        ask(a, named: "Question one")
        XCTAssertTrue(tile(a, "Waiting for your answer").waitForExistence(timeout: 15))
    }
}
