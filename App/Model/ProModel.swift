import Foundation
import HermsightKit
import Observation
import UserNotifications

/// Alerts, history, goals, loose ends, playbooks, the brief and progress. Everything here is computed on the phone from data it already has.
@Observable final class ProModel {
    private(set) var state = ProState() {
        didSet { if state.chosenNames != oldValue.chosenNames { applyNames() } }
    }
    /// Goes up when a job is given a name, so a list showing job names draws itself again.
    private(set) var namesVersion = 0
    private(set) var histories: [String: BoardHistory] = [:]
    private(set) var loose: [LooseEnd] = []
    private(set) var snoozed: [String: Date] = [:]
    @ObservationIgnored unowned var app: AppModel!
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var thinking: Task<Void, Never>?
    @ObservationIgnored private var synced = false
    @ObservationIgnored private var syncing: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var told: JSONValue?
    @ObservationIgnored private var restored = false

    var rules: [WatchRule] { state.rules.filter { !$0.deleted } }
    var goals: [Goal] { state.goals.filter { !$0.deleted } }
    var playbooks: [Playbook] {
        state.playbooks.filter { !$0.deleted }.sorted {
            ($0.lastUsed ?? .distantPast, $0.title) > ($1.lastUsed ?? .distantPast, $1.title)
        }
    }

    func rules(for board: String) -> [WatchRule] { rules.filter { $0.board == board } }
    func goals(for board: String) -> [Goal] { goals.filter { $0.board == board } }
    func history(_ id: String) -> BoardHistory { histories[id] ?? BoardHistory() }

    // MARK: Storage

    func restore() async {
        guard !restored else { return }
        restored = true
        if let s = await DiskCache.shared.load(ProState.self, "pro.json") { state = s.merged(with: state) }
        snoozed = (await DiskCache.shared.load([String: Date].self, "snoozed.json") ?? [:]).filter { $0.value > .now }
        for b in app.boards.boards {
            if let h = await DiskCache.shared.load(BoardHistory.self, "history-\(b.id).json") { histories[b.id] = h }
        }
        for b in app.boards.boards where histories[b.id] == nil {
            histories[b.id, default: BoardHistory()].record(from: nil, to: b)
        }
        share()
        rethink()
    }

    func clear() {
        state = ProState()
        histories = [:]
        loose = []
        snoozed = [:]
        synced = false
        told = nil
        saving?.cancel()
        SharedPlaybook.save([])
    }

    func setDemo(_ s: ProState, _ h: [String: BoardHistory]) {
        state = s
        histories = h
        restored = true
        rethink()
    }

