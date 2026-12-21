import ActivityKit
import AppIntents
import Foundation
import HermsightKit
import Synchronization
import UserNotifications

/// What a control asked for, left where the app finds it as it opens.
nonisolated enum PendingAction {
    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.group)?.appending(
            path: "action.txt")
    }

    static func set(_ s: String) { if let url { try? Data(s.utf8).write(to: url, options: .atomic) } }
    static func take() -> String? {
        guard let url, let d = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return String(data: d, encoding: .utf8)
    }
}

nonisolated struct AskHermesControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Hermes"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground(.immediate)
    func perform() async throws -> some IntentResult {
        PendingAction.set("new")
        return .result()
    }
}

/// How an answer given on the Lock Screen reaches the app's own connection. The app sets it as it starts; the
/// widget extension, which only draws the buttons, never does.
nonisolated enum ApprovalHook {
    nonisolated(unsafe) static var answer:
        (@Sendable (_ session: String, _ prompt: String, _ generation: Int, _ allow: Bool) async -> Bool)?
}

/// Allow or deny from the Lock Screen card. iOS asks for Face ID first, then runs this inside the app.
struct AnswerApprovalIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Hermes"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Chat") var session: String
    @Parameter(title: "Request") var prompt: String
    @Parameter(title: "Turn") var generation: Int
    @Parameter(title: "Allow") var allow: Bool

    init() {}
    init(session: String, prompt: String, generation: Int, allow: Bool) {
        self.session = session
        self.prompt = prompt
        self.generation = generation
        self.allow = allow
    }

    /// Requests being answered from a card right now: a second tap on the same one does nothing.
    private static let sending = Mutex<Set<String>>([])

    func perform() async throws -> some IntentResult {
        guard Self.sending.withLock({ $0.insert(prompt).inserted }) else { return .result() }
        defer { _ = Self.sending.withLock { $0.remove(prompt) } }
        let taps = CardTaps(UserDefaults(suiteName: WidgetSnapshot.group))
        if taps.held(prompt) != nil { return .result() }  // answered by an earlier tap
        let card = Activity<RunActivityAttributes>.activities.first {
            $0.attributes.sessionID == session && $0.content.state.prompt == prompt
        }
        // Hermes has stopped waiting: there is nothing to answer, so the card says that and nothing is sent.
        if let card, let until = card.content.state.until, Date.now.timeIntervalSince1970 >= until {
            await card.update(ActivityContent(state: card.content.state.ranOut, staleDate: nil))
            return .result()
        }
        // Kept first: whatever update reaches the card next, it shows this answer, never the buttons again.
        taps.hold(prompt, allow: allow)
        // The card answers the tap at once, before anything is sent: "Allowing…", with the buttons gone.
        if let card {
            if card.content.state.answering != nil { return .result() }
            var s = card.content.state
            s.answering = allow ? "allow" : "deny"
            s.sendFailed = nil
            await card.update(ActivityContent(state: s, staleDate: card.content.staleDate))
        }
        // Started cold, the app may still be setting itself up.
        for _ in 0..<30 where ApprovalHook.answer == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let sent = await ApprovalHook.answer?(session, prompt, generation, allow) ?? false
        if let card {
            var s = card.content.state
            s.answering = nil
            if sent {
                // Until the computer's own update arrives, the card says what was decided, with no buttons.
                s.answered = allow ? "allowed" : "denied"
                s.status = allow ? "Allowed" : "Denied"
                s.waiting = false
                s.prompt = nil
                s.generation = nil
            } else {
                s.sendFailed = true
            }
            await card.update(ActivityContent(state: s, staleDate: card.content.staleDate))
        }
        if sent {
            // The quiet alert for it waiting in Notification Center is answered too.
            let c = UNUserNotificationCenter.current()
            let ids = await c.deliveredNotifications()
                .filter { $0.request.content.userInfo["prompt"] as? String == prompt }.map(\.request.identifier)
            c.removeDeliveredNotifications(withIdentifiers: ids)
        } else {
            taps.release(prompt)
        }
        return .result()
    }
}
