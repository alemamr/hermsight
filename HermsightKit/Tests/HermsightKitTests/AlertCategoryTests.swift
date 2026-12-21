import Testing
import UserNotifications

@testable import HermsightKit

struct AlertCategoryTests {
    /// One definition for the app and its alert extension: the approval alert's own buttons, and every kind the
    /// relay and the extension can set.
    @Test func theApprovalButtonsAreDefinedOnceForBoth() {
        let all = AlertCategories.all
        #expect(Set(all.map(\.identifier)) == AlertCategories.names)
        let approval = all.first { $0.identifier == "approval" }
        #expect(approval?.actions.map(\.identifier) == ["approve", "deny"])
        #expect(approval?.actions.allSatisfy { $0.options.contains(.authenticationRequired) } == true)
    }
}
