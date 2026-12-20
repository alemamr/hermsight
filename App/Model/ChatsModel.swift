import Foundation
import HermsightKit
import Observation

@Observable final class ChatsModel {
    /// The person's own chats. A scheduled job's runs are kept apart: what they found is a result of that job.
    private(set) var rows: [SessionRow] = [] { didSet { if rows != oldValue { app?.inbox.rebuild() } } }
    private(set) var runs: [SessionRow] = [] { didSet { if runs != oldValue { app?.inbox.rebuild() } } }
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var hasMore = true
    /// When Hermes's live list was last fetched since the app came online or back to the screen. Without it, what
    /// the app last heard may be from before it went away, and no chat is called working on that alone.
    private(set) var confirmedAt: Date?
    func unconfirm() { confirmedAt = nil }

    /// What a chat in the list is doing, by the one rule every screen uses.
    func state(_ r: SessionRow, now: Date = .now) -> WorkState {
        WorkState.of(
            listed: r.isActive, confirmed: confirmedAt != nil, transcript: app.openStore(r.id)?.transcript, now: now)
    }
    @ObservationIgnored weak var app: AppModel!
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var limit = 60

    var pinned: [SessionRow] { rows.filter(\.pinned) }
    var recent: [SessionRow] { rows.filter { !$0.pinned } }

    func row(for id: String) -> SessionRow? { rows.first { $0.id == id } }
    func restore() async {
        if rows.isEmpty { split(await DiskCache.shared.load([SessionRow].self, "sessions.json") ?? []) }
    }

    func clear() {
        rows = []
        runs = []
        error = nil
        hasMore = true
        limit = 60
    }

    func set(_ r: [SessionRow]) { split(r) }

    private func split(_ r: [SessionRow]) {
        let mine = r.filter { !$0.isScheduledRun }
        let theirs = r.filter(\.isScheduledRun)
        if mine != rows { rows = mine }
        if theirs != runs { runs = theirs }
    }

    func refresh() async {
        guard let api = app.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var r = try await api.sessions(limit: min(limit, 100))
            // Hermes hands out a hundred at a time, and the list can shift between pages.
            while r.count < limit, r.count >= 100, r.count % 100 == 0 {
                let page = try await api.sessions(limit: min(limit - r.count, 100), offset: r.count)
                let known = Set(r.map(\.id))
                r += page.filter { !known.contains($0.id) }
                if page.count < 100 { break }
            }
            // The list's own "active" flag only means recently used. The live list knows what is really running.
            let reply = try? await app.socket?.call("session.list", ["scope": "live", "limit": 100])
            let live = reply?["sessions"].array ?? []
            let running = Set(live.filter { $0["running"].bool == true }.compactMap { $0["id"].string })
            guard app.api === api else { return }
            for i in r.indices { r[i].isActive = running.contains(r[i].id) }
            confirmedAt = reply != nil && app.connection == .online ? .now : nil
            if confirmedAt != nil { RunActivity.shared.settle(app) }
            for v in live
            where running.contains(v["id"].string ?? "") && !r.contains(where: { $0.id == v["id"].string }) {
                if let x = SessionRow(v) { r.insert(x, at: 0) }
            }
            let changed = r.filter({ !$0.isScheduledRun }) != rows || r.filter(\.isScheduledRun) != runs
            if changed { split(r) }
            hasMore = r.count >= limit
            app.followRunning()
            error = nil
            if changed { await DiskCache.shared.save(r, "sessions.json") }
        } catch { if !error.isCancellation { self.error = error.friendly } }
    }

    func loadMore() async {
        guard hasMore, !isLoading else { return }
        limit += 40
        await refresh()
        if error != nil { limit -= 40 }
    }

    /// Several changes often arrive together; one reload covers them.
    func refreshSoon() {
        soon?.cancel()
        soon = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { await refresh() }
        }
    }

    private func change(_ id: String, _ local: (inout SessionRow) -> Void, _ remote: [String: JSONValue]) async {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let before = rows
        local(&rows[i])
        guard let api = app.api else { return }
        do { try await api.updateSession(id, remote) } catch {
            rows = before
            app.toast(error.friendly)
        }
    }

    func pin(_ r: SessionRow) async { await change(r.id, { $0.pinned.toggle() }, ["pinned": .bool(!r.pinned)]) }
    func rename(_ id: String, _ title: String) async {
        await change(id, { $0.title = title }, ["title": .string(title)])
    }

    func archive(_ r: SessionRow) async {
        let before = rows
        rows.removeAll { $0.id == r.id }
        guard let api = app.api else { return }
        do {
            try await api.updateSession(r.id, ["archived": true])
            app.toast("Archived") { [weak self] in Task { await self?.unarchive(r.id) } }
        } catch {
            rows = before
            app.toast(error.friendly)
        }
    }

    private func unarchive(_ id: String) async {
        guard let api = app.api else { return }
        await app.attempt { try await api.updateSession(id, ["archived": false]) }
        await refresh()
    }

    func delete(_ r: SessionRow) async {
        let before = rows
        rows.removeAll { $0.id == r.id }
        guard let api = app.api else { return }
        do { try await api.deleteSession(r.id) } catch {
            rows = before
            app.toast(error.friendly)
        }
    }
}
