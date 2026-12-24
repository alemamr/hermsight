import Foundation
import HermsightKit
import Observation

nonisolated struct Attachment: Identifiable, Hashable, Codable, Sendable {
    var id = UUID()
    var name: String, mime: String, file: String  // file name inside the outbox folder
    var remotePath: String?, remoteRef: String?
    var isImage: Bool { mime.hasPrefix("image/") }
    var url: URL { DiskCache.url("outbox-" + file) }
}

nonisolated struct OutboxItem: Identifiable, Codable, Sendable, Hashable {
    var id: String, storeID: String, text: String, attachments: [Attachment], model: String?, provider: String?,
        createdAt: Date
}

enum ChatRow: Identifiable, Hashable {
    case item(ChatItem)
    /// Steps and thoughts between two things that were said.
    case work(id: String, [ChatItem])
    var id: String {
        switch self {
        case .item(let i): i.id
        case .work(let id, _): id
        }
    }
}

/// State of one conversation. Events are applied in small batches so fast streams don't redraw the screen per token.
@Observable final class ChatStore: Identifiable {
    let id: String  // stable key used by navigation and the outbox
    private(set) var sessionID: String?
    private(set) var transcript = Transcript()
    private(set) var rows: [ChatRow] = []
    @ObservationIgnored private var decisions: [Decision] = []
    /// How long each finished turn took, under the id of the reply that ended it.
    private(set) var worked: [String: Double] = [:]
    /// Steps that failed in the turn each reply closes, so a "Done" over a failure says what didn't work.
    private(set) var failed: [String: [WorkKind]] = [:]
    /// The steps of the turn being watched, or just watched. These stay open.
    private(set) var latestWork: Set<String> = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    /// A chat this phone can read but not write to, such as one owned by a messaging platform.
    private(set) var isReadOnly = false
    private(set) var hasEarlier = false
    /// An earlier page is on its way from the computer.
    private(set) var loadingEarlier = false
    var processes: [ProcessRow] = []
    var context: ContextUse?
    /// Whether the model's reasoning is sent along. Known once Hermes has been asked.
    var showsThinking: Bool?
    var approvals = ""
    var draft = "" { didSet { if draft != oldValue { saveDraftSoon() } } }
    var attachments: [Attachment] = []
    var model: ModelChoice?
    var titleOverride: String?

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var buffer: [GatewayEvent] = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private(set) var attached = false
    /// When Hermes last sent this chat anything. A chat that should be busy and hears nothing is asked again.
    @ObservationIgnored private var heard = Date.now
    @ObservationIgnored private var markdown: [String: (String, StreamingMarkdown)] = [:]
    @ObservationIgnored private(set) var lastUsed = Date.now
    @ObservationIgnored private var loadedOnce = false
    @ObservationIgnored private var rebuilds = 0
    @ObservationIgnored private var refusals = 0
    @ObservationIgnored private var closed = false
    /// How much of the chat is laid out, in characters and in items. "Show earlier messages" raises both.
    /// Pages of the stored chat older than the latest one, oldest first, and where the next one starts.
    @ObservationIgnored private var older: [JSONValue] = []
    @ObservationIgnored private var olderCursor: String?
    @ObservationIgnored private var budget = 24_000
    @ObservationIgnored private var most = 120
    @ObservationIgnored private var delivering = false
    @ObservationIgnored private var tried: Set<String> = []

    init(id: String, sessionID: String?, app: AppModel) {
        self.id = id
        self.sessionID = sessionID
        self.app = app
        Task { [weak self] in
            if let d = await DiskCache.shared.load(String.self, "draft-\(id).json"), let self, self.draft.isEmpty {
                self.draft = d
            }
            if let snap = await DiskCache.shared.load(JSONValue.self, "chat-\(id).json"), let self, !self.loadedOnce {
                await self.rebuild(snap, unlessLoaded: true)
            }
            if let kept = await DiskCache.shared.load([Decision].self, "decisions-\(id).json"), let self {
                self.note(kept)
            }
            if let self { self.restoreOutbox() }
        }
    }

