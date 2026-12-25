import Foundation
import HermsightKit
import Network
import Observation
import SwiftUI
import UIKit
import WidgetKit

enum AppTab: String, Hashable { case today, chats, boards, automations, settings }

@Observable final class Router {
    var tab: AppTab = .today
    var chatPath: [String] = []
    var todayPath: [String] = []
    var boardPath: [String] = []
    var automationPath: [CronJob] = []
    var playbooks = false
    var fixing = false
    var managing = false
    /// What the open chat shows in its own sheet.
    enum ChatPanel: String, Identifiable {
        case commands, activity, model
        var id: String { rawValue }
    }
    var chatPanel: ChatPanel?
}

struct Banner: Identifiable, Hashable {
    var id = UUID()
    var title: String, body: String, icon: String, chatID: String?
    var today: String? = nil, board: String? = nil
}

@Observable final class AppModel {
    enum Phase: Equatable { case loading, welcome, ready }
    private(set) var phase: Phase = .loading
    private(set) var server: ServerProfile?
    private(set) var isDemo = false
    private(set) var connection: SocketState = .offline
    private(set) var hasConnected = false
    private(set) var serverVersion = ""
    var toastText: String?
    var banner: Banner?
    var needsSignIn = false
    var pairing: PairLink?
    /// The short "you're connected" steps after the first connection.
    var finishing = false

    let router = Router()
    let outbox = Outbox()
    let chats = ChatsModel()
    let boards = BoardsModel()
    let automations = AutomationsModel()
    let inbox = InboxModel()
    let push = PushModel()
    let pro = ProModel()
    let commands = CommandsModel()
    let browser = BrowserModel()

    @ObservationIgnored private(set) var api: HermesAPI?
    @ObservationIgnored private(set) var socket: GatewaySocket?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var launching: Task<Void, Never>?
    @ObservationIgnored private var stores: [String: ChatStore] = [:]
    @ObservationIgnored private var liveIDs: [String: String] = [:]
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var widgetTask: Task<Void, Never>?
    @ObservationIgnored private var path: NWPathMonitor?
    @ObservationIgnored private var lastPath = ""
    @ObservationIgnored private var lastWidgets: WidgetSnapshot?
    @ObservationIgnored private var lastForeground = Date.distantPast
    @ObservationIgnored var isActive = false

    static let shared = AppModel()

    init() {
        chats.app = self
        boards.app = self
        automations.app = self
        inbox.app = self
        push.app = self
        pro.app = self
        commands.app = self
        browser.app = self
    }

    // MARK: Lifecycle

    /// The scene, a notification action, a Shortcut and background refresh can all ask at once. It must happen exactly once.
    func launch() async {
        if launching == nil {
            Dictation.tidy()
            Previews.tidy()
            launching = Task { await start() }
        }
        await launching?.value
        if phase == .loading { launching = nil }
    }

    private func start() async {
        #if DEBUG
            if ProcessInfo.processInfo.environment["HERMSIGHT_CLEAN"] != nil {
                Secrets.wipe()
                await DiskCache.shared.wipe()
                await PageRoom.forgetAll()
            }
        #endif
        // iOS may start the app before the phone is first unlocked. Settings and keys can't be read then, and reading
        // "nothing" must not be mistaken for a new install. Opening the app tries again.
        if Secrets.load(.server) == nil, !UIApplication.shared.isProtectedDataAvailable { return }
        // Keychain items outlive the app. A new install must not find an old one's.
        if !UserDefaults.standard.bool(forKey: "installed") {
            Secrets.wipe()
            UserDefaults.standard.set(true, forKey: "installed")
        }
        await outbox.restore()
        outbox.sweep()
        await inbox.restore()
        if let d = Secrets.load(.server), let p = try? JSONDecoder().decode(ServerProfile.self, from: d) {
            await chats.restore()
            await commands.restore()
            await boards.restore()
            await pro.restore()
            attach(p)
        } else if UserDefaults.standard.bool(forKey: "demo") {
            startDemo()
        }
        #if DEBUG
            // UI tests pass "url|user|password" for a throwaway gateway.
            if server == nil, !isDemo, let t = ProcessInfo.processInfo.environment["HERMSIGHT_AUTOLOGIN"] {
                let p = t.split(separator: "|").map(String.init)
                if p.count == 3, let u = ServerAddress.normalize(p[0]) {
                    try? await signIn(url: u, username: p[1], password: p[2])
                }
                if phase == .loading { phase = .welcome }
                return
            }
        #endif
        if server != nil || isDemo { return }
        phase = .welcome
    }