    func connected() { Task { await sync() } }
    func refresh() async { if !app.isDemo { await sync() } }
    private func changed() {
        share()
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let s = state
            if !app.isDemo { await DiskCache.shared.save(s, "pro.json") }
            await sync()
        }
    }

    /// Reads, merges and writes, so two devices add to each other instead of overwriting.
    private func sync() async {
        if let s = syncing {
            again = true
            return await s.value
        }
        repeat {
            again = false
            let t = Task { await syncOnce() }
            syncing = t
            await t.value
            syncing = nil
        } while again
    }

    private func syncOnce() async {
        guard let api = app.api else { return }
        let path = "~/.hermes/hermsight/app.json"
        do {
            let text = try await api.readText(path)
            guard app.api === api else { return }
            if let t = text, ProState.decode(t) == nil {
                // Not something this version can read. It is kept aside rather than written over.
                let name = "~/.hermes/hermsight/app-unreadable-\(Int(Date.now.timeIntervalSince1970)).json"
                try await api.writeText(name, t)
            }
            // What Hermes added or changed lives in a file of its own, so neither side writes over the other.
            let theirs = try await api.readText("~/.hermes/hermsight/from-hermes.json").flatMap(ProState.decode)
            guard app.api === api else { return }
            let remote = [text.flatMap(ProState.decode), theirs].compactMap(\.self)
            if !remote.isEmpty {
                let m = remote.reduce(state) { $0.merged(with: $1) }
                if m.encoded() != state.encoded() {
                    state = m
                    share()
                    rethink()
                    await DiskCache.shared.save(m, "pro.json")
                }
            }
            guard let out = state.forComputer() else { return }
            if let t = text, let v = try? JSONValue.parse(t), v == out {
                synced = true
                await tellHermes(api)
                return
            }
            // Nothing made yet: leave the computer alone.
            if text == nil, state.rules.isEmpty, state.goals.isEmpty, state.playbooks.isEmpty, state.ledger.isEmpty,
                state.names.isEmpty
            {
                return
            }
            try await api.makeDirectory("~/.hermes/hermsight")
            try await api.writeText(path, String(decoding: out.data(), as: UTF8.self))
            synced = true
            await tellHermes(api)
        } catch {}
    }

    /// Hermes asks for this when the person wants to know what's waiting. It stays on their own computer.
    private func tellHermes(_ api: HermesAPI) async {
        let ends = loose.prefix(30).map { e -> JSONValue in
            ["title": .string(e.title), "detail": .string(e.detail), "board": .string(e.boardID ?? "")]
        }
        let aims = goals.prefix(30).compactMap { g -> JSONValue? in
            guard let p = progress(g) else { return nil }
            return ["goal": .string(g.title), "now": .number(p), "target": .number(g.target)]
        }
        let now: JSONValue = ["loose": .array(Array(ends)), "progress": .array(Array(aims))]
        guard now != told, var doc = now.object else { return }
        doc["at"] = .string(Date.now.formatted(.iso8601))
        do {
            try await api.writeText(
                "~/.hermes/hermsight/phone.json", String(decoding: JSONValue.object(doc).data(), as: UTF8.self))
            told = now
        } catch {}
    }

    private func share() {
        let p =
            app.isDemo
            ? []
            : playbooks.filter { $0.blanks.count <= 1 }
                .map {
                    SharedPlaybook(id: $0.id, title: $0.title, icon: $0.icon, steps: $0.steps, blank: $0.sharedBlank)
                }
        SharedPlaybook.save(Array(p.prefix(20)))
    }

    // MARK: Boards

    func boardUpdated(from old: Board?, to new: Board, edits: BoardEdits?) {
        histories[new.id, default: BoardHistory()].record(from: old, to: new)
        if !macIsWatching {
            for r in rules where r.board == new.id {
                for h in r.hits(from: old, to: new, edits: edits) {
                    app.inbox.addLocal(
                        InboxEvent(id: h.id, kind: .board, title: h.title, body: h.body, boardID: new.id, date: .now))
                }
            }
        }
        let h = histories[new.id]
        let id = new.id
        Task { await DiskCache.shared.save(h, "history-\(id).json") }
        checkGoals()
        rethink()
    }

    func boardRemoved(_ id: String) {
        histories[id] = nil
        Task { await DiskCache.shared.remove("history-\(id).json") }
        for i in state.rules.indices where state.rules[i].board == id {
            state.rules[i].deleted = true
            state.rules[i].updatedAt = .now
        }
        for i in state.goals.indices where state.goals[i].board == id {
            state.goals[i].deleted = true
            state.goals[i].updatedAt = .now
        }
        changed()
        rethink()
    }

    /// The plugin sees every change even while the phone is off, so the phone only steps in when it isn't there.
    var macIsWatching: Bool {
        guard let v = app.push.bridgeVersion, let seen = app.push.bridgeLastSeen, synced else { return false }
        return v.compare("1.1", options: .numeric) != .orderedAscending && Date.now.timeIntervalSince(seen) < 300
    }

    func save(_ r: WatchRule) {
        var r = r
        r.updatedAt = .now
        if let i = state.rules.firstIndex(where: { $0.id == r.id }) {
            state.rules[i] = r
        } else {
            state.rules.append(r)
        }
        changed()
    }

    func delete(_ r: WatchRule) {
        var r = r
        r.deleted = true
        save(r)
    }

    func save(_ g: Goal) {
        var g = g
        g.updatedAt = .now
        if let i = state.goals.firstIndex(where: { $0.id == g.id }) {
            state.goals[i] = g
        } else {
            state.goals.append(g)
        }
        changed()
        checkGoals()
    }

    func delete(_ g: Goal) {
        var g = g
        g.deleted = true
        save(g)
    }

    func save(_ p: Playbook) {
        var p = p
        p.updatedAt = .now
        if let i = state.playbooks.firstIndex(where: { $0.id == p.id }) {
            state.playbooks[i] = p
        } else {
            state.playbooks.append(p)
        }
        changed()
    }

    func delete(_ p: Playbook) {
        var p = p
        p.deleted = true
        save(p)
    }

    // MARK: Names

    /// One place knows what each job is called, and every screen and alert asks it.
    private func applyNames() {
        let names = state.chosenNames
        PlainName.setChosen(names)
        JobNamesStore.save(names)
        namesVersion += 1
        app?.inbox.rebuild()
        rethink()
    }

    /// What the person calls a job. Nothing typed gives the job back the name worked out for it.
    func rename(job: String, to title: String) {
        let t = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        var n = JobName(job: job, title: t, updatedAt: .now, deleted: t.isEmpty)
        if let i = state.names.firstIndex(where: { $0.id == n.id }) {
            n.updatedAt = max(.now, state.names[i].updatedAt.addingTimeInterval(1))
            state.names[i] = n
        } else {
            state.names.append(n)
        }
        changed()
    }

    func progress(_ g: Goal) -> Double? { g.progress(app.boards.board(g.board), history(g.board)) }
    private func checkGoals() {
        for g in goals {
            if let p = progress(g), g.target > 0, p >= g.target { award(.goal, g.id + "|" + g.periodKey(.now)) }
        }
    }

    @discardableResult func run(_ p: Playbook, values: [String: String], open: Bool = true) -> ChatStore? {
        let steps = p.filled(values)
        guard !steps.isEmpty else { return nil }
        var q = p
        q.uses += 1
        q.lastUsed = .now
        save(q)
        let c = app.newChat(open: open)
        c.titleOverride = p.title
        c.send(steps: steps)
        return c
    }

    func saveAsPlaybook(title: String, ask: String) {
        save(Playbook(title: String(title.prefix(60)), steps: [ask]))
        app.toast("Saved to Playbooks")
    }

    // MARK: Loose ends

    func rethink() {
        thinking?.cancel()
        thinking = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let all = await Self.find(app.boards.boards, histories, app.inbox.unread, app.automations.jobs)
            guard !Task.isCancelled else { return }
            let found = all.filter { (snoozed[$0.id] ?? .distantPast) < .now }
            if found != loose { loose = found }
            schedule()
        }
    }

    @concurrent nonisolated private static func find(
        _ b: [Board], _ h: [String: BoardHistory], _ u: [InboxEvent], _ j: [CronJob]
    ) async -> [LooseEnd] { LooseEnd.find(boards: b, history: h, unread: u, jobs: j) }
    func snooze(_ l: LooseEnd, days: Int) { hide(l, until: .now.addingTimeInterval(Double(days) * 86400)) }
    func close(_ l: LooseEnd) {
        hide(l, until: .now.addingTimeInterval(400 * 86400))
        if let e = l.eventID, let ev = app.inbox.events.first(where: { $0.id == e }) {
            app.inbox.markRead(ev)
        } else {
            award(.closed, l.id)
        }
    }

    func handle(_ l: LooseEnd) {
        if let s = l.sessionID {
            hide(l, until: .now.addingTimeInterval(7 * 86400))
            app.openChat(s)
            return
        }
        guard !l.prompt.isEmpty else {
            if let b = l.boardID { app.openBoard(b) }
            return
        }
        hide(l, until: .now.addingTimeInterval(3 * 86400))
        app.newChat(draft: l.prompt, send: true).titleOverride = l.title
    }

    private func hide(_ l: LooseEnd, until: Date) {
        snoozed[l.id] = until
        loose.removeAll { $0.id == l.id }
        let s = snoozed
        Task { await DiskCache.shared.save(s, "snoozed.json") }
    }

    // MARK: Brief

    var brief: Brief {
        Brief(
            waiting: app.waitingStores.map { s in
                let p = s.transcript.prompts.first
                let detail: String =
                    switch p?.kind {
                    case .approval: p?.plainWords ?? "Hermes wants to run a command."
                    case .questions(let q): q.first?.text ?? "Hermes has a question."
                    case .secret: "Hermes needs a password."
                    case nil: ""
                    }
                return .init(id: "wait|" + s.id, title: s.title, detail: detail, link: .chat(s.id))
            }
                + app.inbox.asks.map {
                    .init(
                        id: "ask|" + $0.id, title: $0.displayTitle, detail: HumanText.shorten($0.body, to: 160),
                        link: .result($0.id))
                }, loose: loose,
            results: app.inbox.unread.filter { Date.now.timeIntervalSince($0.date) < 2 * 86400 && !$0.asksForReply },
            boards: app.boards.visible.map { ($0.id, $0.title, app.boards.changes[$0.id]?.count ?? 0, $0.summary) },
            goals: goals.compactMap { g in progress(g).map { (g.title, $0, g.target) } },
            next: app.automations.upcoming.compactMap { j in j.nextRun.map { (j.id, j.name, $0) } })
    }

    // MARK: Suggestions

    /// Offers that were turned down, by id. Read by the view, so a change redraws it.
    private(set) var notSuggested = Set(UserDefaults.standard.stringArray(forKey: Prefs.notSuggested) ?? [])

    /// What the app could do for the person right now, given what has been happening.
    var suggestions: [Suggestion] {
        let week = app.inbox.events.filter { Date.now.timeIntervalSince($0.date) < 7 * 86400 }
        return Suggestion.find(
            jobs: app.automations.jobs, unread: app.inbox.unread, ideas: app.boards.ideas,
            briefOn: UserDefaults.standard.bool(forKey: Prefs.briefOn) || briefTurnedOn,
            alertsAreQuiet: app.push.permission == .quiet || app.push.permission == .notAsked,
            missedAsks: week.filter { [.approval, .question].contains($0.kind) || $0.asksForReply }.count,
            canNameJobs: Self.atLeast(app.push.bridgeVersion, 1, 11), dismissed: notSuggested)
    }

    @ObservationIgnored private var briefTurnedOn = false

    /// The plugin on the computer is new enough for something only newer ones can do.
    static func atLeast(_ version: String?, _ major: Int, _ minor: Int) -> Bool {
        let p = (version ?? "").split(separator: ".").compactMap { Int($0) }
        guard p.count >= 2 else { return false }
        return (p[0], p[1]) >= (major, minor)
    }

    func turnDown(_ s: Suggestion) {
        notSuggested.insert(s.id)
        UserDefaults.standard.set(Array(notSuggested), forKey: Prefs.notSuggested)
    }

    /// Does what the suggestion offers. The offer goes away, whether or not the thing it pointed at is solved yet.
    func take(_ s: Suggestion) {
        switch s.kind {
        case .fixFailing, .catchUp, .nameJobs:
            app.newChat(draft: s.prompt, send: true).titleOverride = s.title
            for id in s.eventIDs { if let e = app.inbox.events.first(where: { $0.id == id }) { app.inbox.markRead(e) } }
        case .board:
            // The screen that offers it opens the board sheet itself; taking it there settles the offer.
            return
        case .morningBrief:
            UserDefaults.standard.set(true, forKey: Prefs.briefOn)
            briefTurnedOn = true
            rethink()
            app.toast("Morning brief is on, at 8")
        case .loudAlerts:
            Task { await app.push.ask() }
        }
        turnDown(s)
    }

    /// Reminders and the morning brief, kept in step with what the boards say now.
    private func schedule() {
        let center = UNUserNotificationCenter.current()
        let d = UserDefaults.standard
        let on = !app.isDemo && app.push.permission == .allowed
        let reminders =
            on && (d.object(forKey: Prefs.reminders) as? Bool ?? true) ? BoardReminder.upcoming(app.boards.boards) : []
        let preview = d.object(forKey: Prefs.previews) as? Bool ?? true
        var want: [UNNotificationRequest] = reminders.map { r in
            let c = UNMutableNotificationContent()
            c.title = preview ? r.title : "Coming up"
            c.body = preview ? r.body : "Open to see the details."
            c.sound = .default
            c.userInfo = ["board": r.boardID]
            return UNNotificationRequest(
                identifier: r.id, content: c,
                trigger: UNCalendarNotificationTrigger(
                    dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: r.fire),
                    repeats: false))
        }
        if on, d.bool(forKey: Prefs.briefOn) {
            let minutes = d.object(forKey: Prefs.briefTime) as? Int ?? 480
            let b = brief
            for n in 0..<7 {
                guard let day = Calendar.current.date(byAdding: .day, value: n, to: .now),
                    let t = Calendar.current.date(
                        bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day), t > .now
                else { continue }
                let c = UNMutableNotificationContent()
                c.title = "Your brief"
                c.sound = .default
                c.userInfo = ["open": "brief"]
                // Only the next one can describe today. Later ones are replaced as soon as the app refreshes.
                c.body = preview && t.timeIntervalSinceNow < 26 * 3600 ? b.headline : "Ready when you are."
                want.append(
                    UNNotificationRequest(
                        identifier: "brief-\(n)", content: c,
                        trigger: UNCalendarNotificationTrigger(
                            dateMatching: Calendar.current.dateComponents(
                                [.year, .month, .day, .hour, .minute], from: t), repeats: false)))
            }
        }
        let ids = Set(want.map(\.identifier))
        let requests = want
        Task {
            let old = await center.pendingNotificationRequests()
                .map(\.identifier)
                .filter { ($0.hasPrefix("rem-") || $0.hasPrefix("brief-")) && !ids.contains($0) }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for r in requests { try? await center.add(r) }
        }
    }

    // MARK: Progress

    var level: Momentum.Level { Momentum.level(state.ledger) }
    static var showsProgress: Bool { UserDefaults.standard.object(forKey: Prefs.progress) as? Bool ?? true }

    func award(_ kind: Momentum.Kind, _ key: String) {
        guard !app.isDemo, Self.showsProgress, let e = Momentum.award(kind, key, to: state.ledger) else { return }
        let before = level
        let badges = Dictionary(uniqueKeysWithValues: Momentum.badges(state.ledger).map { ($0.id, $0.tier) })
        state.ledger.append(e)
        changed()
        let after = level
        if let b = Momentum.badges(state.ledger).first(where: { $0.tier > badges[$0.id] ?? 0 }) {
            celebrate(
                b.tiers.count == 1 ? b.title : "\(b.title), \(b.tierName.lowercased())",
                b.tiers.count == 1 ? "Your first badge" : "\(b.count) \(b.detail.lowercased())", b.icon)
        } else if after.number > before.number {
            celebrate("Level \(after.number)", after.title, "arrow.up.circle.fill")
        }
    }

    private func celebrate(_ title: String, _ body: String, _ icon: String) {
        guard app.isActive, app.banner == nil else { return }
        app.banner = Banner(title: title, body: body, icon: icon, chatID: nil, today: "momentum")
        Haptics.success()
    }

    static var day: String { Calendar.current.startOfDay(for: .now).formatted(.iso8601.year().month().day()) }
}
