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
        SealedAlert.unlock(c, key: Secrets.load(.alertKey))
        h(c)
    }

    override func serviceExtensionTimeWillExpire() { if let handler, let content { handler(content) } }
}