    private func attach(_ p: ServerProfile) {
        server = p
        let store = KeychainTokenStore(p.id, base: p.url)
        let api = HermesAPI(base: p.url, store: store)
        let socket = GatewaySocket(api: api)
        self.api = api
        self.socket = socket
        phase = .ready
        pump = Task { [weak self] in
            for await m in socket.messages {
                if Task.isCancelled { return }
                self?.handle(m)
            }
        }
        Task { await socket.start() }
        watchNetwork()
        push.serverChanged()
        // Renews the share sheet's copy on every launch.
        Task {
            if let t = await store.load() { await store.save(t) }
            await pro.restore()
            drainCaptures()
        }
    }

    /// Reconnects the moment the network allows it, instead of waiting out a timer.
    private func watchNetwork() {
        guard path == nil else { return }
        let m = NWPathMonitor()
        path = m
        m.pathUpdateHandler = { [weak self] p in
            let now = "\(p.status)" + p.availableInterfaces.map(\.name).joined(separator: ",")
            let usable = p.status == .satisfied
            Task { @MainActor in
                guard let self, now != self.lastPath else { return }
                let first = self.lastPath.isEmpty
                self.lastPath = now
                if usable, !first { await self.socket?.networkChanged() }
            }
        }
        m.start(queue: .main)
    }

    func signIn(url: URL, username: String, password: String) async throws {
        let flow = HermesSignIn(base: url)
        let probe = try await flow.probe()
        guard probe.providers.isEmpty || probe.providers.contains("basic") else { throw HermesError.unsupportedSignIn }
        try await connect(url, username, try await flow.signIn(username: username, password: password), probe.version)
    }

    /// Signs in with the one-time code from the computer's screen.
    func pair(_ link: PairLink) async throws {
        let flow = HermesSignIn(base: link.base)
        let tokens = try await flow.redeem(link)
        try await connect(link.base, link.username, tokens, (try? await flow.probe())?.version ?? "")
    }

    private func connect(_ url: URL, _ username: String, _ tokens: HermesTokens, _ version: String) async throws {
        let first = server == nil
        var p = ServerProfile(
            name: url.host()?.split(separator: ".").first.map(String.init) ?? "Hermes", url: url, username: username)
        if let s = server, s.url == url { p.id = s.id }
        if isDemo { endDemo() }
        let sameServer = server?.id == p.id
        if let old = server, !sameServer {
            await leave()
            await KeychainTokenStore(old.id).save(nil)
        }
        await disconnect(keepingChats: sameServer)
        if !sameServer { await wipeLocal() }
        // After the old connection is gone, so nothing it was doing can replace the new sign-in.
        await KeychainTokenStore(p.id).save(tokens)
        Secrets.save(.server, try JSONEncoder().encode(p))
        serverVersion = version
        needsSignIn = false
        pairing = nil
        attach(p)
        if first { finishing = true }
    }

    func signOut() async {
        if let s = server {
            await leave()
            await disconnect()
            await KeychainTokenStore(s.id).save(nil)
        }
        await disconnect()
        push.forget()
        Secrets.wipe()
        UserDefaults.standard.removeObject(forKey: "demo")
        server = nil
        isDemo = false
        await wipeLocal()
        phase = .welcome
    }

