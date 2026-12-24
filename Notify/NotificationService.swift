import HermsightKit
import UserNotifications

/// Unlocks an alert on the phone, before it's shown. If it can't, the plain "Open Hermsight" stays.
final class NotificationService: UNNotificationServiceExtension {
    private var handler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private let once = Once()

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler h: @escaping (UNNotificationContent) -> Void
    ) {
        guard let c = request.content.mutableCopy() as? UNMutableNotificationContent else { return h(request.content) }
        handler = h
        content = c
        if let id = c.userInfo["event"] as? String { AlertReceipts.add(id) }
        PlainName.setChosen(JobNamesStore.load())
        let key = Secrets.load(.alertKey)
        let opened = SealedAlert.unlock(c, key: key)
        if opened, c.categoryIdentifier == "approval", let prompt = c.userInfo["prompt"] as? String {
            CardAsks(UserDefaults(suiteName: WidgetSnapshot.group)).keep(prompt, c.body)
        }
        // Only alerts that ask for an answer are noted, with ids, never their words.
        let asks = ["approval", "expired"].contains(c.categoryIdentifier)
        // The buttons must be known to iOS when the alert is handed over, or a real iPhone shows it without them.
        let (found, registered) = AlertCategories.ensure()
        if asks || !opened {
            ActionNotes.note([
                "from": "alert", "step": opened ? "arrived and unlocked" : "arrived but couldn’t be unlocked",
                "category": c.categoryIdentifier.isEmpty ? "none, so no buttons" : c.categoryIdentifier,
                "categories at delivery": found.isEmpty ? "none" : found.joined(separator: ", "),
                "registered again": registered ? "yes" : "no",
                "key": key == nil ? "missing" : "present", "prompt": c.userInfo["prompt"] as? String ?? "",
                "event": c.userInfo["event"] as? String ?? "",
            ])
        }
        once.run { h(c) }
    }

    override func serviceExtensionTimeWillExpire() {
        if let handler, let content { once.run { handler(content) } }
    }
}

/// The alert is handed over once, whichever comes first: the extension finishing or its time running out.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ work: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { work() }
    }
}
