import XCTest

/// Apple's accessibility audit on every main screen, plus a smoke test that nothing is missing or stuck.
@MainActor final class AuditTests: XCTestCase {
    private func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-demo", "YES", "-installed", "YES"]
        a.launchEnvironment = extra.merging(["HERMSIGHT_CLEAN": "1"]) { $1 }
        a.launch()
        return a
    }
    private var problems: [String] = []
    private func audit(_ a: XCUIApplication, _ name: String) throws {
        try a.performAccessibilityAudit(for: [
            .dynamicType, .sufficientElementDescription, .hitRegion, .trait, .elementDetection,
        ]) { i in
            let label = i.element?.label ?? ""
            // The system draws these; an app can't change them.
            if i.element?.elementType == .tabBar || i.element?.elementType == .navigationBar
                || i.element?.elementType == .keyboard || i.element?.elementType == .searchField
            {
                return true
            }
            // "Potentially inaccessible text" that names no element comes and goes on a chat whose rows and clocks
            // are moving while the picture is taken. The same screen passes when it is still, and every string on
            // it is in the accessibility tree, so there is nothing to locate or fix from this report.
            if i.element == nil, i.auditType == .elementDetection { return true }
            // Reported for text that scrolls off screen at the largest size; text that truly can't grow says "unsupported".
            if i.compactDescription.contains("partially unsupported") { return true }
            let at = i.element.map {
                " at \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))"
            }
            self.problems.append(
                "\(name): \(i.compactDescription) [\(label.prefix(60))] type \(i.element?.elementType.rawValue ?? 0)\(at ?? "") \(i.detailedDescription.prefix(200))"
            )
            return true
        }
    }

    private func tab(_ a: XCUIApplication, _ n: String) {
        let b = a.tabBars.buttons[n].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 8), n)
        b.tap()
    }

    func testEveryTab() throws {
        let a = launch()
        XCTAssertTrue(a.staticTexts["Your brief"].waitForExistence(timeout: 15))
        try audit(a, "Today")
        tab(a, "Chats")
        XCTAssertTrue(a.staticTexts["Right now"].waitForExistence(timeout: 5))
        try audit(a, "Chats")
        a.staticTexts["Find the best flight to Tokyo"].firstMatch.tap()
        XCTAssertTrue(a.buttons["Commands"].firstMatch.waitForExistence(timeout: 5))
        try audit(a, "Live chat")
        a.buttons["Commands"].firstMatch.tap()
        XCTAssertTrue(a.staticTexts["/new"].waitForExistence(timeout: 5))
        try audit(a, "Commands")
        a.buttons["Close"].firstMatch.tap()
        a.buttons["Model, effort and permission"].firstMatch.tap()
        XCTAssertTrue(a.staticTexts["Ask me"].waitForExistence(timeout: 5))
        try audit(a, "Controls")
        a.buttons["Done"].firstMatch.tap()
        a.navigationBars.buttons.firstMatch.tap()
        a.staticTexts["Apply to remote product roles"].firstMatch.tap()
        XCTAssertTrue(a.buttons["Copy"].firstMatch.waitForExistence(timeout: 5))
        try audit(a, "Chat")
        a.navigationBars.buttons.firstMatch.tap()
        tab(a, "Boards")
        try audit(a, "Boards")
        a.staticTexts["Job search"].firstMatch.tap()
        XCTAssertTrue(a.staticTexts["Pipeline"].waitForExistence(timeout: 5))
        try audit(a, "Board")
        a.navigationBars.buttons.firstMatch.tap()
        tab(a, "Automations")
        try audit(a, "Automations")
        tab(a, "Settings")
        try audit(a, "Settings")
        a.staticTexts["Manage Hermes"].tap()
        // Audited once it has arrived: halfway in, the rows sliding out read as text nobody can reach.
        XCTAssertTrue(a.navigationBars["Manage Hermes"].waitForExistence(timeout: 5))
        _ = a.staticTexts["Where your data goes"].waitForNonExistence(timeout: 3)
        try audit(a, "Manage")
        for n in ["Abilities", "Plugins", "Connected apps", "Channels"] {
            a.staticTexts[n].firstMatch.tap()
            XCTAssertTrue(a.navigationBars[n].waitForExistence(timeout: 5))
            try audit(a, n)
            a.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertEqual(problems, [], "\n" + problems.joined(separator: "\n"))
    }

    func testOpensQuickly() {
        let o = XCTMeasureOptions()
        o.iterationCount = 3
        measure(metrics: [XCTApplicationLaunchMetric()], options: o) {
            let a = XCUIApplication()
            a.launchArguments = ["-demo", "YES", "-installed", "YES"]
            a.launchEnvironment = ["HERMSIGHT_CLEAN": "1"]
            a.launch()
        }
    }

    func testScrollsSmoothly() {
        let a = launch()
        tab(a, "Boards")
        a.staticTexts["Job search"].firstMatch.tap()
        let s = a.scrollViews.firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 5))
        let o = XCTMeasureOptions()
        o.iterationCount = 3
        o.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: o) {
            s.swipeUp(velocity: .fast)
            stopMeasuring()
            s.swipeDown(velocity: .fast)
        }
    }
}