    /// Everything on this iPhone: caches, settings, secrets, widgets and pending alerts. Nothing on the computer but this phone's entry.
    func eraseEverything() async {
        await signOut()
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        for dir in [
            FileManager.default.temporaryDirectory,
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.group),
        ].compactMap({ $0 }) {
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where !["Library", ".com.apple.mobile_container_manager.metadata.plist"].contains(f.lastPathComponent) {
                try? FileManager.default.removeItem(at: f)
            }
        }
        UserDefaults.standard.set(true, forKey: "installed")
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The computer forgets this phone, then Hermes ends the sign-in. Neither may hold up signing out.
    private func leave() async {
        guard let api else { return }
        push.stopSaving()
        let file = push.fileID
        let work = Task {
            try? await api.deleteFile("~/.hermes/hermsight/devices/\(file).json")
            _ = try? await api.call("POST", "/auth/logout", timeout: 5)
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(4))
            work.cancel()
        }
        await work.value
        limit.cancel()
    }

    /// Signing in again to the same computer keeps what is on screen, with everything still waiting to be sent.
    private func disconnect(keepingChats: Bool = false) async {
        pump?.cancel()
        pump = nil
        for s in stores.values { if keepingChats { s.connectionLost() } else { s.close() } }
        await api?.close()
        await socket?.stop()
        socket = nil
        api = nil
        connection = .offline
        hasConnected = false
        guard !keepingChats else { return }
        stores = [:]
        liveIDs = [:]
        browser.reset()
    }

    private func wipeLocal() async {
        await DiskCache.shared.wipe()
        outbox.clear()
        chats.clear()
        boards.clear()
        automations.clear()
        inbox.clear()
        pro.clear()
        commands.clear()
        router.chatPath = []
        router.boardPath = []
        router.todayPath = []
        if let c = CaptureBox.root { try? FileManager.default.removeItem(at: c) }
        lastWidgets = nil
        WidgetSnapshot().save()
        WidgetCenter.shared.reloadAllTimelines()
        Notifications.clearAll()
    }

    /// From the app icon, Control Center or the Action button.
    func perform(_ action: String) {
        guard phase == .ready else { return }
        switch action {
        case "new": newChat()
        case "playbooks": router.playbooks = true
        case "brief": openToday("brief")
        default: break
        }
    }

    func becameActive() {
        isActive = true
        Self.endHold()
        browser.returned()
        let away = leftAt.map { Date.now.timeIntervalSince($0) } ?? 0
        leftAt = nil
        if away > Self.holdFor { for c in stores.values { c.lookedAway() } }
        Task {
            await launch()
            if let a = PendingAction.take() { perform(a) }
        }
        Task {
            await socket?.setWatched(true)
            // After this long iOS has put the app to sleep and the connection leads nowhere, whatever it looks like. A
            // new one is up sooner than finding that out would take.
            if away > Self.holdFor { await socket?.restart() } else { await socket?.verify() }
            // A socket that still answers can have stopped being told about a chat. Ask, don't assume.
            for c in stores.values
            where c.sessionID != nil
                && (c.id == visibleChat || c.transcript.isRunning || !c.transcript.prompts.isEmpty)
            { await c.resync() }
            // Back from the background, what was running may long be over. Look before saying so.
            if chats.confirmedAt == nil { await chats.refresh() }
            if Date.now.timeIntervalSince(lastForeground) > 5 {
                lastForeground = .now
                await refreshAll()
            }
            if let v = visibleChat, let c = stores[v] { inbox.opened(c.sessionID ?? c.id) }
            push.refreshPermission()
            drainCaptures()
        }
    }

    func becameInactive() {
        isActive = false
        leftAt = .now
        chats.unconfirm()
        browser.leftApp()
        Self.hold()
        Task { await socket?.setWatched(false) }
        updateWidgets()
        BackgroundRefresh.schedule()
    }

    @ObservationIgnored private var leftAt: Date?
    /// A look at another app shouldn't cost the connection: iOS allows about this long before the app sleeps.
    private static let holdFor: TimeInterval = 25
    private static var held = UIBackgroundTaskIdentifier.invalid
    private static func hold() {
        guard held == .invalid else { return }
        held = UIApplication.shared.beginBackgroundTask(withName: "live connection") { endHold() }
        let mine = held
        Task {
            try? await Task.sleep(for: .seconds(holdFor))
            if held == mine { endHold() }
        }
    }
    private static func endHold() {
        guard held != .invalid else { return }
        UIApplication.shared.endBackgroundTask(held)
        held = .invalid
    }

    func refreshAll(force: Bool = true) async {
        guard api != nil else { return }
        async let a: Void = chats.refresh()
        async let b: Void = boards.refresh()
        async let c: Void = automations.refresh()
        async let d: Void = inbox.refresh(force: force)
        async let e: Void = pro.refresh()
        _ = await (a, b, c, d, e)
        await push.checkBridge()
        if let api { await ActionLog.send(api, device: push.fileID) }
        pro.rethink()
        updateWidgets()
    }

    @ObservationIgnored private var resultsWatch: Task<Void, Never>?

    /// A scheduled job's result says nothing on the live connection; the plugin only writes it to a file. While the
    /// app is open and connected, that file's listing is checked every 20 seconds and read when it changed, so a
    /// result shows up without a relaunch. Jordan's two results stayed missing until one.
    private func watchResults() {
        resultsWatch?.cancel()
        resultsWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled, self.connection == .online else { return }
                if self.isActive { await self.inbox.refresh() }
                await self.askComputer()
                // The Lock Screen card is redrawn too, so a turn that went silent stops saying it's working.
                for c in self.stores.values where c.transcript.isRunning || !c.transcript.agents.isEmpty {
                    RunActivity.shared.update(c)
                }
            }
        }
    }

    /// A chat said to be running that the app hasn't heard from lately: the plugin, which sees every step and every
    /// call to the model, says whether Hermes is at it right now. A long think sends the phone nothing, and must not
    /// read as "No activity".
    func askComputer(about some: [ChatStore]? = nil) async {
        let quiet =
            some
            ?? stores.values.filter {
                $0.transcript.isRunning && $0.sessionID != nil
                    && ($0.transcript.quietFor() > 30 || $0.transcript.isRetrying)
            }
        guard !quiet.isEmpty, let socket else { return }
        guard let r = try? await socket.call("plugin.hermsight-push.activity", [:], timeout: 5) else { return }
        for c in quiet {
            guard let sid = c.sessionID else { continue }
            let s = r["sessions"][sid]
            guard !s.isNull else { continue }
            c.mutate {
                $0.heardFromComputer(
                    busy: s["busy"].bool ?? false, quietFor: s["quiet_s"].number ?? 0, at: .now,
                    status: s["status"].string ?? "")
            }
        }
    }

    /// Asks Hermes again about one chat, by the id Hermes knows it by.
    func resync(session: String) async {
        guard let c = stores[liveIDs[session] ?? ""] ?? stores[session] else { return }
        await c.resync()
        // Answered from the Lock Screen: its card and the alerts that asked no longer wait for anything.
        RunActivity.shared.update(c)
        if c.transcript.prompts.isEmpty { Notifications.clearAsks(session: c.sessionID ?? session) }
    }

    // MARK: Socket

    private func handle(_ m: SocketMessage) {
        switch m {
        case .state(let s):
            guard s != connection else { return }
            connection = s
            if s != .online { chats.unconfirm() }
            switch s {
            case .online:
                hasConnected = true
                // What happened to alert answers goes to the computer as soon as it can be reached.
                if let api { Task { await ActionLog.send(api, device: push.fileID) } }
                // A sign-in form opened earlier has nothing left to do once the saved sign-in works again.
                needsSignIn = false
                // Only what is on screen or still working catches up now; the rest do when they're opened.
                for c in stores.values
                where c.sessionID != nil
                    && (c.id == visibleChat || c.transcript.isRunning || !c.transcript.prompts.isEmpty)
                { c.open() }
                let waiting = outbox.items.count
                if waiting > 0 {
                    toast(waiting == 1 ? "Sending the message that waited" : "Sending \(waiting) messages that waited")
                }
                for id in Set(outbox.items.map(\.storeID)) { chat(id).deliverPending() }
                push.connected()
                pro.connected()
                commands.refresh()
                followRunning()
                watchResults()
                Task {
                    await refreshAll()
                    // A computer back from sleep runs what it missed, and its results arrive just after.
                    for wait in [15, 45] {
                        try? await Task.sleep(for: .seconds(wait))
                        guard connection == .online else { return }
                        await inbox.refresh(force: true)
                    }
                }
            case .offline, .signInDown: for c in stores.values { c.connectionLost() }
            case .signInRequired: needsSignIn = true
            case .connecting: break
            }
        case .event(let e):
            if !e.sessionID.isEmpty { (stores[liveIDs[e.sessionID] ?? ""] ?? stores[e.sessionID])?.enqueue(e) }
            switch e.type {
            case "sessions.changed", "session.title": chats.refreshSoon()
            case "cron.changed":
                automations.refreshSoon()
                inbox.refreshSoon()
            case "tool.complete" where WorkKind(tool: e.payload["name"].string ?? "") == .phone:
                Task { await pro.refresh() }
            case "message.complete":
                chats.refreshSoon()
                boards.refreshSoon()
                inbox.refreshSoon()
            default: break
            }
        case .question(let q):
            let sid = q.params["session_id"].string ?? ""
            if let p = PendingPrompt(request: q) {
                (stores[liveIDs[sid] ?? ""] ?? stores[sid])?.add(p)
            } else if ["preview.read", "preview.act", "terminal.read", "window.read", "tour"].contains(q.method) {
                // Only a desktop window can do these; saying so lets Hermes move on instead of waiting.
                Task { await socket?.decline(q.id, code: 4404, message: "not shown on this device") }
            }
        // Anything else stays open for the computer to answer.
        }
    }

    /// The plugin is on the computer and has a way to reach this phone, so every alert is its to send.
    var computerSendsAlerts: Bool { inbox.bridgeSeen && (push.hasApplePush || push.ntfyEnabled) }

    /// Reacts to things worth knowing outside the chat they happened in.
    func chatChanged(_ store: ChatStore, _ batch: [GatewayEvent]) {
        RunActivity.shared.update(store)
        for e in batch {
            switch e.type {
            case "message.complete":
                let visible = isActive && visibleChat == store.id
                if visible {
                    Haptics.success()
                    inbox.opened(store.sessionID ?? store.id)
                } else if isActive {
                    banner = Banner(
                        title: store.title, body: Self.plain(e.payload["text"].string ?? "Finished", 140),
                        icon: "checkmark.circle.fill", chatID: store.id)
                } else {
                    Notifications.postUnlessTheComputerDoes(
                        InboxEvent(
                            id: "live-\(store.id)-\(e.seq ?? 0)", kind: .done, title: store.title,
                            body: Self.plain(e.payload["text"].string ?? "", 240), sessionID: store.sessionID,
                            date: .now))
                }
            case "approval.request", "clarify.request":
                let kind: InboxEvent.Kind = e.type == "approval.request" ? .approval : .question
                let body = e.payload["command"].string ?? e.payload["question"].string ?? "Hermes needs an answer."
                if !isActive {
                    Notifications.postUnlessTheComputerDoes(
                        InboxEvent(
                            id: "ask-\(e.payload["prompt_id"].display)", kind: kind, title: store.title, body: body,
                            sessionID: store.sessionID, date: .now),
                        prompt: e.payload["prompt_id"].string, generation: e.payload["execution_generation"].int)
                } else if visibleChat != store.id {
                    banner = Banner(
                        title: kind == .approval ? "Approval needed" : "Hermes has a question", body: body,
                        icon: "hand.raised.fill", chatID: store.id)
                } else {
                    Haptics.warning()
                }
            case "approval.settled", "approval.cancelled":
                // Answered on the Lock Screen, in this chat or on the computer. The alert that asked has nothing
                // left to ask, and the plugin has just written down what was decided.
                if let p = e.payload["prompt_id"].string { CardAnswer.clearAlerts(p) }
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    await store.askDecisions()
                }
            default: break
            }
        }
    }

    private static func plain(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: "[#*_`>|]+", with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return t.count > n ? t.prefix(n - 1) + "…" : t
    }

    // MARK: Chats

    var visibleChat: String?

    func chat(_ id: String) -> ChatStore {
        if let s = stores[liveIDs[id] ?? id] { return s }
        let s = ChatStore(id: id, sessionID: id.hasPrefix("new-") ? nil : id, app: self)
        trimStores()
        stores[id] = s
        return s
    }

    /// A chat that is already held in memory, without opening it.
    func openStore(_ id: String) -> ChatStore? {
        _ = followed
        return stores[liveIDs[id] ?? id]
    }

    /// Changes when chats have been joined in the background, so lists notice.
    private var followed = 0

    /// A long day opens many chats. Those that are finished and off screen are dropped and read again if reopened.
    private func trimStores() {
        guard stores.count > 14 else { return }
        let busy = Set(outbox.items.map(\.storeID)).union(router.chatPath).union(visibleChat.map { [$0] } ?? [])
        let idle = stores.values.filter {
            !busy.contains($0.id) && $0.sessionID != nil && !$0.transcript.isRunning && $0.transcript.prompts.isEmpty
                && $0.draft.isEmpty && $0.attachments.isEmpty
        }
        .sorted { $0.lastUsed < $1.lastUsed }
        for s in idle.prefix(stores.count - 10) {
            stores[s.id] = nil
            liveIDs = liveIDs.filter { $0.value != s.id }
        }
    }

    func register(_ s: ChatStore, live: String) { liveIDs[live] = s.id }

    /// Joins the chats that are working, so the list can say what they're doing without opening them.
    func followRunning() {
        guard !isDemo, connection == .online else { return }
        let running = chats.rows.filter(\.isActive).prefix(5)
        guard !running.isEmpty else { return }
        for r in running { chat(r.id).open() }
        followed += 1
    }

    var runningStores: [ChatStore] { stores.values.filter { $0.transcript.isRunning } }
    var waitingStores: [ChatStore] {
        _ = followed
        return stores.values.filter { !$0.transcript.prompts.isEmpty }.sorted { $0.title < $1.title }
    }

    @discardableResult
    func newChat(draft: String = "", send: Bool = false, open: Bool = true) -> ChatStore {
        let s = chat("new-" + UUID().uuidString.lowercased())
        if send, !draft.isEmpty { s.send(text: draft) } else { s.draft = draft }
        if open {
            router.tab = .chats
            router.chatPath = [s.id]
        }
        return s
    }

    /// The chat the person can actually talk to. A helper's own chat ends with the helper, and what is typed
    /// there reaches nobody.
    func rootSession(of id: String) async -> String {
        var current = id
        for _ in 0..<6 {
            guard let api, let v = try? await api.call("GET", "/api/sessions/\(current)"),
                let parent = v["parent_session_id"].string ?? v["session"]["parent_session_id"].string,
                !parent.isEmpty, parent != current
            else { break }
            current = parent
        }
        return current
    }

    /// Answers something Hermes asked by way of a note, in the chat that can still act on it.
    func reply(to e: InboxEvent, _ text: String) async {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        let said = e.answer(answer)
        // A scheduled job's chat refuses anything sent to it, so its questions are answered in a new chat. The item
        // is marked done only once the answer is on its way to a chat that can take it.
        var root = e.kind == .cron ? nil : e.sessionID
        if let s = root, !isDemo { root = await rootSession(of: s) }
        if let r = root, SessionRow.scheduledJobID(of: r) == nil {
            chat(r).send(text: said)
            openChat(r)
        } else {
            newChat(draft: said, send: true).titleOverride = e.displayTitle
        }
        inbox.markRead(e)
    }

    func openChat(_ id: String) {
        router.tab = .chats
        router.chatPath = [liveIDs[id] ?? id]
    }

    func openToday(_ id: String) {
        router.tab = .today
        router.todayPath = [id]
    }

    /// A result with no chat or board of its own is read in full on Today, one step in from wherever the person is.
    static let resultRoute = "result:"
    func openResult(_ id: String) {
        let route = Self.resultRoute + id
        if router.tab != .today {
            router.tab = .today
            router.todayPath = [route]
        } else if router.todayPath.last != route {
            router.todayPath.append(route)
        }
    }

    /// Things shared from other apps that the share sheet couldn't send by itself.
    func drainCaptures() {
        guard server != nil, let root = CaptureBox.root else { return }
        for dir in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let d = try? Data(contentsOf: dir.appending(path: "capture.json")),
                let c = try? JSONDecoder()
                    .decode(Capture.self, from: d)
            else {
                // Left half-written by a share that was cut off.
                if let m = try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate,
                    Date.now.timeIntervalSince(m) > 3600
                {
                    try? FileManager.default.removeItem(at: dir)
                }
                continue
            }
            let files = c.files.compactMap { f -> Attachment? in
                let a = Attachment(name: f.name, mime: f.mime, file: UUID().uuidString)
                return (try? FileManager.default.copyItem(at: dir.appending(path: f.file), to: a.url)).map { a }
            }
            let store = chat(c.chatID)
            if !c.title.isEmpty { store.titleOverride = c.title }
            store.send(steps: c.steps, ids: c.stepIDs, attachments: files)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// The scheduled job a result came from, when it still exists.
    func job(for e: InboxEvent) -> CronJob? {
        guard e.jobID != nil || e.kind == .cron || e.kind == .failed else { return nil }
        return automations.jobs.first { $0.id == e.jobID || $0.name == e.title }
    }

    /// Starts a chat about a result, with the result in it and the question left for the person to type.
    func ask(about e: InboxEvent, whole: String? = nil) {
        let text = String((whole ?? e.body).prefix(4000))
        let when = e.date.formatted(date: .abbreviated, time: .shortened)
        let c = newChat(draft: "About this result from “\(e.displayTitle)”, \(when):\n\n\(text)\n\nMy question: ")
        c.titleOverride = "About “\(e.displayTitle)”"
    }

    func openAutomation(_ id: String) {
        router.tab = .automations
        router.automationPath = automations.jobs.first { $0.id == id }.map { [$0] } ?? []
    }

    func openBoard(_ id: String) {
        router.tab = .boards
        router.boardPath = [id]
    }

    func open(_ url: URL) {
        guard url.scheme == DeepLink.scheme else { return }
        let arg = url.pathComponents.dropFirst().first?.removingPercentEncoding ?? ""
        switch url.host() {
        // An id becomes part of an address on the server, so only characters that can’t change where it points.
        case "session" where PairLink.plainID(arg): openChat(arg)
        case "board" where PairLink.plainID(arg): openBoard(arg)
        case "boards": router.tab = .boards
        case "pair":
            if let l = PairLink(url.absoluteString) {
                pairing = l
            } else {
                toast("That code isn’t complete. Scan it again.")
            }
        case "brief": openToday("brief")
        case "progress": openToday("momentum")
        case "privacy": openToday("privacy")
        case "made": openToday("made")
        case "playbooks": router.playbooks = true
        case "manage":
            router.tab = .settings
            router.managing = true
        // A link can fill in the message, but only the person can send it.
        case "new":
            newChat(
                draft: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "text" }?
                    .value ?? "")
        default: router.tab = .today
        }
    }

    // MARK: Feedback

    private(set) var toastUndo: (() -> Void)?
    func toast(_ s: String, undo: (() -> Void)? = nil) {
        toastText = s
        toastUndo = undo
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(undo == nil ? 3 : 6))
            if !Task.isCancelled {
                toastText = nil
                toastUndo = nil
            }
        }
    }

    /// Runs an action and shows what went wrong, if anything.
    func attempt(_ work: () async throws -> Void) async {
        do { try await work() } catch { if !error.isCancellation { toast(error.friendly) } }
    }

    func updateWidgets() {
        widgetTask?.cancel()
        widgetTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            var w = WidgetSnapshot()
            w.boards = boards.visible.map { b in
                .init(
                    id: b.id, title: b.title, icon: b.icon, accent: b.accent, summary: b.summary,
                    updatedAt: b.updatedAt,
                    stats: b.stats.prefix(6)
                        .map { .init(label: $0.label, value: $0.value, delta: $0.delta, trend: $0.trend) })
            }
            w.running = chats.rows.filter(\.isActive).map(\.title)
            w.waiting = waitingStores.count
            w.unread = inbox.unreadCount
            // iOS allows only so many widget updates a day; spend them on real changes.
            if w != lastWidgets {
                lastWidgets = w
                w.updatedAt = .now
                w.save()
                WidgetCenter.shared.reloadAllTimelines()
            }
            Notifications.setBadge(inbox.needsYouCount + w.waiting)
        }
    }

    // MARK: Demo

    func startDemo() {
        UserDefaults.standard.set(true, forKey: "demo")
        isDemo = true
        connection = .online
        hasConnected = true
        phase = .ready
        serverVersion = "demo"
        DemoData.fill(self)
        updateWidgets()
    }

    private func endDemo() {
        UserDefaults.standard.removeObject(forKey: "demo")
        isDemo = false
        stores = [:]
        liveIDs = [:]
        browser.reset()
    }

    func demoReply(to item: OutboxItem, in s: ChatStore) async {
        let text = item.text
        outbox.remove(item.id)
        s.demo {
            $0.setDelivery(item.id, .sent)
            $0.apply(GatewayEvent(type: "message.start", sessionID: "", payload: [:]))
        }
        try? await Task.sleep(for: .milliseconds(700))
        let turn = UUID().uuidString
        s.demo {
            $0.apply(
                GatewayEvent(
                    type: "tool.start", sessionID: "",
                    payload: ["tool_id": .string(turn), "name": "web_search", "args": ["query": .string(text)]]))
        }
        try? await Task.sleep(for: .milliseconds(900))
        s.demo {
            $0.apply(
                GatewayEvent(
                    type: "tool.complete", sessionID: "",
                    payload: ["tool_id": .string(turn), "name": "web_search", "result": "3 results", "duration_s": 0.9])
            )
        }
        let reply = DemoData.reply(to: text)
        var off = 0
        for word in reply.split(separator: " ", omittingEmptySubsequences: false) {
            let piece = (off == 0 ? "" : " ") + word
            s.demo {
                $0.apply(
                    GatewayEvent(
                        type: "message.delta", sessionID: "",
                        payload: [
                            "text": .string(piece), "turn_id": .string(turn), "segment": 1,
                            "offset": .number(Double(off)),
                        ]))
            }
            off += piece.unicodeScalars.count
            try? await Task.sleep(for: .milliseconds(28))
        }
        s.demo {
            $0.apply(
                GatewayEvent(
                    type: "message.complete", sessionID: "", payload: ["text": .string(reply), "status": "complete"]))
        }
        Haptics.success()
    }
}
