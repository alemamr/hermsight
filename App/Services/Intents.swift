import AppIntents
import HermsightKit

struct AskHermesIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Hermes"
    static let description = IntentDescription("Starts a new task on your Hermes and lets you get on with your day.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Task", requestValueDialog: "What should Hermes do?") var task: String
    static var parameterSummary: some ParameterSummary { Summary("Ask Hermes to \(\.$task)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let app = AppModel.shared
        await app.launch()
        guard app.phase == .ready else {
            return .result(dialog: "Open Hermsight and connect to your Hermes first.")
        }
        app.newChat(draft: task, send: true, open: false)
        await QuickAction.waitForOutbox()
        return .result(
            dialog: app.outbox.items.isEmpty
                ? "Hermes is on it." : "Saved. It will start when your computer is reachable.")
    }
}

struct NewChatIntent: AppIntent {
    static let title: LocalizedStringResource = "New Hermes Chat"
    static let supportedModes: IntentModes = .foreground(.immediate)
    @MainActor func perform() async throws -> some IntentResult {
        await AppModel.shared.launch()
        AppModel.shared.newChat()
        return .result()
    }
}

struct OpenBoardsIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Hermes Boards"
    static let supportedModes: IntentModes = .foreground(.immediate)
    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.router.tab = .boards
        return .result()
    }
}

struct PlaybookChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playbook"
    static let defaultQuery = PlaybookQuery()
    var id: String
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct PlaybookQuery: EntityQuery {
    @MainActor private func all() async -> [PlaybookChoice] {
        await AppModel.shared.launch()
        return AppModel.shared.pro.playbooks.map { PlaybookChoice(id: $0.id, title: $0.title) }
    }

    func entities(for ids: [String]) async throws -> [PlaybookChoice] { await all().filter { ids.contains($0.id) } }
    func suggestedEntities() async throws -> [PlaybookChoice] { await all() }
}

struct RunPlaybookIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Hermes Playbook"
    static let description = IntentDescription("Runs one of your playbooks on your computer.")
    static let supportedModes: IntentModes = .background
    @Parameter(title: "Playbook") var playbook: PlaybookChoice
    @Parameter(title: "Details", description: "Fills in the playbook’s blank") var details: String?
    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$playbook)") { \.$details } }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let app = AppModel.shared
        await app.launch()
        guard app.phase == .ready, let p = app.pro.playbooks.first(where: { $0.id == playbook.id }) else {
            return .result(dialog: "That playbook isn’t here any more.")
        }
        var values: [String: String] = [:]
        if !p.blanks.isEmpty {
            var text = details ?? ""
            if text.isEmpty {
                text = try await $details.requestValue("What should go in “\(p.blanks.joined(separator: ", "))”?")
            }
            for b in p.blanks { values[b] = text }
        }
        app.pro.run(p, values: values, open: false)
        await QuickAction.waitForOutbox()
        return .result(
            dialog: app.outbox.items.isEmpty
                ? "Hermes is on it." : "Saved. It will start when your computer is reachable.")
    }
}

struct BriefIntent: AppIntent {
    static let title: LocalizedStringResource = "Hermes Brief"
    static let description = IntentDescription("Tells you what finished, what changed and what needs you.")
    static let supportedModes: IntentModes = .background
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let app = AppModel.shared
        await app.launch()
        if await QuickAction.online(6) { await app.refreshAll() }
        let b = app.pro.brief
        return .result(dialog: IntentDialog(full: "\(b.spoken)", supporting: "\(b.headline)"))
    }
}

struct HermsightShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskHermesIntent(), phrases: ["Ask \(.applicationName)", "Start a task in \(.applicationName)"],
            shortTitle: "Ask Hermes", systemImageName: "text.bubble.fill")
        AppShortcut(
            intent: NewChatIntent(), phrases: ["New chat in \(.applicationName)"], shortTitle: "New Chat",
            systemImageName: "square.and.pencil")
        AppShortcut(
            intent: BriefIntent(), phrases: ["Get my \(.applicationName) brief", "\(.applicationName) brief"],
            shortTitle: "Brief", systemImageName: "sun.horizon.fill")
        AppShortcut(
            intent: RunPlaybookIntent(),
            phrases: ["Run \(\.$playbook) in \(.applicationName)", "Run a \(.applicationName) playbook"],
            shortTitle: "Run Playbook", systemImageName: "bolt.circle.fill")
        AppShortcut(
            intent: OpenBoardsIntent(), phrases: ["Open boards in \(.applicationName)"], shortTitle: "Boards",
            systemImageName: "square.grid.2x2")
    }
}
