import Foundation
import HermsightKit
import Observation

/// Results that arrived while you were elsewhere, so they are never buried in a chat list.
@Observable final class InboxModel {
    private nonisolated struct Saved: Codable, Sendable {
        var opened: [String: Date], read: [String], started: Date, log: [InboxEvent], local: [InboxEvent]?
        var bridge: Bool?
    }
    private(set) var log: [InboxEvent] = []
    /// Noticed by the phone itself, when the computer isn't watching.
    private(set) var local: [InboxEvent] = []
    private(set) var opened: [String: Date] = [:]
    private(set) var read: Set<String> = []
    private(set) var bridgeSeen = false
    @ObservationIgnored private var started = Date.now
    @ObservationIgnored private var seenLog: String?
    @ObservationIgnored weak var app: AppModel!
    @ObservationIgnored private var soon: Task<Void, Never>?

    /// Worked out when something changes. Every row and badge reads these, so they must be free to read.
    private(set) var events: [InboxEvent] = []
    private(set) var unread: [InboxEvent] = []
    private(set) var unreadSessions: Set<String> = []
    func rebuild() {
        let e = collect()
        if e != events { events = e }
        let u = e.filter(isUnread)
        if u != unread {
            unread = u
            unreadSessions = Set(u.compactMap(\.sessionID))
        }
    }

    private func collect() -> [InboxEvent] {
        let known = Set(log.map(\.id))
        var out = log + local.filter { !known.contains($0.id) }
        let covered = Set(log.compactMap(\.sessionID))
        // Without the plugin nothing else says a scheduled job finished. Its run then stands for the result, named
        // after the job and never with what Hermes told itself.
        if !bridgeSeen {
            let jobs = app?.automations.jobs ?? []
            for r in app?.chats.runs ?? []
            where !r.isActive && !covered.contains(r.id) && r.lastActive > max(started, opened[r.id] ?? .distantPast) {
                let job = jobs.first { $0.id == r.scheduledJobID }
                out.append(
                    InboxEvent(
                        id: "s-\(r.id)-\(Int(r.lastActive.timeIntervalSince1970))", kind: .cron,
                        title: job?.displayName ?? "Scheduled job", body: "Open it to see what it found.",
                        sessionID: r.id, jobID: r.scheduledJobID, date: r.lastActive))
            }
        }
        for r in app?.chats.rows ?? []
        where !r.isActive && !r.archived && !covered.contains(r.id)
            && r.lastActive > max(started, opened[r.id] ?? .distantPast)
        {
            // With nothing after the request itself, the turn was cut off (Hermes restarted, or it was stopped). It
            // isn't a finished result, and the request is no summary of one.
            let unanswered = r.preview.isEmpty || r.preview == r.title
            out.append(
                InboxEvent(
                    id: "s-\(r.id)-\(Int(r.lastActive.timeIntervalSince1970))", kind: unanswered ? .stopped : .done,
                    title: r.title,
                    body: unanswered ? "It stopped before answering. Open the chat to see how far it got." : r.preview,
                    sessionID: r.id, date: r.lastActive))
        }
        return out.sorted { $0.date > $1.date }
    }

    func isUnread(_ e: InboxEvent) -> Bool {
        if read.contains(e.id) { return false }
        if let s = e.sessionID, let o = opened[s], o >= e.date { return false }
        return e.date > started
    }

    var unreadCount: Int { unread.count }
    /// The badge: only what the person has to act on. Routine results are news, not a task.
    var needsYouCount: Int { unread.count(where: \.needsYou) }

    /// Notes that are really requests, still unanswered and recent enough to matter. A helper has no other way to
    /// ask, and the main chat may have moved on by the time the person looks.
    var asks: [InboxEvent] {
        unread.filter { $0.asksForReply && Date.now.timeIntervalSince($0.date) < 36 * 3600 }
    }

    func restore() async {
        if let s = await DiskCache.shared.load(Saved.self, "inbox.json") {
            opened = s.opened
            read = Set(s.read)
            started = s.started
            log = s.log
            local = s.local ?? []
            bridgeSeen = s.bridge ?? false
            rebuild()
        } else {
            save()
        }
    }

    func clear() {
        log = []
        local = []
        opened = [:]
        read = []
        started = .now
        bridgeSeen = false
        seenLog = nil
        rebuild()
    }

    func setDemo(_ e: [InboxEvent]) {
        log = e
        bridgeSeen = true  // the sample is a computer with the plugin
        started = .distantPast
        rebuild()
    }

    /// force reads the log even when its listing looks unchanged: a pull to refresh, and a computer back from sleep,
    /// whose catch-up results land seconds later. Jordan's two results stayed missing until a relaunch.
    func refresh(force: Bool = false) async {
        guard let api = app.api else { return }
        // The list says whether the log changed, so it's only fetched when there's something new.
        guard
            let file = try? await api.list("~/.hermes/hermsight")
                .first(where: { $0.name == "inbox.jsonl" })
        else { return }
        let mark = "\(file.size)|\(file.modified?.timeIntervalSince1970 ?? 0)"
        if mark == seenLog, !force { return }
        guard let text = try? await api.readText("~/.hermes/hermsight/inbox.jsonl") else { return }
        guard app.api === api else { return }
        bridgeSeen = true
        seenLog = mark
        let l = Array(InboxEvent.parseLog(text).suffix(200))
        if l != log {
            log = l
            rebuild()
            save()
        }
    }

    func refreshSoon() {
        soon?.cancel()
        soon = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled {
                await refresh()
                app.updateWidgets()
            }
        }
    }

    func addLocal(_ e: InboxEvent) {
        guard !local.contains(where: { $0.id == e.id }), !log.contains(where: { $0.id == e.id }) else { return }
        local = Array((local + [e]).suffix(60))
        rebuild()
        save()
        if app.isActive {
            app.banner = Banner(
                title: e.displayTitle, body: e.alertBody, icon: "bell.fill", chatID: nil, board: e.boardID)
        } else {
            Notifications.postUnlessTheComputerDoes(e)
        }
    }

    func opened(_ session: String) {
        let done = unread.filter { $0.sessionID == session }
        opened[session] = .now
        rebuild()
        Notifications.clear(session: session)
        reviewed(done)
    }

    func markRead(_ e: InboxEvent) {
        let was = isUnread(e)
        read.insert(e.id)
        rebuild()
        Notifications.clear(events: [e.id])
        reviewed(was ? [e] : [])
    }

    /// Puts a result back among the new ones, for something read once and not dealt with yet.
    func keepAsNew(_ e: InboxEvent) {
        read.remove(e.id)
        if let s = e.sessionID { opened[s] = nil }
        rebuild()
        save()
        app.updateWidgets()
        app.pro.rethink()
    }

    private func reviewed(_ e: [InboxEvent]) {
        save()
        app.updateWidgets()
        app.pro.rethink()
        guard !e.isEmpty else { return }
        for x in e { app.pro.award(.reviewed, x.id) }
        if unreadCount == 0,
            app.pro.state.ledger.filter({ $0.kind == .reviewed && Calendar.current.isDateInToday($0.at) }).count >= 3
        {
            app.pro.award(.clear, ProModel.day)
        }
    }

    func markAllRead() {
        for e in events { read.insert(e.id) }
        rebuild()
        Notifications.clearDelivered()
        save()
        app.updateWidgets()
    }

    private func save() {
        let ids = Set(events.map(\.id))
        let s = Saved(
            opened: opened, read: Array(read.intersection(ids)), started: started, log: log, local: local,
            bridge: bridgeSeen)
        Task { await DiskCache.shared.save(s, "inbox.json") }
    }
}
