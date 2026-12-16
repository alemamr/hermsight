import Foundation
import HermsightKit
import Observation

@Observable final class BoardsModel {
    nonisolated struct Pending: Codable, Sendable, Identifiable, Hashable {
        var id: String, title: String, icon: String, accent: String, chatID: String, createdAt: Date
    }

    nonisolated struct Cached: Codable, Sendable { var id: String, json: String, modified: Date?, edits: String? }

    private(set) var boards: [Board] = []
    private(set) var pending: [Pending] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var changes: [String: BoardChanges] = [:]
    private(set) var pinned: [String] = UserDefaults.standard.stringArray(forKey: "pinnedBoards") ?? []
    /// Jobs the reader said no to, or already made a board from, so they aren't offered again.
    private(set) var turnedDown: Set<String> = []
    @ObservationIgnored unowned var app: AppModel!
    @ObservationIgnored private var edits: [String: BoardEdits] = [:]
    @ObservationIgnored private var unsaved: Set<String> = []
    @ObservationIgnored private var modified: [String: Date] = [:]
    @ObservationIgnored private var seen: [String: String] = [:]
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var flushing = false

    /// Pinned first, then most recently updated.
    var visible: [Board] {
        boards.sorted {
            let a = pinned.firstIndex(of: $0.id) ?? .max
            let b = pinned.firstIndex(of: $1.id) ?? .max
            if a != b { return a < b }
            let x = $0.updatedAt ?? .distantPast
            let y = $1.updatedAt ?? .distantPast
            return x != y ? x > y : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    var waiting: [Pending] { pending.filter { p in !boards.contains { $0.id == p.id } } }
    func board(_ id: String) -> Board? { boards.first { $0.id == id } }
    func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    func restore() async {
        seen = await DiskCache.shared.load([String: String].self, "boards-seen.json") ?? [:]
        pending = await DiskCache.shared.load([Pending].self, "boards-pending.json") ?? []
        turnedDown = Set(await DiskCache.shared.load([String].self, "boards-turned-down.json") ?? [])
        unsaved = Set(await DiskCache.shared.load([String].self, "boards-unsaved.json") ?? [])
        for c in await DiskCache.shared.load([Cached].self, "boards.json") ?? [] {
            if let m = c.modified { modified[c.id] = m }
            if let e = c.edits.flatMap(BoardEdits.decode) { edits[c.id] = e }
            put(c.id, c.json)
        }
    }

    func clear() {
        boards = []
        pending = []
        edits = [:]
        unsaved = []
        modified = [:]
        seen = [:]
        changes = [:]
        error = nil
        turnedDown = []
    }

    private func put(_ id: String, _ json: String, fresh: Bool = false) {
        guard let raw = Board(id: id, json: json) else { return }
        if fresh {
            app.pro.boardUpdated(from: board(id).flatMap { Board(id: id, json: $0.raw) }, to: raw, edits: edits[id])
        }
        if let e = edits[id] {
            let p = e.pruned(against: raw)
            if p != e {
                edits[id] = p
                unsaved.insert(id)
            }
        }
        let shown = edits[id]?.apply(to: raw) ?? raw
        if let i = boards.firstIndex(where: { $0.id == id }) {
            if boards[i] != shown { boards[i] = shown }
        } else {
            boards.append(shown)
        }
        changes[id] = BoardChanges(from: seen[id].flatMap { Board(id: id, json: $0) }, to: raw)
    }

    func setDemo(_ json: [String: String]) {
        for (k, v) in json {
            put(k, v)
            seen[k] = v
            changes[k] = nil
        }
    }

    func refresh() async {
        guard let api = app.api, !refreshing else { return }
        refreshing = true
        isLoading = boards.isEmpty
        defer {
            refreshing = false
            isLoading = false
        }
        do {
            let files = try await api.list(BoardPrompts.directory)
                .filter { !$0.isDirectory && $0.name.hasSuffix(".json") }
            let editFiles = files.filter { $0.name.hasSuffix(".edits.json") }
            var ids: Set<String> = []
            var touched = false
            for f in files where !f.name.hasSuffix(".edits.json") {
                let id = String(f.name.dropLast(5))
                ids.insert(id)
                if edits[id] == nil, editFiles.contains(where: { $0.name == id + ".edits.json" }),
                    let t = try? await api.readText(BoardPrompts.directory + "/" + id + ".edits.json")
                {
                    edits[id] = BoardEdits.decode(t)
                }
                if let m = f.modified, modified[id] == m, board(id) != nil { continue }
                guard let text = try await api.readText(f.path) else { continue }
                guard app.api === api else { return }
                if Board(id: id, json: text) != nil {
                    put(id, text, fresh: true)
                    modified[id] = f.modified
                    touched = true
                }
            }
            guard app.api === api else { return }
            if boards.contains(where: { !ids.contains($0.id) }) {
                boards.removeAll { !ids.contains($0.id) }
                touched = true
            }
            let done = pending.filter { p in ids.contains(p.id) }
            for p in done { app.pro.award(.built, p.id) }
            if !done.isEmpty {
                pending.removeAll { p in ids.contains(p.id) }
                let v = pending
                await DiskCache.shared.save(v, "boards-pending.json")
            }
            error = nil
            let waiting = !unsaved.isEmpty
            await flushEdits()
            if touched || waiting {
                await persist()
                app.updateWidgets()
            }
        } catch { if !error.isCancellation { self.error = boards.isEmpty ? error.friendly : nil } }
    }

    func refreshSoon() {
        soon?.cancel()
        soon = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await refresh() }
        }
    }

