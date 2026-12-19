import AppIntents
import Foundation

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
        (@Sendable (_ session: String, _ prompt: String, _ generation: Int, _ allow: Bool) async -> Void)?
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
        // Started cold, the app may still be setting itself up.
        for _ in 0..<30 where ApprovalHook.answer == nil { try? await Task.sleep(for: .milliseconds(100)) }
        await ApprovalHook.answer?(session, prompt, generation, allow)
        return .result()
    }
}
