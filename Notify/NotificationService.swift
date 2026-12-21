import HermsightKit
import UserNotifications

/// Unlocks an alert on the phone, before it's shown. If it can't, the plain "Open Hermsight" stays.
final class NotificationService: UNNotificationServiceExtension {
    private var handler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?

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
        // Only alerts that ask for an answer are noted, with ids, never their words.
        if ["approval", "expired"].contains(c.categoryIdentifier) || !opened {
            ActionNotes.note([
                "from": "alert", "step": opened ? "arrived and unlocked" : "arrived but couldn’t be unlocked",
                "category": c.categoryIdentifier.isEmpty ? "none, so no buttons" : c.categoryIdentifier,
                "key": key == nil ? "missing" : "present", "prompt": c.userInfo["prompt"] as? String ?? "",
                "event": c.userInfo["event"] as? String ?? "",
            ])
        }
        h(c)
    }

    override func serviceExtensionTimeWillExpire() { if let handler, let content { handler(content) } }
}