    private func persist() async {
        let c = boards.map {
            Cached(id: $0.id, json: $0.raw, modified: modified[$0.id], edits: edits[$0.id]?.encoded())
        }
        await DiskCache.shared.save(c, "boards.json")
        await DiskCache.shared.save(Array(unsaved), "boards-unsaved.json")
    }

    func markSeen(_ id: String) {
        guard let b = board(id), seen[id] != b.raw else { return }
        seen[id] = b.raw
        let s = seen
        Task { await DiskCache.shared.save(s, "boards-seen.json") }
    }

    func clearChanges(_ id: String) { changes[id] = nil }

    func togglePin(_ id: String) {
        if let i = pinned.firstIndex(of: id) { pinned.remove(at: i) } else { pinned.append(id) }
        UserDefaults.standard.set(pinned, forKey: "pinnedBoards")
        app.updateWidgets()
    }

    // MARK: Editing

    func edit(_ board: String, widget: String, item: String, field: String, value: JSONValue) {
        if field == "done" {
            if value.bool == true { app.pro.award(.checked, "\(board)|\(widget)|\(item)|\(ProModel.day)") }
        } else {
            app.pro.award(.moved, "\(board)|\(widget)|\(item)|\(value.display)")
        }
        edits[board, default: BoardEdits()].set(widget, item, field, value)
        unsaved.insert(board)
        if let b = self.board(board), let raw = Board(id: board, json: b.raw),
            let i = boards.firstIndex(where: { $0.id == board })
        {
            boards[i] = edits[board]!.apply(to: raw)
        }
        Task {
            await persist()
            await flushEdits()
        }
    }

    private func flushEdits() async {
        guard let api = app.api, !flushing else { return }
        flushing = true
        defer { flushing = false }
        // One write at a time: two under way could land in the wrong order and lose the newer change.
        while let id = unsaved.first {
            guard let e = edits[id] else {
                unsaved.remove(id)
                continue
            }
            do { try await api.writeText(BoardPrompts.directory + "/\(id).edits.json", e.encoded()) } catch { return }
            guard app.api === api else { return }
            if edits[id] == e { unsaved.remove(id) }
        }
    }

    // MARK: Creating

