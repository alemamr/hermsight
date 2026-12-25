import HermsightKit
import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.todayPath) {
            List {
                SummarySection()
                WaitingSection()
                // Hermes's browser is live and may be stuck on a sign-in, so it sits with what needs the person.
                BrowserSection()
                // What came in comes next. Suggestions and progress wait below it, never above news or an outage.
                InboxSection()
                ProgressSection()
                RunningSection()
                SuggestionsSection()
                LooseEndsSection()
                BoardsStrip()
                GoalsSection()
                UpcomingSection()
            }
            .listStyle(.insetGrouped)
            .id(app.pro.namesVersion)
            .navigationTitle(greeting)
            .safeAreaInset(edge: .bottom, spacing: 0) { ConnectionBar() }
            .refreshable { await app.refreshAll() }
            .task { await app.browser.watch(full: false) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Made for you", systemImage: "square.stack") { router.todayPath = ["made"] }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Playbooks", systemImage: "bolt") { router.playbooks = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New chat", systemImage: "square.and.pencil") { app.newChat() }
                }
            }
            .navigationDestination(for: String.self) { r in
                switch r {
                case "momentum": MomentumView()
                case "loose": LooseEndsList()
                case "brief": BriefView()
                case "goals": GoalsView()
                case "privacy": PrivacyView()
                case "made": MadeView()
                case let r where r.hasPrefix(AppModel.resultRoute):
                    ResultView(id: String(r.dropFirst(AppModel.resultRoute.count)))
                default: InboxList()
                }
            }
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}

private struct SummarySection: View {
    @Environment(ProModel.self) private var pro
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        Section {
            NavigationLink(value: "brief") {
                HStack(spacing: 14) {
                    if !size.isAccessibilitySize {
                        Image(systemName: "sun.horizon.fill")
                            .font(.title3)
                            .foregroundStyle(.orange)
                            .frame(width: 44)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your brief")
                            .font(.headline)
                        Text(pro.brief.headline)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Progress waits below what came in. Testers found it in the way when it sat above what needed them.
private struct ProgressSection: View {
    @Environment(ProModel.self) private var pro
    @AppStorage(Prefs.progress) private var progress = true
    var body: some View {
        if progress {
            Section {
                if let c = pro.celebration { CelebrationRow(celebration: c) }
                NavigationLink(value: "momentum") { MomentumCard() }
            }
        }
    }
}

private struct GoalsSection: View {
    @Environment(ProModel.self) private var pro
    var body: some View {
        let g = pro.goals
        if !g.isEmpty {
            Section("Goals") {
                ForEach(g.prefix(3)) { GoalRow(goal: $0) }
                if g.count > 3 { NavigationLink(value: "goals") { Text("All goals") } }
            }
        }
    }
}

/// A request that came as a note, shown as the question it is, with a place to answer. A sheet has to hang on the
/// row itself: on a section of a list it never opens.
private struct AskRow: View {
    let event: InboxEvent
    @Environment(AppModel.self) private var app
    @State private var answering = false
    var body: some View {
        Button {
            answering = true
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.displayTitle).font(.headline).fixedSize(horizontal: false, vertical: true)
                    // Its words as the results list shows them, never raw Markdown.
                    Text(event.kind == .cron ? event.displaySummary : event.body)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                    Text(event.wantsACode ? "Enter the code" : "Answer")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                }
            } icon: {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
            }
        }
        .tint(.primary)
        .swipeActions {
            Button("No answer needed", systemImage: "checkmark") { app.inbox.markRead(event) }
        }
        .sheet(isPresented: $answering) { ReplySheet(event: event) }
    }
}

private struct WaitingSection: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let waiting = app.waitingStores
        let asks = app.inbox.asks
        if !waiting.isEmpty || !asks.isEmpty {
            Section("Needs you") {
                // A helper can't put a question on the screen; it sends a note. Here it is treated as the
                // question it is, with a place to answer.
                ForEach(asks) { AskRow(event: $0) }
                ForEach(waiting) { s in
                    Button {
                        app.openChat(s.id)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.headline).lineLimit(1)
                                Text(summary(s.transcript.prompts.first))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        } icon: {
                            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                        }
                    }
                    .tint(.primary)
                }
            }
        }
    }

    private func summary(_ p: PendingPrompt?) -> String {
        switch p?.kind {
        case .approval: p?.plainWords ?? ""
        case .questions(let q): q.first?.text ?? "Hermes has a question"
        case .secret: "Hermes needs a password"
        case nil: ""
        }
    }
}

/// Hermes's own browser while it is in use, with a live picture. Tapping it opens the view where it can be taken over.
private struct BrowserSection: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if app.browser.status?.isInUse == true {
            Section("Browser") { BrowserCard() }
        }
    }
}

