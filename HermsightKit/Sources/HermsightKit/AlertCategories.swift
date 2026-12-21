import Foundation
import UserNotifications

/// The buttons each kind of alert has, defined once for the app and its alert extension. Both register them, the
/// extension again whenever it finds them missing: on a real iPhone an alert's buttons can be left off when its
/// category isn't known at the moment the alert arrives, which the simulator doesn't show.
public enum AlertCategories {
    public static let names: Set<String> = ["approval", "chat", "result", "expired"]

    public static var all: Set<UNNotificationCategory> {
        let once = UNNotificationAction(
            identifier: "approve", title: "Approve once", options: [.authenticationRequired])
        let deny = UNNotificationAction(
            identifier: "deny", title: "Deny", options: [.destructive, .authenticationRequired])
        let reply = UNTextInputNotificationAction(
            identifier: "reply", title: "Reply", options: [.authenticationRequired], textInputButtonTitle: "Send",
            textInputPlaceholder: "Message Hermes")
        // Changes a setting and nothing else, so it needs neither the app on screen nor Face ID.
        let fewer = UNNotificationAction(identifier: "fewer", title: "Fewer alerts like this", options: [])
        // Hermes asks again in the same chat. Opens the app, where the new request can be answered.
        let again = UNNotificationAction(identifier: "again", title: "Ask again", options: [.foreground])
        return [
            UNNotificationCategory(identifier: "approval", actions: [once, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: "chat", actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: "result", actions: [fewer], intentIdentifiers: []),
            UNNotificationCategory(identifier: "expired", actions: [again], intentIdentifiers: []),
        ]
    }

    /// Registers the set. Every call registers the whole set: iOS keeps only the last one given.
    public static func register() { UNUserNotificationCenter.current().setNotificationCategories(all) }

    /// The names iOS knows right now, registering the set again if any are missing, and whether it had to. For the
    /// alert extension, which runs off the main thread and must answer before it hands an alert over: it waits
    /// two seconds at most.
    public static func ensure() -> (found: [String], registered: Bool) {
        final class Box: @unchecked Sendable { var found: [String] = [] }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        UNUserNotificationCenter.current().getNotificationCategories { have in
            box.found = have.map(\.identifier).sorted()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
        if names.isSubset(of: Set(box.found)) { return (box.found, false) }
        register()
        return (box.found, true)
    }
}