    func create(title: String, about: String, template: BoardPrompts.Template?, schedule: String) async throws -> String
    {
        var id = BoardPrompts.slug(title)
        if board(id) != nil || pending.contains(where: { $0.id == id }) {
            id += "-" + UUID().uuidString.prefix(4).lowercased()
        }
        if app.isDemo {
            app.toast("Connect your Hermes to create real dashboards")
            return id
        }
        guard let api = app.api else { throw HermesError.closed }
        try await api.makeDirectory("~/.hermes/hermsight")
        try await api.makeDirectory(BoardPrompts.directory)
        if !schedule.isEmpty {
            try await api.createCron(
                name: "Board: \(title)", prompt: BoardPrompts.refresh(id: id, title: title, about: about),
                schedule: schedule)
        }
        let chat = app.newChat(
            draft: BoardPrompts.create(id: id, title: title, about: about, template: template), send: true, open: false)
        chat.titleOverride = "Dashboard: \(title)"
        pending.append(
            .init(
                id: id, title: title, icon: template?.icon ?? "sparkles", accent: template?.accent ?? "indigo",
                chatID: chat.id, createdAt: .now))
        let v = pending
        await DiskCache.shared.save(v, "boards-pending.json")
        app.automations.refreshSoon()
        return id
    }

    // MARK: Boards offered for scheduled jobs

    /// Scheduled jobs that report again and again and have no board yet.
    var ideas: [BoardIdeas.Idea] { BoardIdeas.ideas(jobs: app.automations.jobs, dismissed: turnedDown) }

    func turnDown(_ idea: BoardIdeas.Idea) {
        turnedDown.insert(idea.id)
        let v = Array(turnedDown)
        Task { await DiskCache.shared.save(v, "boards-turned-down.json") }
    }

    /// Has Hermes build a board from what the job has reported, and keeps it current on `schedule`.
    func create(from idea: BoardIdeas.Idea, title: String, schedule: String) async throws {
        var id = BoardPrompts.slug(title)
        if board(id) != nil || pending.contains(where: { $0.id == id }) {
            id += "-" + UUID().uuidString.prefix(4).lowercased()
        }
        if app.isDemo {
            app.toast("Connect your Hermes to create real dashboards")
            return
        }
        guard let api = app.api else { throw HermesError.closed }
        try await api.makeDirectory("~/.hermes/hermsight")
        try await api.makeDirectory(BoardPrompts.directory)
        if !schedule.isEmpty {
            try await api.createCron(
                name: "Board: \(title)", prompt: BoardIdeas.refresh(id: id, title: title, job: idea.job),
                schedule: schedule)
        }
        let chat = app.newChat(draft: BoardIdeas.create(id: id, title: title, job: idea.job), send: true, open: false)
        chat.titleOverride = "Dashboard: \(title)"
        pending.append(
            .init(id: id, title: title, icon: idea.icon, accent: idea.accent, chatID: chat.id, createdAt: .now))
        let v = pending
        await DiskCache.shared.save(v, "boards-pending.json")
        turnDown(idea)
        app.automations.refreshSoon()
    }

    func dismissPending(_ id: String) {
        pending.removeAll { $0.id == id }
        let v = pending
        Task { await DiskCache.shared.save(v, "boards-pending.json") }
    }

    func jobs(for id: String) -> [CronJob] {
        // However the path is written: Hermes may have spelled the home folder out.
        app.automations.jobs.filter { $0.prompt.contains("/boards/\(id).json") }
    }

    func refreshNow(_ b: Board) async {
        if let j = jobs(for: b.id).first {
            await app.automations.run(j)
        } else {
            app.newChat(
                draft: BoardPrompts.refresh(id: b.id, title: b.title, about: b.summary), send: true, open: false)
            app.toast("Asked Hermes to update it")
        }
    }

    func delete(_ b: Board) async throws {
        if let api = app.api {
            for j in jobs(for: b.id) {
                do { try await api.deleteCron(j.id) } catch HermesError.http(404, _) {}
            }
            try await api.deleteFile(BoardPrompts.directory + "/\(b.id).json")
            if edits[b.id] != nil { try? await api.deleteFile(BoardPrompts.directory + "/\(b.id).edits.json") }
        }
        boards.removeAll { $0.id == b.id }
        app.pro.boardRemoved(b.id)
        edits[b.id] = nil
        seen[b.id] = nil
        modified[b.id] = nil
        unsaved.remove(b.id)
        await persist()
        app.automations.refreshSoon()
        app.updateWidgets()
    }
}
