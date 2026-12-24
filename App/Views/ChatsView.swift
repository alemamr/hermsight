import HermsightKit
import SwiftUI

struct ChatsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(ChatsModel.self) private var chats
    @Environment(InboxModel.self) private var inbox
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var elsewhere: [Finder.Hit] = []
    @Environment(BoardsModel.self) private var boards
    @Environment(ProModel.self) private var pro
    @Environment(AutomationsModel.self) private var automations
    @State private var searching = false
    @State private var renaming: SessionRow?
    @State private var newName = ""
    @State private var deleting: SessionRow?

    @State private var filter: ChatFilter = .all
    @Environment(\.accessibilityReduceMotion) private var still

    private var shown: [SessionRow] { chats.rows.filter { filter.matches($0, inbox, app) } }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.chatPath) {
            List {
                if query.isEmpty {
                    LiveSection()
                    if chats.rows.count > 3 {
                        FilterBar(filter: $filter)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(ChatGroup.make(shown)) { g in
                        Section {
                            ForEach(g.rows) { row($0) }
                        } header: {
                            Text(g.title).font(.subheadline.weight(.semibold)).textCase(nil)
                        }
                    }
                    if filter != .all, shown.isEmpty {
                        Text(filter.empty)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 80)
                            .listRowSeparator(.hidden)
                    }
                    if chats.hasMore && chats.rows.count >= 60 && filter == .all {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .task {
                                // Once is not enough: the first try may meet a refresh that is under way.
                                while chats.hasMore, !Task.isCancelled {
                                    await chats.loadMore()
                                    try? await Task.sleep(for: .seconds(chats.error == nil ? 0.5 : 5))
                                }
                            }
                    }
                } else {
                    let chats = Set(hits.map(\.sessionID))
                    let other = elsewhere.filter {
                        if case .result(let e) = $0.place, let s = e.sessionID { return !chats.contains(s) }
                        return true
                    }
                    if !other.isEmpty {
                        Section("Boards, results and more") { ForEach(other) { h in FoundRow(hit: h) { open(h) } } }
                    }
                    Section {
                        ForEach(hits) { h in
                            NavigationLink(value: h.sessionID) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(h.title).font(.headline).lineLimit(1)
                                    Text(h.snippet)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                            }
                        }
                    } header: {
                        if !hits.isEmpty { Text("Chats") }
                    }
                }
            }
            .listStyle(.plain)
            .animation(still ? nil : .snappy(duration: 0.3), value: filter)
            .overlay { placeholder }
            .navigationTitle("Chats")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    ConnectionBar()
                    if query.isEmpty { AskBar() }
                }
                // The list fades out behind the bar. Without this its rows read straight through the glass.
                .background {
                    let page = Color(.systemBackground)
                    LinearGradient(
                        stops: [
                            .init(color: page.opacity(0), location: 0), .init(color: page.opacity(0.92), location: 0.4),
                            .init(color: page, location: 1),
                        ], startPoint: .top, endPoint: .bottom
                    )
                    .padding(.top, -18)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                }
            }
            .searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search everything"
            )
            .task(id: query) { await search() }
            .refreshable { await chats.refresh() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("New chat", systemImage: "square.and.pencil") { app.newChat() }.keyboardShortcut("n")
                }
            }
            .navigationDestination(for: String.self) { ChatView(store: app.chat($0)) }
            .alert(
                "Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                presenting: renaming
            ) { r in
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { Task { await chats.rename(r.id, n) } }
                }
            }
            .confirmationDialog(
                "Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible, presenting: deleting
            ) { r in
                Button("Delete from your computer", role: .destructive) { Task { await chats.delete(r) } }
            } message: { _ in
                Text("This removes the conversation from Hermes everywhere. It can’t be undone.")
            }
        }
    }

    private func row(_ r: SessionRow) -> some View {
        NavigationLink(value: r.id) {
            ChatListRow(row: r, unread: inbox.unreadSessions.contains(r.id), store: app.openStore(r.id))
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .swipeActions(edge: .leading) {
            Button(r.pinned ? "Unpin" : "Pin", systemImage: r.pinned ? "pin.slash" : "pin") {
                Task { await chats.pin(r) }
            }.tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = r }
            Button("Archive", systemImage: "archivebox") { Task { await chats.archive(r) } }.tint(.indigo)
        }
        .contextMenu {
            Button(r.pinned ? "Unpin" : "Pin", systemImage: "pin") { Task { await chats.pin(r) } }
            Button("Rename", systemImage: "pencil") {
                newName = r.title
                renaming = r
            }
            Button("Archive", systemImage: "archivebox") { Task { await chats.archive(r) } }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = r }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if !query.isEmpty {
            if hits.isEmpty && elsewhere.isEmpty {
                if searching { ProgressView() } else { ContentUnavailableView.search(text: query) }
            }
        } else if chats.rows.isEmpty {
            if let e = chats.error {
                ContentUnavailableView {
                    Label("Couldn’t load chats", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(e)
                } actions: {
                    Button("Try again") { Task { await chats.refresh() } }
                }
            } else if chats.isLoading || app.connection == .connecting {
                ProgressView()
            } else {
                FirstChat()
            }
        }
    }

    private func open(_ h: Finder.Hit) {
        switch h.place {
        case .board(let id): app.openBoard(id)
        case .result(let e):
            inbox.markRead(e)
            if let s = e.sessionID {
                app.openChat(s)
            } else if let b = e.boardID {
                app.openBoard(b)
            } else {
                app.openToday("inbox")
            }
        case .playbook: router.playbooks = true
        case .automation: router.tab = .automations
        }
    }

    @concurrent nonisolated private static func find(
        _ q: String, _ b: [Board], _ e: [InboxEvent], _ p: [Playbook], _ j: [CronJob]
    ) async -> [Finder.Hit] { Finder.search(q, boards: b, results: e, playbooks: p, jobs: j, limit: 12) }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            hits = []
            elsewhere = []
            return
        }
        searching = true
        defer { searching = false }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        elsewhere = await Self.find(q, boards.boards, inbox.events, pro.playbooks, automations.jobs)
        guard !Task.isCancelled else { return }
        let local = chats.rows.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.preview.localizedCaseInsensitiveContains(q)
        }
        .compactMap {
            SearchHit(["session_id": .string($0.id), "title": .string($0.title), "snippet": .string($0.preview)])
        }
        hits = local
        guard let api = app.api, let remote = try? await api.searchSessions(q), !Task.isCancelled else { return }
        var seen = Set(local.map(\.sessionID))
        var out = local
        for h in remote where seen.insert(h.sessionID).inserted { out.append(h) }
        hits = out
    }
}

