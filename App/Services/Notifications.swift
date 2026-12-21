import BackgroundTasks
import Foundation
import HermsightKit
import UIKit
import UserNotifications

enum Notifications {
    static func configure() {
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
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "approval", actions: [once, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: "chat", actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: "result", actions: [fewer], intentIdentifiers: []),
            UNNotificationCategory(identifier: "expired", actions: [again], intentIdentifiers: []),
        ])
    }

    static func post(_ e: InboxEvent, prompt: String? = nil, generation: Int? = nil) {
        let c = UNMutableNotificationContent()
        let preview = UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true
        switch e.kind {
        case .approval: c.title = "Approval needed"
        case .question: c.title = "Hermes has a question"
        case .failed: c.title = "Hermes stopped early"
        default: c.title = preview ? e.displayTitle : "Hermes finished"
        }
        let words = e.alertBody
        c.body = preview ? (words.isEmpty ? "Open to see the result." : words) : "Open to see the details."
        c.sound = .default
        c.interruptionLevel = e.kind == .approval || e.kind == .question ? .timeSensitive : .active
        c.threadIdentifier = e.sessionID ?? e.boardID ?? "hermes"
        c.categoryIdentifier = e.kind == .approval ? "approval" : e.sessionID == nil ? "" : "chat"
        var info: [String: Any] = ["event": e.id]
        if let s = e.sessionID { info["session"] = s }
        if let b = e.boardID { info["board"] = b }
        if let prompt {
            info["prompt"] = prompt
            info["generation"] = generation ?? 0
        }
        c.userInfo = info
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: e.id, content: c, trigger: nil))
    }

    static func clearDelivered() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    /// Approvals and questions for a chat that has none open any more. Their buttons would do nothing now.
    nonisolated static func clearAsks(session: String) {
        UNUserNotificationCenter.current().getDeliveredNotifications { all in
            let done = all.filter {
                let c = $0.request.content
                return ["approval", "expired"].contains(c.categoryIdentifier)
                    && (c.userInfo["session"] as? String == session || c.threadIdentifier == session)
            }
            if !done.isEmpty {
                UNUserNotificationCenter.current()
                    .removeDeliveredNotifications(withIdentifiers: done.map(\.request.identifier))
            }
        }
    }

    /// Only what has been seen goes. Opening the app must not empty Notification Center of everything else.
    nonisolated static func clear(session: String) {
        UNUserNotificationCenter.current().getDeliveredNotifications { all in
            let seen = all.filter {
                let i = $0.request.content.userInfo
                return i["session"] as? String == session || $0.request.content.threadIdentifier == session
            }
            if !seen.isEmpty {
                UNUserNotificationCenter.current()
                    .removeDeliveredNotifications(withIdentifiers: seen.map(\.request.identifier))
            }
        }
    }
    static func clear(events: [String]) {
        if !events.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: events) }
    }
    /// Never awaited: on a device that has not been asked for permission yet, iOS may not answer at all.
    static func setBadge(_ n: Int) { UNUserNotificationCenter.current().setBadgeCount(n, withCompletionHandler: nil) }
    static func clearAll() {
        let c = UNUserNotificationCenter.current()
        c.removeAllDeliveredNotifications()
        c.removeAllPendingNotificationRequests()
        setBadge(0)
    }
}

/// Work started from a notification or Shortcut, without bringing the app forward.
enum QuickAction {
    static func online(_ seconds: Double = 15) async -> Bool {
        let app = AppModel.shared
        let end = Date(timeIntervalSinceNow: seconds)
        while app.connection != .online, Date.now < end { try? await Task.sleep(for: .milliseconds(150)) }
        return app.connection == .online
    }

    /// From an alert's button or the Lock Screen card. `from` says which, for the record of what happened.
    static func respond(session: String, prompt: String, generation: Int, choice: String, from: String) async {
        let app = AppModel.shared
        let id = UUID().uuidString.prefix(8)
        @Sendable func note(_ step: String) async {
            ActionLog.note([
                "try": String(id), "from": from, "choice": choice, "prompt": prompt, "session": session,
                "generation": String(generation), "step": step,
                "app": UIApplication.shared.applicationState == .active ? "open" : "background",
                "unlocked": UIApplication.shared.isProtectedDataAvailable ? "yes" : "no",
            ])
        }
        // iOS lets a woken app finish what it started only if it says so.
        let hold = UIApplication.shared.beginBackgroundTask(withName: "answer")
        defer { if hold != .invalid { UIApplication.shared.endBackgroundTask(hold) } }
        await note("tapped")
        guard let socket = app.socket else {
            await note("no connection: not signed in, or the phone was still locked after a restart")
            fail("Open Hermsight to answer. It couldn’t read its sign-in yet.")
            return
        }
        do {
            try await AlertAnswer.send(
                socket, session: session, prompt: prompt, generation: generation, choice: choice,
                fresh: UIApplication.shared.applicationState != .active, note: { await note($0) })
            app.pro.award(.decided, prompt)
        } catch let f as AlertAnswer.Failed {
            fail(f.step == "connect" ? "Couldn’t reach your computer. Open the app to answer." : f.why)
        } catch {
            await note("failed: \(error.friendly)")
            fail(error.friendly)
        }
        if let api = app.api { await ActionLog.send(api, device: app.push.fileID) }
    }

    static func waitForOutbox() async {
        let end = Date(timeIntervalSinceNow: 20)
        while !AppModel.shared.outbox.items.isEmpty, Date.now < end { try? await Task.sleep(for: .milliseconds(200)) }
        if !AppModel.shared.outbox.items.isEmpty {
            fail("Your message is saved and will send when your computer is reachable.")
        }
    }

    private static func fail(_ why: String) {
        let c = UNMutableNotificationContent()
        c.title = "Not sent yet"
        c.body = why
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

/// The backstop: even if a push is lost, iOS wakes the app now and then and it checks the computer itself.
enum BackgroundRefresh {
    static let id = "app.hermsight.refresh"
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated {
                schedule()
                // Reported exactly once, whichever comes first.
                let work = Task {
                    await run()
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func posted(_ id: String) {
        UserDefaults.standard.set(
            Array(((UserDefaults.standard.stringArray(forKey: "notified") ?? []) + [id]).suffix(300)),
            forKey: "notified")
    }

    static func run() async {
        let app = AppModel.shared
        await app.launch()
        guard app.api != nil else { return }
        let before = Set(app.inbox.events.map(\.id))
        await app.refreshAll()
        let sent = Set(UserDefaults.standard.stringArray(forKey: "notified") ?? [])
        let fresh = app.inbox.unread.filter { !before.contains($0.id) && !sent.contains($0.id) }
        for e in fresh.prefix(5) { Notifications.post(e) }
        UserDefaults.standard.set(Array((Array(sent) + fresh.map(\.id)).suffix(300)), forKey: "notified")
    }
}
