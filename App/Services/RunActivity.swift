import ActivityKit
import CryptoKit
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
        // Just back and not caught up: the card keeps what the computer put there, which is newer than what this knows.
        guard !t.unsure else { return }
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
        if cards[s.id] == nil, let started = cards.removeValue(forKey: sid) { cards[s.id] = started }
        if let card = cards[s.id] {
            guard state != card.last else { return }
            cards[s.id]?.last = state
            Task { await Self.push(card.id, state, quietBy: t.lastActivity) }
            return
        }
        // Short answers don't need a Lock Screen card; tool work does.
        guard steps >= 1 || state.waiting, cards.count < most else { return }
        let preview = UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true
        let attrs = RunActivityAttributes(title: preview ? s.title : "Hermes", sessionID: sid, startedAt: .now)
        let content = ActivityContent(
            state: state, staleDate: .now.addingTimeInterval(Self.freshFor), relevanceScore: state.rank)
        // One the computer can update, else one only this app does: a card that may go out of date says so itself,
        // and is better than none.
        let made =
            (try? Activity.request(attributes: attrs, content: content, pushType: .token))
            ?? (try? Activity.request(attributes: attrs, content: content, pushType: nil))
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
            await a.update(.init(state: s, staleDate: .now.addingTimeInterval(freshFor), relevanceScore: s.rank))
        }
    }

    nonisolated private static func finish(
        _ id: String, _ s: RunActivityAttributes.ContentState?,
        at: ActivityUIDismissalPolicy = .after(.now.addingTimeInterval(120))
    ) async {
        for a in Activity<RunActivityAttributes>.activities where a.id == id {
            await a.end(s.map { .init(state: $0, staleDate: nil, relevanceScore: $0.rank) }, dismissalPolicy: at)
        }
    }

    /// Once Hermes's live list has been read again, a card for a chat it no longer runs ends, even if that chat
    /// never told the app it stopped: Hermes restarted, or the turn ended while the app was away.
    func settle(_ app: AppModel) {
        for (id, card) in cards {
            // One the computer started for an approval stays until that is answered or runs out: the computer ends it.
            if card.last.waiting, let until = card.last.until, Date.now.timeIntervalSince1970 < until { continue }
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

    private var watching = false
    /// Cards whose update address is already being passed on, so none is followed twice.
    private var followed: Set<String> = []

    /// A card the computer started for an approval, with the app closed: kept, given its update address so the
    /// computer can keep it current and end it, and used for that chat instead of starting a second one.
    func watchStarted() {
        guard !watching else { return }
        watching = true
        // The ones already up first: iOS announces only new ones, and the card it woke the app for is there already.
        for a in Activity<RunActivityAttributes>.activities { adopt(a) }
        Task {
            for await a in Activity<RunActivityAttributes>.activityUpdates { adopt(a) }
        }
    }

    private func adopt(_ a: Activity<RunActivityAttributes>) {
        let id = a.id
        guard a.activityState == .active || a.activityState == .stale, !cards.values.contains(where: { $0.id == id }),
            followed.insert(id).inserted
        else { return }
        let sid = a.attributes.sessionID
        let steps = a.content.state.step
        cards[sid] = Card(id: id, last: a.content.state)
        Task { await Self.sayWhatItAsks(id) }
        Task {
            for await data in a.pushTokenUpdates {
                let token = data.map { String(format: "%02x", $0) }.joined()
                await AppModel.shared.push.registerCard(activity: id, session: sid, token: token, steps: steps)
            }
        }
    }

    /// A card the computer started says what it asks in words locked for this phone. The app opens them too and puts
    /// them on the card, so it never depends on the card reading the key by itself.
    private static func sayWhatItAsks(_ id: String) async {
        guard UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true else { return }
        await putWords(id)
    }

    nonisolated private static func putWords(_ id: String) async {
        for a in Activity<RunActivityAttributes>.activities where a.id == id {
            var s = a.content.state
            guard let prompt = s.prompt, s.waiting, s.answering == nil,
                let words = CardWords.open(s.askLocked, key: Secrets.load(.alertKey))
            else { return }
            CardAsks(UserDefaults(suiteName: WidgetSnapshot.group)).keep(prompt, words)
            s.ask = words
            await a.update(.init(state: s, staleDate: a.content.staleDate, relevanceScore: s.rank))
        }
    }

    /// Cards from a previous launch that are over or out of date end. One still asking, or still kept current by
    /// the computer, stays: the computer may have started it for an approval while the app was closed.
    nonisolated static func cleanUp() {
        Task {
            for a in Activity<RunActivityAttributes>.activities
            where a.content.state.finished || a.activityState == .stale
                || (!a.content.state.waiting && (a.content.staleDate ?? .distantFuture) < .now)
            {
                await a.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    #if DEBUG
        /// The card the computer starts for an approval, locked the same way, for looking at in the Simulator. With
        /// "work", the card of a task under way.
        static func lockedCard(_ words: String) {
            let key = PushModel.key()
            var raw = (try? JSONSerialization.data(withJSONObject: ["w": words])) ?? Data()
            raw += Data(repeating: 0x20, count: max(0, 400 - raw.count))
            guard
                let box = try? AES.GCM.seal(
                    raw, using: SymmetricKey(data: key), authenticating: Data("card-words-1".utf8)
                ).combined
            else { return }
            var s = RunActivityAttributes.ContentState(
                status: "Waiting for you", step: 0, finished: false, waiting: true)
            s.ask = "Hermes wants to run something. Open Hermsight to see what."
            s.askLocked = box.base64EncodedString()
            s.prompt = "locked-card"
            s.generation = 1
            s.until = Date.now.addingTimeInterval(300).timeIntervalSince1970
            if words == "work" {
                s = .init(status: "Reading a file", step: 3, finished: false, waiting: false)
                s.since = Date.now.timeIntervalSince1970
            }
            let old = Activity<RunActivityAttributes>.activities.filter { $0.attributes.sessionID == "locked" }.map(
                \.id)
            Task { for id in old { await Self.finish(id, nil, at: .immediate) } }
            CardTaps(UserDefaults(suiteName: WidgetSnapshot.group)).release("locked-card")
            _ = try? Activity.request(
                attributes: RunActivityAttributes(
                    title: words == "work" ? "Add up the year" : "Hermes needs your OK", sessionID: "locked",
                    startedAt: .now),
                content: .init(state: s, staleDate: nil, relevanceScore: s.rank), pushType: nil)
        }
    #endif
}
