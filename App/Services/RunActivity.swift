import ActivityKit
import Foundation
import HermsightKit

/// Shows running tasks on the Lock Screen and Dynamic Island: a card for each chat that is working, so two that
/// work at once don't take turns in one card.
final class RunActivity {
    static let shared = RunActivity()
    private struct Card {
        var id: String
        var last: RunActivityAttributes.ContentState
    }
    private var cards: [String: Card] = [:]
    /// More than this at once says less, not more.
    private let most = 3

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
        var state = RunActivityAttributes.ContentState(
            status: t.cardStatus, step: steps, finished: !t.isBusy, waiting: !t.prompts.isEmpty)
        // Whether nothing is happening is the computer's to say: it knows what is running. The phone only says when
        // it last heard, and the card says that once it is out of date.
        state.since = t.lastActivity?.timeIntervalSince1970
        if let l = t.live, l.planTotal > 0 {
            let preview = UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true
            state.planDone = l.planDone
            state.planTotal = l.planTotal
            state.planNow = preview ? l.planNow.map { String($0.prefix(80)) } : nil
        }
        // An approval can be answered on the card itself. Its words are shown only if previews are allowed.
        if let p = t.prompts.first, case .approval = p.kind, case .prompt(let generation) = p.route {
            let preview = UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true
            state.ask = preview ? p.plainWords.map { String($0.prefix(140)) } : "Hermes wants to run something"
            state.prompt = p.id
            state.generation = generation
        }
        // Helpers still out means the work isn't done, even when the reply is.
        guard t.isBusy else {
            if let card = cards.removeValue(forKey: s.id) { Task { await Self.finish(card.id, state) } }
            return
        }
        if let card = cards[s.id] {
            guard state != card.last else { return }
            cards[s.id]?.last = state
            Task { await Self.push(card.id, state, quietBy: t.lastActivity) }
            return
        }
        // Short answers don't need a Lock Screen card; tool work does.
        guard steps >= 1, cards.count < most else { return }
        let preview = UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true
        let attrs = RunActivityAttributes(title: preview ? s.title : "Hermes", sessionID: sid, startedAt: .now)
        let made = try? Activity.request(
            attributes: attrs, content: .init(state: state, staleDate: .now.addingTimeInterval(Self.freshFor)),
            pushType: .token)
        if let made {
            cards[s.id] = Card(id: made.id, last: state)
            // The computer keeps the card current while the phone is locked, through this address.
            Task { [steps] in
                for await data in made.pushTokenUpdates {
                    let token = data.map { String(format: "%02x", $0) }.joined()
                    await AppModel.shared.push.registerCard(
                        activity: made.id, session: sid, token: token, steps: steps)
                }
            }
        }
    }

    /// How long a card the app drew stays current. The computer's own updates renew it while Hermes works; with
    /// none coming, the card then says when it last heard.
    static let freshFor: TimeInterval = 180

    nonisolated private static func push(
        _ id: String, _ s: RunActivityAttributes.ContentState, quietBy last: Date?
    )
        async
    {
        for a in Activity<RunActivityAttributes>.activities where a.id == id {
            await a.update(.init(state: s, staleDate: .now.addingTimeInterval(freshFor)))
        }
    }

    nonisolated private static func finish(_ id: String, _ s: RunActivityAttributes.ContentState?) async {
        for a in Activity<RunActivityAttributes>.activities where a.id == id {
            await a.end(
                s.map { .init(state: $0, staleDate: nil) }, dismissalPolicy: .after(.now.addingTimeInterval(120)))
        }
    }

    /// Once Hermes's live list has been read again, a card for a chat it no longer runs ends, even if that chat
    /// never told the app it stopped: Hermes restarted, or the turn ended while the app was away.
    func settle(_ app: AppModel) {
        for (id, card) in cards {
            let store = app.openStore(id)
            let listed = store.flatMap { s in app.chats.row(for: s.sessionID ?? s.id) }?.isActive ?? false
            guard WorkState.cardEnds(listed: listed, transcript: store?.transcript) else { continue }
            cards[id] = nil
            var last = card.last
            last.finished = true
            last.status = "Stopped"
            Task { await Self.finish(card.id, last) }
        }
    }

    /// Activities from a previous launch can no longer be updated.
    nonisolated static func cleanUp() {
        Task { for a in Activity<RunActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
    }
}
