import Foundation
import HermsightKit
import Observation

@Observable final class BoardsModel {
    /// A board Hermes has been asked for and has not saved yet.
    nonisolated struct Pending: Codable, Sendable, Identifiable, Hashable {
        var id: String, title: String, icon: String, accent: String, chatID: String, createdAt: Date
        /// What Hermes was asked, so the same thing can be asked again.
        var prompt: String?
        /// The chat as Hermes knows it, so it can be found again after the app has been closed.
        var sessionID: String?
        /// Asked for in a chat, so Hermes picks the file name. Any board that wasn't there when it was asked is it.
        var fromChat: Bool?
        var boardsBefore: [String]?

        func isDone(with ids: Set<String>, others: Set<String>) -> Bool {
            if ids.contains(id) { return true }
            guard fromChat == true else { return false }
            return !ids.subtracting(boardsBefore ?? []).subtracting(others).isEmpty
        }
    }

    /// One tile on the Boards screen. A board being built and the same board once saved are different tiles with
    /// different ids. They once shared the board's id, and the screen went on drawing "building" over a board
    /// that was long finished, until the app was closed and opened again.
    enum Tile: Identifiable {
        case building(Pending)
        case board(Board)
        var id: String {
            switch self {
            case .building(let p): "building:" + p.id
            case .board(let b): "board:" + b.id
            }
        }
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
    /// Builds whose folder has been looked at since Hermes stopped. Only then is "nothing was saved" a fact.
    private(set) var checked: Set<String> = []
    /// Builds acted out for the sample data, so every state can be seen and tested without a computer.
    private(set) var staged: [String: BoardBuild.Facts] = [:]
    @ObservationIgnored unowned var app: AppModel!
    @ObservationIgnored private var edits: [String: BoardEdits] = [:]
    @ObservationIgnored private var unsaved: Set<String> = []
    @ObservationIgnored private var modified: [String: Date] = [:]
    @ObservationIgnored private var seen: [String: String] = [:]
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var listedAt: Date?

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
    /// Everything the Boards screen shows, in order: what is being built, then what is there.
    var tiles: [Tile] { waiting.map(Tile.building) + visible.map(Tile.board) }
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
        checked = []
        staged = [:]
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
            let others = Set(pending.map(\.id))
            let done = pending.filter { p in p.isDone(with: ids, others: others) }
            for p in done { app.pro.award(.built, p.id) }
            let named = noteSessions()
            if !done.isEmpty || named {
                let finished = Set(done.map(\.id))
                pending.removeAll { p in finished.contains(p.id) }
                checked.formIntersection(pending.map(\.id))
                let v = pending
                await DiskCache.shared.save(v, "boards-pending.json")
            }
            listedAt = .now
            error = nil
            let waiting = !unsaved.isEmpty
            await flushEdits()
            if touched || waiting {
                await persist()
                app.updateWidgets()
            }
        } catch { if !error.isCancellation { self.error = boards.isEmpty ? error.friendly : nil } }
    }

    /// Keeps hold of the chat each build runs in, and catches up with any the app has not looked at since it
    /// opened. Without this a build that failed while the app was closed has nothing to go on.
    private func noteSessions() -> Bool {
        var changed = false
        for i in pending.indices where staged[pending[i].id] == nil {
            if pending[i].sessionID == nil, let sid = app.openStore(pending[i].chatID)?.sessionID {
                pending[i].sessionID = sid
                changed = true
            }
            if let sid = pending[i].sessionID {
                let c = app.chat(sid)
                if !c.hasLoaded { c.open() }
            }
        }
        return changed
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
        let id = freshID(title)
        try await begin(
            id: id, title: title, icon: template?.icon ?? "sparkles", accent: template?.accent ?? "indigo",
            ask: BoardPrompts.create(id: id, title: title, about: about, template: template),
            keepCurrent: BoardPrompts.refresh(id: id, title: title, about: about), schedule: schedule)
        return id
    }

    private func freshID(_ title: String) -> String {
        let id = BoardPrompts.slug(title)
        if board(id) != nil || pending.contains(where: { $0.id == id }) {
            return id + "-" + UUID().uuidString.prefix(4).lowercased()
        }
        return id
    }

    /// Asks Hermes for the board and puts a tile up for it at once. False when nothing was asked.
    @discardableResult
    private func begin(
        id: String, title: String, icon: String, accent: String, ask: String, keepCurrent: String, schedule: String
    ) async throws -> Bool {
        if app.isDemo {
            #if DEBUG
                if Self.stagesBuilds {
                    stage(.init(id: id, title: title, icon: icon, accent: accent, chatID: "demo-live", createdAt: .now))
                    return true
                }
            #endif
            app.toast("Connect your Hermes to create real dashboards")
            return false
        }
        guard let api = app.api else { throw HermesError.closed }
        try await api.makeDirectory("~/.hermes/hermsight")
        try await api.makeDirectory(BoardPrompts.directory)
        if !schedule.isEmpty {
            try await api.createCron(name: "Board: \(title)", prompt: keepCurrent, schedule: schedule)
        }
        let chat = app.newChat(draft: ask, send: true, open: false)
        chat.titleOverride = "Dashboard: \(title)"
        pending.append(
            .init(id: id, title: title, icon: icon, accent: accent, chatID: chat.id, createdAt: .now, prompt: ask))
        await savePending()
        app.automations.refreshSoon()
        return true
    }

    /// A board asked for in a chat gets a tile here too, while Hermes makes it.
    func noticeAsk(_ text: String, in chat: ChatStore) {
        guard !app.isDemo, BoardPrompts.asksForBoard(text),
            !pending.contains(where: { $0.fromChat == true && $0.chatID == chat.id })
        else { return }
        var p = Pending(
            id: "chat-" + UUID().uuidString.prefix(8).lowercased(), title: "New board", icon: "square.grid.2x2.fill",
            accent: "blue", chatID: chat.id, createdAt: .now, prompt: text)
        p.sessionID = chat.sessionID
        p.fromChat = true
        p.boardsBefore = boards.map(\.id)
        pending.insert(p, at: 0)
        Task { await savePending() }
    }

    private func savePending() async {
        let v = pending
        await DiskCache.shared.save(v, "boards-pending.json")
    }

    // MARK: A board being built

    /// The chat a build runs in.
    func chat(for p: Pending) -> ChatStore { app.chat(p.sessionID ?? p.chatID) }

    /// What is known right now about a build.
    func facts(_ p: Pending) -> BoardBuild.Facts {
        if let f = staged[p.id] { return f }
        let c = chat(for: p)
        let t = c.transcript
        var reply: String?
        for item in t.items.reversed() {
            if case .assistant(let text, let streaming) = item.content {
                if !streaming, !text.isEmpty { reply = text }
                break
            }
            if case .user = item.content { break }
        }
        return .init(
            started: p.createdAt, running: t.isRunning || t.agents.contains(where: \.isActive),
            asking: !t.prompts.isEmpty, doing: t.live?.text, reply: reply, checked: checked.contains(p.id),
            online: app.connection == .online, known: c.sessionID == nil || c.hasLoaded || t.isRunning,
            silentFor: t.silentFor())
    }

    /// Looks in the boards folder once Hermes has stopped. If the board is there the tile becomes the board; if
    /// not, that is now known and can be said.
    func settle(_ id: String) async {
        guard staged[id] == nil else { return }
        let asked = Date.now
        for _ in 0..<20 where refreshing { try? await Task.sleep(for: .milliseconds(250)) }
        await refresh()
        if let l = listedAt, l >= asked, pending.contains(where: { $0.id == id }) { checked.insert(id) }
    }

    /// Asks for the same board again, in a new chat. A run that is still going is stopped first.
    func retry(_ p: Pending) async {
        guard let i = pending.firstIndex(where: { $0.id == p.id }) else { return }
        #if DEBUG
            if staged[p.id] != nil {
                pending[i].createdAt = .now
                // The second try works, so the way out of a failure can be seen through to its end.
                stage(pending[i], outcome: "")
                return
            }
        #endif
        let old = chat(for: p)
        if old.transcript.isRunning { await old.stop() }
        let ask = p.prompt ?? BoardPrompts.create(id: p.id, title: p.title, about: p.title, template: nil)
        let chat = app.newChat(draft: ask, send: true, open: false)
        chat.titleOverride = "Dashboard: \(p.title)"
        // Sent again in a new chat, a request typed in a chat would be noticed a second time.
        pending.removeAll { $0.id != p.id && $0.fromChat == true && $0.chatID == chat.id }
        guard let i = pending.firstIndex(where: { $0.id == p.id }) else { return }
        pending[i].chatID = chat.id
        pending[i].sessionID = nil
        pending[i].prompt = ask
        if p.fromChat == true { pending[i].boardsBefore = boards.map(\.id) }
        pending[i].createdAt = .now
        checked.remove(p.id)
        await savePending()
    }

    /// Asks Hermes, in the chat that already knows the task, what went wrong and to save the board if it can.
    func askWhy(_ p: Pending) async {
        guard let i = pending.firstIndex(where: { $0.id == p.id }), staged[p.id] == nil else { return }
        chat(for: p).send(text: BoardBuild.askWhy(id: p.fromChat == true ? nil : p.id))
        pending[i].createdAt = .now
        checked.remove(p.id)
        await savePending()
    }

    /// Gives up on a build: stops the run if it is still going and takes away the automation made for the board,
    /// so it does not turn up on its own later.
    func remove(_ p: Pending) async {
        if staged[p.id] == nil {
            let c = chat(for: p)
            if c.transcript.isRunning { await c.stop() }
            if let api = app.api {
                for j in jobs(for: p.id) { _ = try? await api.deleteCron(j.id) }
            }
        }
        staged[p.id] = nil
        checked.remove(p.id)
        pending.removeAll { $0.id == p.id }
        await savePending()
        app.automations.refreshSoon()
    }

    #if DEBUG
        /// With this set, the sample data acts out a build: three seconds of work, then a board. A title with
        /// "fail" in it ends with nothing saved, "slow" is still going after a quarter of an hour, "lost" was
        /// never answered and "question" stops to ask.
        static let stagesBuilds = ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_BUILDS"] != nil

        private func stage(_ p: Pending, outcome: String? = nil) {
            if !pending.contains(where: { $0.id == p.id }) { pending.append(p) }
            let id = p.id
            let how = outcome ?? p.title.lowercased()
            staged[id] = .init(started: .now, running: true, doing: "Gathering what it needs")
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard pending.contains(where: { $0.id == id }) else { return }
                let long = Date.now.addingTimeInterval(-15 * 60)
                if how.contains("fail") {
                    staged[id] = .init(
                        started: p.createdAt, reply: "I could not reach the site, so I did not save a board.",
                        checked: true)
                } else if how.contains("slow") {
                    staged[id] = .init(started: long, running: true, doing: "Reading a long page")
                } else if how.contains("lost") {
                    staged[id] = .init(started: long)
                } else if how.contains("question") {
                    staged[id] = .init(started: p.createdAt, running: true, asking: true)
                } else {
                    let json =
                        #"{"version":1,"title":"\#(p.title)","icon":"\#(p.icon)","accent":"\#(p.accent)","#
                        + #""summary":"Built just now.","widgets":[{"id":"n","type":"stats","title":"Now","items":"#
                        + #"[{"label":"Found","value":"3"}]}]}"#
                    put(id, json)
                    pending.removeAll { $0.id == id }
                    staged[id] = nil
                }
            }
        }
    #endif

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
        let id = freshID(title)
        let asked = try await begin(
            id: id, title: title, icon: idea.icon, accent: idea.accent,
            ask: BoardIdeas.create(id: id, title: title, job: idea.job),
            keepCurrent: BoardIdeas.refresh(id: id, title: title, job: idea.job), schedule: schedule)
        if asked, !app.isDemo { turnDown(idea) }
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
