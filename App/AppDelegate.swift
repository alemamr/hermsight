import HermsightKit
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Notifications.configure()
        ApprovalHook.answer = { session, prompt, generation, allow in
            ActionLog.note(["from": "lock screen card", "step": "button reached the app", "prompt": prompt])
            return await QuickAction.respond(
                session: session, prompt: prompt, generation: generation, choice: allow ? "once" : "deny",
                from: "lock screen card")
        }
        BackgroundRefresh.register()
        addShortcuts(application)
        // iOS starts the app in the background, with no screen, to hand over the address of a card the computer
        // started. Listening has to begin here, or the computer could never change or end that card.
        RunActivity.shared.watchStarted()
        #if DEBUG
            if let words = ProcessInfo.processInfo.environment["HERMSIGHT_CARD"] { RunActivity.lockedCard(words) }
        #endif
        return true
    }

    private func addShortcuts(_ application: UIApplication) {
        application.shortcutItems = [
            UIApplicationShortcutItem(
                type: "new", localizedTitle: "New chat", localizedSubtitle: nil,
                icon: .init(systemImageName: "square.and.pencil")),
            UIApplicationShortcutItem(
                type: "playbooks", localizedTitle: "Playbooks", localizedSubtitle: nil,
                icon: .init(systemImageName: "bolt")),
            UIApplicationShortcutItem(
                type: "brief", localizedTitle: "Your brief", localizedSubtitle: nil,
                icon: .init(systemImageName: "sun.horizon")),
        ]
    }

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let s = options.shortcutItem { PendingAction.set(s.type) }
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }

    func application(_ a: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken t: Data) {
        AppModel.shared.push.deviceToken = t.map { String(format: "%02x", $0) }.joined()
    }

    func application(_ a: UIApplication, didFailToRegisterForRemoteNotificationsWithError e: Error) {
        AppModel.shared.push.apnsError = e.localizedDescription
    }

    func userNotificationCenter(
        _ c: UNUserNotificationCenter, willPresent n: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let info = n.request.content.userInfo
        if let id = info["event"] as? String { AlertReceipts.add(id) }
        // Shown even over the chat it is about: a banner is how the person knows Hermes is done without watching.
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let category = r.notification.request.content.categoryIdentifier
        // Noted before anything else, so a tap that goes no further still leaves a trace.
        if ["approve", "deny", "again"].contains(r.actionIdentifier) || category == "approval" {
            ActionLog.note([
                "from": "alert", "step": "button reached the app", "action": r.actionIdentifier,
                "category": category, "app": UIApplication.shared.applicationState == .active ? "open" : "background",
                "unlocked": UIApplication.shared.isProtectedDataAvailable ? "yes" : "no",
                "prompt": r.notification.request.content.userInfo["prompt"] as? String ?? "",
            ])
        }
        var info = r.notification.request.content.userInfo
        // Still locked, for example because iOS was too busy to unlock it: open it now, so the tap leads to the right place.
        if let e = info["e"] as? String, let k = Secrets.load(.alertKey), let a = SealedAlert.open(e, key: k) {
            info = a.info
        }
        // An id becomes part of an address on the server, so anything odd is ignored.
        func id(_ keys: String...) -> String? {
            keys.lazy.compactMap { info[$0] as? String }.first.flatMap { PairLink.plainID($0) ? $0 : nil }
        }
        let session = id("session", "session_id")
        // Allow and Deny answer in one plain request, before and without starting the app: on a phone that woke
        // the app for this, that is what fits in the seconds iOS gives. The ids come in clear with the alert, so
        // this works even when the alert couldn't be unlocked.
        if ["approve", "deny"].contains(r.actionIdentifier) {
            guard let session, let prompt = id("prompt", "prompt_id") else {
                ActionLog.note([
                    "from": "alert", "step": "unreadable: the alert had no chat or request id",
                    "keys": info.keys.map { "\($0)" }.sorted().joined(separator: ","),
                ])
                return
            }
            let generation =
                info["generation"] as? Int ?? (info["generation"] as? NSNumber)?.intValue
                ?? info["execution_generation"] as? Int ?? 0
            let allow = r.actionIdentifier == "approve"
            guard await CardAnswer.begin(prompt, allow: allow) else { return }
            let sent = await QuickAction.respond(
                session: session, prompt: prompt, generation: generation, choice: allow ? "once" : "deny",
                from: "alert")
            await CardAnswer.end(prompt, allow: allow, sent: sent)
            return
        }
        let app = AppModel.shared
        await app.launch()
        switch r.actionIdentifier {
        case "reply":
            guard let session, let text = (r as? UNTextInputNotificationResponse)?.userText else { return }
            // Woken for this, the connection it had may lead nowhere. See AlertAnswer.
            if UIApplication.shared.applicationState != .active { await app.socket?.restart() }
            // A helper's note carries the helper's own chat, which ends with it. The answer goes to the chat that
            // started the helper, with what it answers, since that chat never saw the question.
            if info["kind"] as? String == "note" {
                let asked = r.notification.request.content.title
                app.chat(await app.rootSession(of: session)).send(text: "You asked: “\(asked)”. My answer: \(text)")
            } else {
                app.chat(session).send(text: text)
            }
            await QuickAction.waitForOutbox()
        case "again":
            guard let session else { return }
            app.chat(session).send(text: "I missed your request for approval. Please ask me again.")
            app.openChat(session)
        case "fewer":
            guard let job = id("job", "job_id") else { return }
            await app.push.fewer(job: job)
        default:
            if let session {
                app.openChat(info["kind"] as? String == "note" ? await app.rootSession(of: session) : session)
            } else if info["open"] as? String == "brief" {
                app.openToday("brief")
            } else if let b = id("board", "board_id") {
                app.openBoard(b)
            } else if let e = id("event"), ["cron", "failed"].contains(info["kind"] as? String) {
                // A scheduled job has no chat to open. Its alert opens what it said, in full.
                app.openResult(e)
            } else {
                app.router.tab = .today
            }
        }
    }
}

/// Receives a long-press choice on the app icon while the app is already running.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ s: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        AppModel.shared.perform(item.type)
        return true
    }
}