private struct FoundRow: View {
    let hit: Finder.Hit
    let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(.tint)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.title).font(.headline).lineLimit(1)
                    if !hit.detail.isEmpty {
                        Text(hit.detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .foregroundStyle(.primary)
    }

    private var icon: String {
        switch hit.place {
        case .board: "square.grid.2x2.fill"
        case .result: "tray.full.fill"
        case .playbook: "bolt.fill"
        case .automation: "clock.fill"
        }
    }
}

/// Narrows the list to what matters right now.
enum ChatFilter: String, CaseIterable, Identifiable {
    case all, unread, working, pinned, scheduled, elsewhere

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .unread: "New"
        case .working: "Working"
        case .pinned: "Pinned"
        case .scheduled: "Scheduled"
        case .elsewhere: "Other apps"
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full.fill"
        case .unread: "sparkles"
        case .working: WorkKind.other.symbol
        case .pinned: "pin.fill"
        case .scheduled: "clock.fill"
        case .elsewhere: "bubble.left.and.text.bubble.right.fill"
        }
    }

    var empty: String {
        switch self {
        case .all: "No chats yet"
        case .unread: "Nothing new. You’ve seen every result."
        case .working: "Hermes isn’t working on anything."
        case .pinned: "Swipe a chat to the right to pin it."
        case .scheduled: "Results of automations collect here."
        case .elsewhere: "Chats from Telegram, Discord and other apps collect here."
        }
    }

    @MainActor func matches(_ r: SessionRow, _ inbox: InboxModel, _ app: AppModel) -> Bool {
        switch self {
        case .all: true
        case .unread: inbox.unreadSessions.contains(r.id)
        case .working: r.isActive
        case .pinned: r.pinned
        case .scheduled: ChatLook.source(r) == .scheduled
        case .elsewhere: ChatLook.source(r) == .elsewhere
        }
    }
}

private struct FilterBar: View {
    @Binding var filter: ChatFilter
    @Environment(ChatsModel.self) private var chats
    @Environment(InboxModel.self) private var inbox
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(ChatFilter.allCases) { f in
                    let n = f == .all ? 0 : chats.rows.count { f.matches($0, inbox, app) }
                    if f == .all || n > 0 || f == filter {
                        Button {
                            Haptics.tap()
                            filter = f
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: f.symbol).imageScale(.small)
                                Text(f.title)
                                if n > 0 { Text("\(n)").monospacedDigit().opacity(0.7) }
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 38)
                            .foregroundStyle(filter == f ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .background(
                                filter == f ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.secondarySystemBackground)),
                                in: .capsule)
                        }
                        .buttonStyle(Pressable())
                        .accessibilityAddTraits(filter == f ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
    }
}

struct ChatGroup: Identifiable {
    var id: String { title }
    var title: String, rows: [SessionRow]