private struct RunningSection: View {
    @Environment(AppModel.self) private var app
    @Environment(ChatsModel.self) private var chats
    var body: some View {
        // What waits for an answer is listed above already.
        let rows = chats.rows.filter { $0.isActive && app.openStore($0.id)?.transcript.prompts.isEmpty != false }
        if !rows.isEmpty {
            Section("Working now") {
                ForEach(rows) { r in
                    let t = app.openStore(r.id)?.transcript
                    let live = t?.live
                    Button {
                        app.openChat(r.id)
                    } label: {
                        // Redrawn every half minute, so a turn that has gone silent stops being called working.
                        Ticking {
                            let state = chats.state(r)
                            HStack(spacing: 12) {
                                switch state {
                                case .quiet:
                                    Image(systemName: "pause.circle").foregroundStyle(.secondary).font(.title3)
                                case .checking, .idle:
                                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).font(.title3)
                                case .working:
                                    if let k = live?.kind { WorkGlyph(kind: k, live: true) } else { ProgressView() }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.title).font(.body).lineLimit(1)
                                    Text(state.text ?? "Checking…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if state.isWorking, let l = live, let line = l.planLine {
                                        ProgressView(value: Double(l.planDone), total: Double(max(l.planTotal, 1))) {
                                            Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .tint(.primary)
                }
            }
        }
    }
}

private struct InboxSection: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(AppModel.self) private var app
    var body: some View {
        // A request is under "Needs you" already, and so is a question or approval whose card is still waiting.
        // Listing it here too would make it look like one more result.
        let all = inbox.unread.filter { e in
            if e.asksForReply { return false }
            // Work handed to a helper is told by the helper's report once that has come.
            if e.handsOff, let s = e.sessionID,
                inbox.unread.contains(where: { $0.sessionID == s && $0.date > e.date && $0.id != e.id })
            {
                return false
            }
            guard e.kind == .question || e.kind == .approval, let s = e.sessionID else { return true }
            return app.openStore(s)?.transcript.prompts.isEmpty != false
        }
        // Checks that found nothing new are one line, so what did change isn't buried under them.
        let routine = all.filter(\.isRoutine)
        let unread = all.filter { !$0.isRoutine }
        Section {
            if unread.isEmpty && routine.isEmpty {
                Label("You’re all caught up", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                ForEach(unread.prefix(4)) { InboxRow(event: $0, unread: true) }
            }
            if !routine.isEmpty {
                HStack {
                    Label(
                        routine.count == 1 ? "1 check, nothing new" : "\(routine.count) checks, nothing new",
                        systemImage: "checkmark.circle"
                    )
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Mark read") { for e in routine { inbox.markRead(e) } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                .accessibilityIdentifier("today.routine")
            }
            NavigationLink(value: "inbox") {
                Text(unread.count > 4 ? "All results (\(unread.count) new)" : "All results")
            }
            if all.count > 1 {
                Button("Mark all read") { inbox.markAllRead() }
                    .font(.subheadline)
            }
        } header: {
            Text("New results")
        }
    }
}

struct InboxRow: View {
    let event: InboxEvent
    let unread: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    @State private var answering = false
    @State private var renaming = false

    private func open() {
        if let s = event.sessionID {
            app.openChat(s)
        } else if let b = event.boardID {
            app.openBoard(b)
        } else {
            app.openResult(event.id)
        }
    }

    /// An approval Hermes stopped waiting for, with no card left to answer. Hermes said no in the person's place.
    private var ranOut: Bool {
        guard event.isExpired() else { return false }
        return event.sessionID.flatMap { app.openStore($0) }?.transcript.prompts.isEmpty != false
    }

    var body: some View {
        let job = app.job(for: event)
        let ranOut = ranOut
        Button {
            if event.asksForReply, unread {
                answering = true
                return
            }
            app.inbox.markRead(event)
            if ranOut, let s = event.sessionID {
                app.chat(s).send(text: "I missed your request for approval. Please ask me again.")
                app.openChat(s)
                return
            }
            if let s = event.sessionID {
                app.openChat(s)
            } else if let b = event.boardID {
                app.openBoard(b)
            } else {
                app.openResult(event.id)
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                if !size.isAccessibilitySize {
                    Image(systemName: ranOut ? "clock.badge.xmark" : icon.0)
                        .foregroundStyle(ranOut ? .secondary : icon.1)
                        .font(.title3)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    // What the report calls itself leads, with the job it came from small beneath it.
                    let headline = event.headline
                    // A headline is a sentence, and gets the room to be read whole.
                    Ticking {
                        TitleAndDate(
                            title: ranOut ? event.expiredTitle : headline ?? shownTitle,
                            date: event.date.relative,
                            bold: unread, lines: headline == nil || ranOut ? 1 : 3)
                    }
                    if ranOut {
                        Text(event.expiredDetail).font(.subheadline).foregroundStyle(.secondary)
                        Text("Ask again").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                    } else if headline != nil {
                        Text(event.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    let summary = event.displaySummary
                    if !summary.isEmpty, !ranOut {
                        Text(summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(size.isAccessibilitySize ? 8 : 4)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(unread ? "Unread" : "")
        }
        .tint(.primary)
        .swipeActions {
            if unread { Button("Read", systemImage: "checkmark") { app.inbox.markRead(event) } }
        }
        .swipeActions(edge: .leading) {
            Button("Ask Hermes", systemImage: "bubble.left") { app.ask(about: event) }.tint(.accentColor)
        }
        // The same choices the result's own page gives, without opening it.
        .contextMenu {
            Button("Open", systemImage: "doc.text") {
                app.inbox.markRead(event)
                open()
            }
            Button("Ask Hermes about this", systemImage: "bubble.left") { app.ask(about: event) }
            if let job {
                Button("Run again", systemImage: "arrow.clockwise") { Task { await app.automations.run(job) } }
                Button("Open the automation", systemImage: "clock.arrow.2.circlepath") { app.openAutomation(job.id) }
            }
            if unread {
                Button("Mark as read", systemImage: "checkmark") { app.inbox.markRead(event) }
            } else {
                Button("Keep as new", systemImage: "tray.and.arrow.down") { app.inbox.keepAsNew(event) }
            }
            if !event.body.isEmpty {
                ShareLink(item: event.body) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            if event.jobID != nil || event.kind == .cron {
                Button("Rename", systemImage: "pencil") { renaming = true }
            }
        }
        .modifier(JobRenameAlert(job: event.title, asking: $renaming))
        .sheet(isPresented: $answering) { ReplySheet(event: event) }
    }

    /// What helpers reported is named for the chat that sent them, when that chat is known.
    private var shownTitle: String {
        guard event.isHelperReport, let s = event.sessionID, let row = app.chats.row(for: s) else {
            return event.displayTitle
        }
        return row.title
    }

    private var icon: (String, Color) {
        if event.asksForReply { return ("questionmark.bubble.fill", .orange) }
        if event.handsOff { return ("hourglass", .secondary) }
        return switch event.kind {
        case .done: ("checkmark.circle.fill", .green)
        case .failed: ("exclamationmark.triangle.fill", .red)
        case .stopped: ("stop.circle.fill", .secondary)
        case .approval: ("hand.raised.fill", .orange)
        case .question: ("questionmark.bubble.fill", .orange)
        case .cron: ("clock.fill", .blue)
        case .board: ("square.grid.2x2.fill", .purple)
        case .note: ("text.bubble.fill", .indigo)
        case .test: ("bell.fill", .blue)
        case .expired: ("clock.badge.xmark", .secondary)
        }
    }
}

/// Side by side when it fits, stacked at the accessibility text sizes.
struct TitleAndDate: View {
    let title: String, date: String, bold: Bool
    var lines = 1
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            Text(title)
                .font(bold ? .headline : .body)
                .lineLimit(size.isAccessibilitySize ? max(3, lines + 2) : lines)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(date).font(.caption).foregroundStyle(.secondary).fixedSize()
        }
    }
}

struct InboxList: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(AppModel.self) private var app
    var body: some View {
        let all = inbox.events
        List { ForEach(all) { InboxRow(event: $0, unread: inbox.isUnread($0)) } }
            .id(app.pro.namesVersion)
            .overlay {
                if all.isEmpty {
                    ContentUnavailableView(
                        "Nothing yet", systemImage: "tray",
                        description: Text("Finished tasks, scheduled runs and board updates collect here."))
                }
            }
            .navigationTitle("Results").navigationBarTitleDisplayMode(.inline)
            .toolbar { if inbox.unreadCount > 0 { Button("Mark all read") { inbox.markAllRead() } } }
            .refreshable { await app.refreshAll() }
    }
}

private struct BoardsStrip: View {
    @Environment(BoardsModel.self) private var boards
    @Environment(Router.self) private var router
    @Environment(AppModel.self) private var app
    var body: some View {
        let list = Array(boards.visible.prefix(6))
        if !list.isEmpty {
            Section("Boards") {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(list) { b in
                            Button {
                                app.openBoard(b.id)
                            } label: {
                                BoardTile(board: b, changes: boards.changes[b.id]?.count ?? 0).frame(width: 220)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
    }
}

private struct UpcomingSection: View {
    @Environment(AutomationsModel.self) private var automations
    @Environment(AppModel.self) private var app
    var body: some View {
        let next = Array(automations.upcoming.prefix(3))
        let bad = automations.failing
        if !next.isEmpty || !bad.isEmpty {
            Section("Automations") {
                ForEach(bad) { j in
                    Button {
                        app.openAutomation(j.id)
                    } label: {
                        Label("“\(j.displayName)” is failing", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                ForEach(next) { j in
                    Button {
                        app.openAutomation(j.id)
                    } label: {
                        LabeledContent {
                            // Said once and in words, never "next wk.". Read again every minute so it doesn't freeze.
                            TimelineView(.periodic(from: .now, by: 60)) { t in
                                Text(
                                    ScheduleWords.next(j.nextRun!, now: t.date).replacingOccurrences(
                                        of: "next ", with: ""))
                            }
                        } label: {
                            Label(j.displayName, systemImage: "clock").lineLimit(1)
                        }
                    }
                    .tint(.primary)
                    .renames(job: j.name)
                }
            }
        }
    }
}