    var title: String {
        if let t = titleOverride, !t.isEmpty { return t }
        if !transcript.title.isEmpty { return SessionRow.clean(transcript.title) }
        return app.chats.row(for: sessionID ?? id)?.title ?? "New chat"
    }

    var isNew: Bool { sessionID == nil }
    /// Hermes has answered for this chat at least once, so an empty one really is empty.
    var hasLoaded: Bool { loadedOnce }

    // MARK: Loading

    func open() {
        lastUsed = .now
        guard opening == nil else { return }
        opening = Task {
            await load()
            opening = nil
        }
    }

    private func load() async {
        if app.isDemo { return await DemoData.late(self) }
        guard let sid = sessionID else { return }
        guard let socket = app.socket, app.connection == .online else { return }
        if attached, !transcript.needsReplay { return }
        isLoading = rows.isEmpty
        loadError = nil
        defer { isLoading = false }
        do {
            if loadedOnce, transcript.lastSeq > 0 {
                let light = try await socket.call(
                    "session.resume", ["session_id": .string(sid), "omit_messages": true])
                let r = try await socket.call(
                    "session.events.since",
                    [
                        "session_id": .string(sid),
                        "last_sequence": .number(Double(transcript.lastSeq)), "replay_epoch": .string(transcript.epoch),
                    ])
                var trusted = false
                if r["snapshot_required"].bool != true, r["truncated"].bool != true {
                    mutate { t in
                        for e in r["events"].array ?? [] { if let e = GatewayEvent(e) { t.replay(e) } }
                        t.replayed(
                            upTo: r["last_sequence"].int ?? t.lastSeq, epoch: r["replay_epoch"].string ?? t.epoch)
                        for q in r["open_requests"].array ?? [] {
                            if let i = q["id"].string, let m = q["method"].string {
                                t.add(PendingPrompt(request: .init(id: i, method: m, params: q["params"])))
                            }
                        }
                        // Events only cover what happened; this says what is still waiting, and whether the
                        // two agree on the chat being busy. If they don't, everything is read again below.
                        trusted = t.refresh(
                            from: light, openRequests: (r["open_requests"].array ?? []).compactMap { $0["id"].string })
                    }
                }
                if trusted {
                    attached = true
                    isReadOnly = false
                    refusals = 0
                    heard = .now
                    await settleDoubt()
                    await syncHelpers()
                    await askDecisions()
                    return
                }
            }
            let fresh = try await socket.call(
                "session.resume", ["session_id": .string(sid), "display_projection": true], timeout: 60)
            let snap = await withStoredHistory(fresh, sid)
            await apply(snapshot: snap)
            heard = .now
            isReadOnly = false
            refusals = 0
            // Opening mid-reply: fetch the part of the answer that streamed before we joined.
            if transcript.isRunning, let end = snap["last_sequence"].int, end > 0 {
                let r = try? await socket.call(
                    "session.events.since",
                    [
                        "session_id": .string(sid),
                        "last_sequence": .number(Double(max(0, end - 400))), "replay_epoch": snap["replay_epoch"],
                    ])
                if let r, r["snapshot_required"].bool != true {
                    mutate { $0.replayTurn((r["events"].array ?? []).compactMap(GatewayEvent.init)) }
                }
            }
            await settleDoubt()
            await syncHelpers()
            await askDecisions()
        } catch let e as HermesError {
            // A chat that worked a moment ago is more likely busy than closed to us.
            if case .rpc = e, loadedOnce, !isReadOnly, refusals < 3 {
                refusals += 1
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if !closed { open() }
                }
                return
            }
            // Hermes refused to let this client join. Its saved messages can still be read.
            if case .rpc = e, let api = app.api,
                let v = try? await api.call(
                    "GET", "/api/sessions/\(sid)/messages",
                    query: Self.storedQuery)
            {
                if older.isEmpty { olderCursor = Self.cursor(v) }
                await rebuild(
                    [
                        "display_messages": .array(older + (v["messages"].array ?? [])),
                        "info": ["title": .string(title)],
                    ],
                    unlessLoaded: false)
                loadedOnce = true
                isReadOnly = true
                attached = true
            } else {
                // A lost connection isn't this chat's fault: it waits for the connection and opens then.
                loadError = rows.isEmpty && !e.isRetryable ? e.friendly : nil
            }
        } catch {
            let lost = (error as? HermesError)?.isRetryable ?? (error is URLError)
            if !error.isCancellation { loadError = rows.isEmpty && !lost ? error.friendly : nil }
        }
    }

    static let storedQuery = [
        "limit": "300", "order": "latest", "inline_images": "false", "include_compacted": "true",
    ]

    /// A snapshot holds only what Hermes still keeps in mind. After it summarizes its notes, which a small model
    /// does often and in the middle of a turn, that can be next to nothing, while everything that was said and
    /// done is still stored. This puts the stored rows in front, as the desktop app shows them.
    private func withStoredHistory(_ snap: JSONValue, _ sid: String) async -> JSONValue {
        let live = snap["display_messages"].array ?? snap["messages"].array ?? []
        guard live.count < 300, let api = app.api,
            let v = try? await api.call("GET", "/api/sessions/\(sid)/messages", query: Self.storedQuery),
            let stored = v["messages"].array, stored.count > live.count, case .object(var all) = snap
        else { return snap }
        // Pages already fetched stay in front, so checking with Hermes again doesn't throw them away.
        if older.isEmpty { olderCursor = Self.cursor(v) }
        let merged = Transcript.merged(stored: stored, live: live, hasEarlier: Self.cursor(v) != nil)
        all["display_messages"] = .array(older + merged)
        return .object(all)
    }

    /// Where the page before this one starts, when there is one.
    private static func cursor(_ page: JSONValue) -> String? {
        page["pagination"]["has_more"].bool == true ? page["pagination"]["next_cursor"].string : nil
    }

    /// The page of the stored chat before the oldest one this phone holds.
    private func fetchEarlier() async {
        guard !loadingEarlier, let cursor = olderCursor, let sid = sessionID, let api = app.api else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        var query = Self.storedQuery
        query["before_cursor"] = cursor
        let v: JSONValue
        do {
            v = try await api.call("GET", "/api/sessions/\(sid)/messages", query: query)
        } catch HermesError.http(400, _) {
            // Hermes no longer knows this place in the chat. The next check with it starts the pages afresh,
            // and until then the button would do nothing.
            older = []
            olderCursor = nil
            return regroup()
        } catch {
            return
        }
        guard let page = v["messages"].array, !closed else { return }
        olderCursor = Self.cursor(v)
        older = page + older
        let before = transcript.items.count
        mutate { $0.prepend(page) }
        // A page of nothing but Hermes's own notes adds no rows; the button must still change.
        if transcript.items.count == before { regroup() }
    }

    /// Asks Hermes which helpers this chat has. A phone that opened the chat after they started was never told.
    func syncHelpers() async {
        guard !app.isDemo, !closed, let sid = sessionID, let socket = app.socket, app.connection == .online else {
            return
        }
        guard let v = try? await socket.call("subagent.list", ["session_id": .string(sid)], timeout: 10),
            let rows = v["subagents"].array
        else { return }
        if rows.isEmpty, !transcript.agents.contains(where: \.isActive) { return }
        mutate { $0.join(rows) }
    }

    /// Every few seconds while this chat is on screen. Nothing here trusts that the connection told us everything.
    func tick() async {
        guard !app.isDemo, !closed, sessionID != nil, app.connection == .online, opening == nil else { return }
        let busy = transcript.isRunning || transcript.agents.contains(where: \.isActive)
        if busy { await syncHelpers() }
        if Date.now.timeIntervalSince(heard) > (busy ? 20 : 45) { await resync() }
    }

    /// Checks with Hermes again, whatever this phone believes: what is waiting, what was missed, who is working.
    func resync() async {
        guard !app.isDemo, !closed, sessionID != nil, opening == nil else { return }
        attached = false
        heard = .now
        open()
        await opening?.value
    }

    /// Long conversations are parsed away from the main thread; events that arrive meanwhile wait their turn.
    private func rebuild(_ snap: JSONValue, unlessLoaded: Bool) async {
        rebuilds += 1
        let built = await Self.build(transcript, snap)
        rebuilds -= 1
        defer { if !buffer.isEmpty { flush() } }
        if closed || (unlessLoaded && loadedOnce) { return }
        mutate { t in
            let late = t.items.filter { i in
                if case .user(_, _, let d) = i.content { return d != .sent && !built.items.contains { $0.id == i.id } }
                return false
            }
            t = built
            for i in late {
                if case .user(let text, let a, let d) = i.content {
                    t.addLocal(id: i.id, text: text, attachments: a, date: i.date ?? .now)
                    t.setDelivery(i.id, d)
                }
            }
        }
    }

    @concurrent nonisolated private static func build(_ base: Transcript, _ snap: JSONValue) async -> Transcript {
        var t = base
        t.load(snap)
        return t
    }

    func showEarlier() {
        // Everything this phone holds is on screen: the rest is still on the computer.
        let held = transcript.items.count
        if ChatScroll.shown(weights: transcript.items.map(\.weight), budget: budget, most: most) >= held,
            olderCursor != nil
        {
            Task {
                await fetchEarlier()
                if transcript.items.count > held { showEarlier() }
            }
            return
        }
        budget += 40_000
        most += 120
        regroup()
    }

    // MARK: What was approved

    /// Kept with the chat at once, so an approval never just vanishes: it stays as a line saying what was decided.
    func note(_ new: [Decision]) {
        let all = Decision.merged(decisions, new)
        guard all != decisions else { return }
        decisions = all
        regroup()
        let name = "decisions-\(id).json"
        Task { await DiskCache.shared.save(all, name) }
    }

    /// What the computer kept, which has the answers given from the Lock Screen and on other devices too.
    func askDecisions() async {
        guard !app.isDemo, !closed, let sid = sessionID, let socket = app.socket, app.connection == .online,
            let v = try? await socket.call(
                "plugin.hermsight-push.decisions", ["session_id": .string(sid)], timeout: 10)
        else { return }
        note((v["decisions"].array ?? []).compactMap(Decision.init))
    }

    private func regroup() {
        let items = Decision.weave(transcript.items, decisions)
        let shown = ChatScroll.shown(weights: items.map(\.weight), budget: budget, most: most)
        hasEarlier = items.count > shown || olderCursor != nil
        rows = Self.group(Array(items.suffix(shown)))
        worked = Timing.worked(items, running: transcript.isRunning)
        let f = Timing.failures(items)
        if f != failed { failed = f }
        latestWork = Timing.latestWork(items)
    }

    private func apply(snapshot: JSONValue) async {
        attached = true
        loadedOnce = true
        if let sid = snapshot["session_id"].string, sid != sessionID {
            sessionID = sid
            app.register(self, live: sid)
        }
        await rebuild(snapshot, unlessLoaded: false)
        guard !closed else { return }
        restoreOutbox()
        let keep = Array((snapshot["display_messages"].array ?? snapshot["messages"].array ?? []).suffix(80))
        let small: JSONValue = [
            "display_messages": .array(keep),
            "info": ["title": snapshot["info"]["title"], "model": snapshot["info"]["model"]],
        ]
        let name = "chat-\(id).json"
        Task { await DiskCache.shared.save(small, name) }
    }

    func connectionLost() {
        attached = false
        lookedAway()
    }

    func lookedAway() { if transcript.isRunning { mutate { $0.lookedAway() } } }

    /// Everything missed has been read. The computer is asked at once what is happening now and since when, so the
    /// first thing this screen says after a return is true.
    private func settleDoubt() async {
        guard transcript.isRunning else { return }
        await app.askComputer(about: [self])
        mutate { $0.caughtUp(at: .now) }
        RunActivity.shared.update(self)
    }

    /// Signed out. Work still under way must not write anything back to this phone.
    func close() {
        closed = true
        draftTask?.cancel()
        flushTask?.cancel()
        buffer = []
    }

    func reload() async {
        attached = false
        loadedOnce = false
        await load()
    }

    // MARK: Events

    func enqueue(_ e: GatewayEvent) {
        heard = .now
        buffer.append(e)
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            self?.flush()
        }
    }

    private func flush() {
        flushTask = nil
        guard rebuilds == 0, !closed else { return }
        let batch = buffer
        buffer = []
        guard !batch.isEmpty else { return }
        mutate { t in for e in batch { t.apply(e) } }
        if transcript.needsReplay {
            attached = false
            open()
        }
        app.chatChanged(self, batch)
    }

    func add(_ p: PendingPrompt) { mutate { $0.add(p) } }

    func mutate(_ change: (inout Transcript) -> Void) {
        var t = transcript
        change(&t)
        guard t != transcript else { return }
        let changed = t.version != transcript.version
        if t.approvalMode != transcript.approvalMode { approvals = t.approvalMode }
        transcript = t
        if changed { regroup() }
    }

    static func group(_ items: [ChatItem]) -> [ChatRow] {
        var out: [ChatRow] = []
        var run: [ChatItem] = []
        func close() {
            if let f = run.first {
                out.append(.work(id: "g" + f.id, run))
                run = []
            }
        }
        for i in items {
            switch i.content {
            case .tool, .thought: run.append(i)
            default:
                close()
                out.append(.item(i))
            }
        }
        close()
        return out
    }

    func blocks(for item: ChatItem) -> [MarkdownBlock] {
        guard case .assistant(let whole, _) = item.content else { return [] }
        let text = MediaTags.without(whole)
        if let (t, s) = markdown[item.id], t == text { return s.blocks }
        var s = markdown[item.id]?.1 ?? StreamingMarkdown()
        s.update(text)
        markdown[item.id] = (text, s)
        return s.blocks
    }

    // MARK: Sending

    func send(text override: String? = nil) {
        let text = (override ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        let files = override == nil ? attachments : []
        guard !text.isEmpty || !files.isEmpty else { return }
        if override == nil {
            draft = ""
            attachments = []
        }
        if files.isEmpty, runCommand(text) { return }
        let item = OutboxItem(
            id: UUID().uuidString.lowercased(), storeID: id, text: text, attachments: files,
            model: model?.model, provider: model?.provider, createdAt: .now)
        mutate { $0.addLocal(id: item.id, text: text, attachments: files.map(\.name), date: item.createdAt) }
        app.outbox.add(item)
        app.boards.noticeAsk(text, in: self)
        app.pro.award(.handedOff, item.id)
        deliverPending()
    }

    /// Several messages that must arrive in this order. Hermes runs them one after another, even if the phone goes away.
    func send(steps: [String], ids: [String]? = nil, attachments files: [Attachment] = []) {
        var first: String?
        for (n, s) in steps.enumerated() {
            let id = ids.flatMap { $0.indices.contains(n) ? $0[n] : nil } ?? UUID().uuidString.lowercased()
            first = first ?? id
            guard !app.outbox.items.contains(where: { $0.id == id }) else { continue }
            let item = OutboxItem(
                id: id, storeID: self.id, text: s, attachments: n == 0 ? files : [], model: model?.model,
                provider: model?.provider, createdAt: .now)
            mutate {
                $0.addLocal(id: item.id, text: s, attachments: item.attachments.map(\.name), date: item.createdAt)
            }
            app.outbox.add(item)
        }
        if let first { app.pro.award(.handedOff, first) }
        deliverPending()
    }

    func retry(_ itemID: String) {
        guard app.outbox.items.contains(where: { $0.id == itemID }) else { return }
        mutate { $0.setDelivery(itemID, .sending) }
        tried.remove(itemID)
        deliverPending()
    }

    func discard(_ itemID: String) {
        app.outbox.remove(itemID)
        mutate { $0.remove(itemID) }
    }

    private func restoreOutbox() {
        for i in app.outbox.items where i.storeID == id {
            mutate { $0.addLocal(id: i.id, text: i.text, attachments: i.attachments.map(\.name), date: i.createdAt) }
        }
    }

    func deliverPending() {
        guard !delivering else { return }
        delivering = true
        tried = []
        Task {
            defer { delivering = false }
            var stumbles = 0
            // One at a time, oldest first, so messages arrive in the order they were written.
            while !closed, let i = app.outbox.items.first(where: { $0.storeID == id && !tried.contains($0.id) }) {
                if let row = transcript.items.first(where: { $0.id == i.id }), case .user(_, _, .failed) = row.content {
                    tried.insert(i.id)
                    continue
                }
                switch await deliver(i) {
                case .sent: stumbles = 0
                case .failed: tried.insert(i.id)
                case .later:
                    // Offline: reconnecting starts this again. Online: the computer stumbled, so give it a moment.
                    stumbles += 1
                    guard app.connection == .online, stumbles < 4 else { return }
                    try? await Task.sleep(for: .seconds(2 * stumbles))
                }
            }
        }
    }

    /// The chat on the computer, made now if this is the first thing done in it.
    func ensureSession() async throws -> String {
        if let sid = sessionID { return sid }
        guard let socket = app.socket, app.connection == .online else { throw HermesError.closed }
        let snap = try await socket.call(
            "session.create", ["source": "gui", "request_id": .string("hermsight-" + id)])
        if sessionID == nil { await apply(snapshot: snap) }
        app.chats.refreshSoon()
        guard let sid = sessionID else { throw HermesError.closed }
        return sid
    }

    private enum Outcome { case sent, failed, later }

    private func deliver(_ original: OutboxItem) async -> Outcome {
        if app.isDemo {
            await app.demoReply(to: original, in: self)
            return .sent
        }
        guard let socket = app.socket, app.connection == .online else { return .later }
        var item = original
        do {
            let sid = try await ensureSession()
            if !attached { open() }
            for i in item.attachments.indices
            where item.attachments[i].remotePath == nil && item.attachments[i].remoteRef == nil {
                let a = item.attachments[i]
                guard let data = try? Data(contentsOf: a.url) else {
                    throw HermesError.http(0, "The attachment “\(a.name)” is no longer available.")
                }
                if a.isImage {
                    let r = try await socket.call(
                        "image.attach_bytes",
                        [
                            "session_id": .string(sid), "content_base64": .string(data.base64EncodedString()),
                            "filename": .string(a.name),
                        ], timeout: 120)
                    item.attachments[i].remotePath = r["path"].string
                    item.attachments[i].mime = r["mime"].string ?? a.mime
                } else {
                    let r = try await socket.call(
                        "file.attach",
                        [
                            "session_id": .string(sid), "name": .string(a.name),
                            "data_url": .string("data:\(a.mime);base64,\(data.base64EncodedString())"),
                        ], timeout: 120)
                    item.attachments[i].remoteRef = r["ref_text"].string
                }
                app.outbox.update(item)
            }
            let refs = item.attachments.compactMap(\.remoteRef)
            var params: [String: JSONValue] = [
                "session_id": .string(sid), "input_id": .string(item.id), "clarify_batch": true,
                "text": .string(([item.text] + refs).filter { !$0.isEmpty }.joined(separator: "\n\n")),
            ]
            let images = item.attachments.filter { $0.remotePath != nil }
            if !images.isEmpty {
                params["attachments"] = .array(
                    images.map { ["path": .string($0.remotePath!), "mime": .string($0.mime)] })
            }
            if let m = item.model {
                params["model_override"] = ["model": .string(m), "provider": .string(item.provider ?? "")]
            }
            let r = try await socket.call("prompt.submit", .object(params), timeout: 60)
            app.outbox.remove(item.id)
            let queued = r["status"].string == "queued" && transcript.isRunning
            mutate { $0.setDelivery(item.id, queued ? .queued : .sent) }
            return .sent
        } catch let e as HermesError where e.alreadyDelivered {
            app.outbox.remove(item.id)
            mutate { $0.setDelivery(item.id, .sent) }
            return .sent
        } catch let e as HermesError where e.isRetryable || e == .signInRequired {
            // Stays in the outbox and goes out, with the same id, when the connection is back.
            mutate { $0.setDelivery(item.id, .sending) }
            return .later
        } catch {
            if error.isCancellation { return .later }
            mutate { $0.setDelivery(item.id, .failed(error.friendly)) }
            return .failed
        }
    }

    // MARK: Control

    func stop() async {
        guard let sid = sessionID, let socket = app.socket else { return }
        do {
            try await socket.call(
                "session.interrupt",
                ["session_id": .string(sid), "execution_generation": .number(Double(transcript.generation))])
        } catch HermesError.rpc(_, "stale_generation", _) {
            await reload()
            _ = try? await socket.call(
                "session.interrupt",
                ["session_id": .string(sid), "execution_generation": .number(Double(transcript.generation))])
        } catch { app.toast(error.friendly) }
    }

    /// Adds guidance to the turn that is running, instead of waiting for it to end.
    func steer() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sid = sessionID, let socket = app.socket, !text.isEmpty else { return }
        do {
            let r = try await socket.call(
                "session.steer",
                [
                    "session_id": .string(sid), "execution_generation": .number(Double(transcript.generation)),
                    "text": .string(text),
                ])
            if r["status"].string == "rejected" {
                send()
            } else {
                // Anything typed while this was on its way stays.
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                app.toast("Added to the current task")
            }
        } catch { send() }
    }

    func answer(_ p: PendingPrompt, choice: String) async {
        if app.isDemo {
            note([Decision(p, choice: choice, at: .now)].compactMap(\.self))
            return mutate { $0.removePrompt(p.id) }
        }
        guard let sid = sessionID, let socket = app.socket else { return }
        do {
            switch p.route {
            case .prompt(let g):
                var method = "approval.respond"
                var key = "choice"
                if case .questions = p.kind {
                    method = "clarify.respond"
                    key = "answer"
                }
                try await socket.call(
                    method,
                    [
                        "session_id": .string(sid), "execution_generation": .number(Double(g)),
                        "prompt_id": .string(p.id), key: .string(choice),
                    ])
            case .request:
                if case .secret = p.kind {
                    try await socket.answer(p.id, result: ["value": .string(choice)])
                } else {
                    try await socket.answer(p.id, result: ["choice": .string(choice)])
                }
            }
            note([Decision(p, choice: choice, at: .now)].compactMap(\.self))
            mutate { $0.removePrompt(p.id) }
            CardAnswer.clearAlerts(p.id)
            app.pro.award(.decided, p.id)
            ActionLog.note([
                "from": "chat", "prompt": p.id, "session": sid, "choice": choice, "step": "Hermes took the answer",
            ])
        } catch {
            app.toast(error.friendly)
            await reload()
        }
    }

    func answer(_ p: PendingPrompt, answers: [String: JSONValue]) async {
        if case .prompt = p.route {
            await answer(p, choice: answers.first?.value.display ?? "")
            return
        }
        if app.isDemo {
            // Nothing to send to. The answers are shown, so a person trying the app sees what would have gone.
            let said = answers.sorted { $0.key < $1.key }.map(\.value.display).joined(separator: "\n")
            mutate {
                $0.removePrompt(p.id)
                $0.addLocal(id: "answers-" + p.id, text: said, attachments: [], date: .now)
                $0.setDelivery("answers-" + p.id, .sent)
            }
            return
        }
        guard let socket = app.socket else { return }
        do {
            try await socket.answer(p.id, result: ["answers": .object(answers), "outcome": "submitted"])
        } catch {
            app.toast(error.friendly)
            return
        }
        mutate { $0.removePrompt(p.id) }
        app.pro.award(.decided, p.id)
    }

    func demo(_ change: (inout Transcript) -> Void) { mutate(change) }

    private func saveDraftSoon() {
        draftTask?.cancel()
        let d = draft
        let name = "draft-\(id).json"
        draftTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if d.isEmpty { await DiskCache.shared.remove(name) } else { await DiskCache.shared.save(d, name) }
        }
    }

    /// What this chat set out to do, for running again.
    var firstAsk: String? {
        transcript.items.lazy.compactMap {
            if case .user(let t, _, _) = $0.content, !t.isEmpty, !t.hasPrefix("/") { return t }
            return nil
        }.first
    }

    var exportText: String {
        Decision.weave(transcript.items, decisions).compactMap { i in
            switch i.content {
            case .user(let t, _, _): "**You**\n\n\(t)"
            case .assistant(let t, _): "**Hermes**\n\n\(t)"
            case .aside(let title, let t, _): "**\(title)**\n\n\(t)"
            case .decision(let d): "**\(d.title)**\n\n\(d.words)"
            default: nil
            }
        }.joined(separator: "\n\n---\n\n")
    }
}
