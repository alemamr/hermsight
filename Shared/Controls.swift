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

    func perform() async throws -> some IntentResult {
        guard await CardAnswer.begin(prompt, allow: allow) else { return .result() }
        // Started cold, the app may still be setting itself up.
        for _ in 0..<30 where ApprovalHook.answer == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let sent = await ApprovalHook.answer?(session, prompt, generation, allow) ?? false
        await CardAnswer.end(prompt, allow: allow, sent: sent)
        return .result()
    }
}

/// An answer on its way, whichever button it came from: the card's own or the alert's. Both show on the card, and
/// an alert that asked the same thing goes once it is answered.
nonisolated enum CardAnswer {
    private static let sending = Mutex<Set<String>>([])
    private static var taps: CardTaps { CardTaps(UserDefaults(suiteName: WidgetSnapshot.group)) }

    /// The card says "Allowing…" before anything is sent. False when there is nothing to send: it is being
    /// answered already, or Hermes has stopped waiting.
    static func begin(_ prompt: String, allow: Bool) async -> Bool {
        guard sending.withLock({ $0.insert(prompt).inserted }) else { return false }
        if taps.held(prompt) != nil {  // answered by an earlier tap
            _ = sending.withLock { $0.remove(prompt) }
            return false
        }
        let cards = Activity<RunActivityAttributes>.activities.filter { $0.content.state.prompt == prompt }
        if let until = cards.compactMap(\.content.state.until).first, Date.now.timeIntervalSince1970 >= until {
            for c in cards {
                await c.update(
                    ActivityContent(
                        state: c.content.state.ranOut, staleDate: nil, relevanceScore: c.content.state.ranOut.rank))
            }
            _ = sending.withLock { $0.remove(prompt) }
            return false
        }
        // Kept first: whatever update reaches the card next, it shows this answer, never the buttons again.
        taps.hold(prompt, allow: allow)
        for c in cards {
            var s = c.content.state
            s.answering = allow ? "allow" : "deny"
            s.sendFailed = nil
            await c.update(ActivityContent(state: s, staleDate: c.content.staleDate, relevanceScore: s.rank))
        }
        return true
    }

    static func end(_ prompt: String, allow: Bool, sent: Bool) async {
        defer { _ = sending.withLock { $0.remove(prompt) } }
        if !sent { taps.release(prompt) }
        for c in Activity<RunActivityAttributes>.activities where c.content.state.prompt == prompt {
            var s = c.content.state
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
            await c.update(ActivityContent(state: s, staleDate: c.content.staleDate, relevanceScore: s.rank))
        }
        if sent { clearAlerts(prompt) }
    }

    /// The alerts that asked this. Their buttons would do nothing now.
    static func clearAlerts(_ prompt: String) {
        UNUserNotificationCenter.current().getDeliveredNotifications { all in
            let ids = all.filter {
                $0.request.content.categoryIdentifier == "approval"
                    && $0.request.content.userInfo["prompt"] as? String == prompt
            }.map(\.request.identifier)
            if !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }
}