    static func make(_ rows: [SessionRow], now: Date = .now) -> [ChatGroup] {
        let cal = Calendar.current
        var groups: [(String, [SessionRow])] = []
        func add(_ t: String, _ r: SessionRow) {
            if let i = groups.firstIndex(where: { $0.0 == t }) {
                groups[i].1.append(r)
            } else {
                groups.append((t, [r]))
            }
        }
        for r in rows where r.pinned { add("Pinned", r) }
        for r in rows where !r.pinned {
            if cal.isDateInToday(r.lastActive) {
                add("Today", r)
            } else if cal.isDateInYesterday(r.lastActive) {
                add("Yesterday", r)
            } else if now.timeIntervalSince(r.lastActive) < 7 * 86400 {
                add("This week", r)
            } else if cal.isDate(r.lastActive, equalTo: now, toGranularity: .year) {
                add(r.lastActive.formatted(.dateTime.month(.wide)), r)
            } else {
                add(r.lastActive.formatted(.dateTime.year()), r)
            }
        }
        return groups.map { ChatGroup(title: $0.0, rows: $0.1) }
    }
}

/// What a chat is about, read from its title, so the list can be scanned without reading.
enum ChatLook {
    enum Source { case mine, scheduled, elsewhere }

    static func source(_ r: SessionRow) -> Source {
        let s = r.source.lowercased()
        if s.contains("cron") || s == "heartbeat" { return .scheduled }
        return ["", "gui", "local", "tui", "cli", "webapp", "desktop", "subagent"].contains(s) ? .mine : .elsewhere
    }

    static func of(_ r: SessionRow) -> (symbol: String, tint: String) {
        switch source(r) {
        case .scheduled: return ("clock.fill", "orange")
        case .elsewhere:
            let s = r.source.lowercased()
            if s.contains("mail") { return ("envelope.fill", "blue") }
            return ("paperplane.fill", "teal")
        case .mine: break
        }
        let t = r.title.lowercased()
        let topics: [([String], String, String)] = [
            (["dashboard", "board", "track"], "square.grid.2x2.fill", "purple"),
            (["fix", "bug", "code", "build", "test", "deploy", "refactor", "script", "app"], "hammer.fill", "green"),
            (["job", "résumé", "resume", "apply", "interview", "career"], "briefcase.fill", "blue"),
            (["trip", "travel", "flight", "hotel", "weekend", "plan a"], "airplane", "teal"),
            (["price", "buy", "deal", "shop", "cheap", "compare"], "tag.fill", "green"),
            (["email", "mail", "reply", "message", "write"], "envelope.fill", "blue"),
            (["research", "find", "search", "look up", "summar", "read"], "magnifyingglass", "indigo"),
            (["money", "budget", "invoice", "tax", "spend", "bill"], "dollarsign.circle.fill", "mint"),
            (["photo", "image", "picture", "logo", "design", "draw"], "paintbrush.pointed.fill", "pink"),
            (["health", "workout", "sleep", "diet", "meal", "recipe"], "heart.fill", "pink"),
            (["file", "folder", "clean", "backup", "computer", "install"], "externaldrive.fill", "gray"),
            (["news", "brief", "morning", "weather"], "newspaper.fill", "orange"),
        ]
        let words = Set(t.split { !$0.isLetter }.map(String.init))
        for (keys, symbol, tint) in topics
        where keys.contains(where: { k in k.contains(" ") ? t.contains(k) : words.contains { $0.hasPrefix(k) } }) {
            return (symbol, tint)
        }
        return ("bubble.left.fill", "indigo")
    }
}

struct ChatListRow: View {
    let row: SessionRow
    let unread: Bool
    let store: ChatStore?
    @Environment(\.dynamicTypeSize) private var size
    @Environment(ChatsModel.self) private var chats

    var body: some View {
        let live = store?.transcript.live
        let look = ChatLook.of(row)
        HStack(alignment: .top, spacing: 14) {
            if !size.isAccessibilitySize {
                Image(systemName: look.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(board: look.tint))
                    .frame(width: 44, height: 44)
                    .background(Color(board: look.tint).opacity(0.15), in: .rect(cornerRadius: 14))
                    .overlay(alignment: .topTrailing) {
                        if unread {
                            Circle()
                                .fill(.tint)
                                .stroke(Color(.systemBackground), lineWidth: 2)
                                .frame(width: 14, height: 14)
                                .offset(x: 4, y: -4)
                        }
                    }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Ticking {
                    TitleAndDate(
                        title: row.title, date: row.isActive ? "" : row.lastActive.relative,
                        bold: unread || row.isActive)
                }
                if let live, live.waiting {
                    pill("Needs you", "hand.raised.fill", .orange)
                } else if row.isActive {
                    let state = chats.state(row)
                    pill(
                        state.text ?? "Checking…",
                        state.isWorking
                            ? live?.kind?.symbol ?? WorkKind.other.symbol
                            : state == .checking ? "ellipsis.circle" : "pause.circle",
                        state.isWorking ? .blue : .secondary)
                } else if !row.preview.isEmpty, row.preview != row.title {
                    Text(row.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.isActive ? chats.state(row).text ?? "" : unread ? "New" : "")
    }

    private func pill(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.footnote.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
    }
}
