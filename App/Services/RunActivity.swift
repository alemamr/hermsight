import ActivityKit
import Foundation
import HermsightKit

/// Shows a running task on the Lock Screen and Dynamic Island.
final class RunActivity {
    static let shared = RunActivity()
    private var current: String?
    private var chat = ""
    private var last: RunActivityAttributes.ContentState?

    func update(_ s: ChatStore) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let sid = s.sessionID else { return }
        let t = s.transcript
        let steps = t.items.reversed()
            .prefix {
                if case .user = $0.content { return false }
                return true
            }
            .filter {
                if case .tool = $0.content { return true }
                return false
            }.count
        let state = RunActivityAttributes.ContentState(
            status: t.live?.text ?? (t.isRunning ? "Writing" : "Done"), step: steps,
            finished: !t.isRunning, waiting: !t.prompts.isEmpty)
        if t.isRunning {
            if current == nil || chat != s.id {
                end()
                // Short answers don't need a Lock Screen card; tool work does.
                guard steps >= 1 else { return }
                let preview = UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true
                let attrs = RunActivityAttributes(title: preview ? s.title : "Hermes", sessionID: sid, startedAt: .now)
                current = try? Activity.request(
                    attributes: attrs, content: .init(state: state, staleDate: .now.addingTimeInterval(15 * 60))
                ).id
                chat = s.id
                last = state
            } else if state != last {
                last = state
                if let id = current { Task { await Self.push(id, state) } }
            }
        } else if chat == s.id {
            end(state)
        }
    }

    private func end(_ final: RunActivityAttributes.ContentState? = nil) {
        guard let id = current else { return }
        current = nil
        chat = ""
        last = nil
        Task { await Self.finish(id, final) }
    }

    nonisolated private static func push(_ id: String, _ s: RunActivityAttributes.ContentState) async {
        for a in Activity<RunActivityAttributes>.activities where a.id == id {
            await a.update(.init(state: s, staleDate: .now.addingTimeInterval(15 * 60)))
        }
    }

    nonisolated private static func finish(_ id: String, _ s: RunActivityAttributes.ContentState?) async {
        for a in Activity<RunActivityAttributes>.activities where a.id == id {
            await a.end(
                s.map { .init(state: $0, staleDate: nil) }, dismissalPolicy: .after(.now.addingTimeInterval(120)))
        }
    }

    /// Activities from a previous launch can no longer be updated.
    nonisolated static func cleanUp() {
        Task { for a in Activity<RunActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
    }
}
