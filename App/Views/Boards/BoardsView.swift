import HermsightKit
import SwiftUI

struct BoardsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(BoardsModel.self) private var boards
    @State private var creating = false
    @State private var making: BoardIdeas.Idea?
    @State private var allIdeas = false

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.boardPath) {
            ScrollView {
                let columns = [GridItem(.adaptive(minimum: 320), spacing: 14)]
                LazyVGrid(columns: columns, spacing: 14) {
                    // One list with one id for each tile. A board being built and the board it becomes must never
                    // share an id here, or the grid keeps drawing the old tile.
                    ForEach(boards.tiles) { tile in
                        switch tile {
                        case .building(let p): PendingTile(p: p)
                        case .board(let b):
                            NavigationLink(value: b.id) {
                                BoardTile(
                                    board: b, changes: boards.changes[b.id]?.count ?? 0, pinned: boards.isPinned(b.id),
                                    failing: boards.jobs(for: b.id).first?.failing == true)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(boards.isPinned(b.id) ? "Unpin" : "Pin to top", systemImage: "pin") {
                                    boards.togglePin(b.id)
                                }
                                Button("Update now", systemImage: "arrow.clockwise") {
                                    Task { await boards.refreshNow(b) }
                                }
                            }
                        }
                    }
                }
                .padding(16)
                let ideas = boards.ideas
                if !ideas.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Suggested").font(.title3.weight(.semibold))
                            Text("Automations that report again and again. A board shows what they found at a glance.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(allIdeas ? ideas : Array(ideas.prefix(3))) { i in
                                IdeaTile(idea: i) { making = i }
                            }
                        }
                        if ideas.count > 3, !allIdeas {
                            Button("Show \(ideas.count - 3) more") { withAnimation { allIdeas = true } }
                                .font(.subheadline)
                                .frame(minHeight: 44)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
            }
            .background(Color(.systemGroupedBackground))
            .overlay { placeholder }
            .navigationTitle("Boards")
            .safeAreaInset(edge: .bottom, spacing: 0) { ConnectionBar() }
            .refreshable { await boards.refresh() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("New board", systemImage: "plus") { creating = true }
                }
            }
            .navigationDestination(for: String.self) { BoardScreen(id: $0) }
            .sheet(isPresented: $creating) { NewBoardView() }
            .sheet(item: $making) { BoardFromJob(idea: $0) }
            .task { if app.automations.jobs.isEmpty { await app.automations.refresh() } }
            // Boards change on the computer with no signal to listen for, so look again while this screen is open.
            .task {
                while !Task.isCancelled {
                    await boards.refresh()
                    try? await Task.sleep(for: .seconds(45))
                }
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if boards.boards.isEmpty && boards.waiting.isEmpty && boards.ideas.isEmpty {
            if boards.isLoading {
                ProgressView()
            } else if let e = boards.error {
                ContentUnavailableView {
                    Label("Couldn’t load boards", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(e)
                } actions: {
                    Button("Try again") { Task { await boards.refresh() } }
                }
            } else {
                ContentUnavailableView {
                    Label("No boards yet", systemImage: "square.grid.2x2")
                } description: {
                    Text(
                        "A board is a page Hermes keeps up to date for you, like your job search, prices or a project.")
                } actions: {
                    Button("Make a board") { creating = true }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct BoardTile: View {
    let board: Board
    let changes: Int
    var pinned = false
    /// The automation that keeps it current failed last time, so what it shows may be out of date.
    var failing = false
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: UIImage(systemName: board.icon) == nil ? "square.grid.2x2" : board.icon)
                    .font(.headline)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .foregroundStyle(Color(board: board.accent))
                    .frame(width: 34, height: 34)
                    .background(Color(board: board.accent).opacity(0.15), in: .rect(cornerRadius: 10))
                // Two lines before it is cut, and the "new" count never takes its room.
                Text(board.title)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                }
                if changes > 0 {
                    Text("\(changes) new")
                        .font(.caption.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(board: board.accent), in: .capsule)
                        .foregroundStyle(.white)
                }
            }
            let stats = Array(board.stats.prefix(3))
            if !stats.isEmpty {
                (size.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 16))) {
                        ForEach(stats) { s in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.value)
                                    .font(.title3.weight(.semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                Text(s.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
            }
            if !board.summary.isEmpty {
                Text(board.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let u = board.updatedAt {
                Ticking {
                    Label("Updated \(u.relative)", systemImage: board.isStale() ? "exclamationmark.clock" : "clock")
                        .font(.caption)
                        .foregroundStyle(board.isStale() ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
            }
            if failing {
                Label("The last update didn’t work", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}

/// An automation that could have a board, with one tap to make it.
private struct IdeaTile: View {
    let idea: BoardIdeas.Idea
    let make: () -> Void
    @Environment(BoardsModel.self) private var boards
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: idea.icon)
                .font(.headline)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(Color(board: idea.accent))
                .frame(width: 34, height: 34)
                .background(Color(board: idea.accent).opacity(0.15), in: .rect(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(idea.job.displayName).font(.headline).lineLimit(2)
                Text(idea.job.scheduleText).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Make a board", action: make)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .font(.subheadline.weight(.semibold))
                .accessibilityLabel("Make a board for \(idea.job.displayName)")
            Button("Don’t suggest \(idea.job.displayName)", systemImage: "xmark") {
                withAnimation { boards.turnDown(idea) }
            }
            .labelStyle(.iconOnly)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 44)
            .contentShape(.rect)
            .buttonStyle(.plain)
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }
}

/// Name it, say how often to update it, and Hermes builds it from what the automation has reported.
struct BoardFromJob: View {
    let idea: BoardIdeas.Idea
    @Environment(\.dismiss) private var dismiss
    @Environment(BoardsModel.self) private var boards
    @State private var title: String
    @State private var schedule: String
    @State private var busy = false
    @State private var error: String?

    init(idea: BoardIdeas.Idea) {
        self.idea = idea
        _title = State(initialValue: idea.job.displayName)
        _schedule = State(initialValue: idea.schedule)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Name", text: $title) }
                Section {
                    LabeledContent("Automation", value: idea.job.name)
                    LabeledContent("Runs", value: idea.job.scheduleText)
                } header: {
                    Text("Built from")
                } footer: {
                    Text("Hermes reads what this automation has reported so far and lays it out as a page.")
                }
                Section {
                    SchedulePicker(schedule: $schedule, allowNever: true)
                } header: {
                    Text("Update the board")
                } footer: {
                    Text(
                        "Each update is a normal Hermes run on your computer, so an hour or more apart is plenty. The automation itself keeps its own schedule."
                    )
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Board from an automation").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }
                        .disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func create() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await boards.create(from: idea, title: title.trimmingCharacters(in: .whitespaces), schedule: schedule)
            Haptics.success()
            dismiss()
        } catch { self.error = error.friendly }
    }
}

/// A board Hermes is still building: what it is doing, for how long, and whether anything is wrong. Tapping it
/// opens everything that can be done about it.
private struct PendingTile: View {
    let p: BoardsModel.Pending
    @Environment(AppModel.self) private var app
    @Environment(BoardsModel.self) private var boards
    @State private var open = false
    @State private var removing = false

    var body: some View {
        // The state depends on the clock as well as on Hermes, so it is looked at again as time passes.
        TimelineView(.periodic(from: .now, by: 15)) { time in
            let facts = boards.facts(p)
            let build = BoardBuild(facts, now: time.date)
            Button {
                open = true
            } label: {
                HStack(spacing: 12) {
                    BuildGlyph(build: build)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.headline)
                        Text(build.headline).font(.subheadline).foregroundStyle(.secondary)
                        if build.isTicking {
                            Text("Started \(Text(p.createdAt, style: .relative)) ago")
                                .font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                        } else if build.isProblem {
                            Text("Tap for what you can do").font(.caption).foregroundStyle(.tint)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .contextMenu {
                // A menu draws its own rows, so these are plain; the page behind the tile has the same choices.
                ForEach(build.actions, id: \.self) { a in
                    switch a {
                    case .watch, .answer:
                        Button(BuildActions.name(a, running: facts.running), systemImage: "text.bubble") {
                            app.openChat(boards.chat(for: p).id)
                        }
                    case .retry:
                        Button(BuildActions.name(a, running: facts.running), systemImage: "arrow.clockwise") {
                            Task { await boards.retry(p) }
                        }
                    case .ask:
                        Button(BuildActions.name(a, running: facts.running), systemImage: "questionmark.bubble") {
                            Task { await boards.askWhy(p) }
                        }
                    case .remove:
                        Button(BuildActions.name(a, running: facts.running), systemImage: "xmark", role: .destructive) {
                            removing = true
                        }
                    }
                }
            }
            .removes(p, running: facts.running, asking: $removing)
            // Hermes has stopped: look for the board now, so "nothing was saved" is said only once it is true.
            .task(id: !facts.running && facts.reply != nil && !facts.checked) {
                if !facts.running, facts.reply != nil, !facts.checked { await boards.settle(p.id) }
            }
        }
        .sheet(isPresented: $open) { BuildSheet(p: p) }
    }
}

private struct BuildGlyph: View {
    let build: BoardBuild
    var body: some View {
        switch build.phase {
        case .working, .slow: ProgressView()
        case .needsYou: Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint)
        case .offline: Image(systemName: "wifi.slash").foregroundStyle(.secondary)
        case .failed, .lost: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

/// The things that can be done about a board being built, as buttons. Used in the tile's menu and on its page.
private struct BuildActions: View {
    let p: BoardsModel.Pending
    let build: BoardBuild
    let running: Bool
    var done: () -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(BoardsModel.self) private var boards
    @State private var removing = false

    /// What each choice is called, wherever it is offered.
    static func name(_ a: BoardBuild.Action, running: Bool) -> String {
        switch a {
        case .watch: running ? "Watch it work" : "See what Hermes said"
        case .answer: "Answer Hermes"
        case .retry: "Try again"
        case .ask: "Ask Hermes what went wrong"
        case .remove: running ? "Stop and remove" : "Remove"
        }
    }

    var body: some View {
        ForEach(build.actions, id: \.self) { a in
            let name = Self.name(a, running: running)
            let main = a == build.actions.first
            switch a {
            case .watch: Button(name, systemImage: "text.bubble") { show() }.buttonStyle(ActionTile(main: main))
            case .answer:
                Button(name, systemImage: "arrowshape.turn.up.left") { show() }.buttonStyle(ActionTile(main: main))
            case .retry:
                Button(name, systemImage: "arrow.clockwise") {
                    Task { await boards.retry(p) }
                    done()
                }
                .buttonStyle(ActionTile(main: main))
            case .ask:
                Button(name, systemImage: "questionmark.bubble") {
                    Task { await boards.askWhy(p) }
                    done()
                }
                .buttonStyle(ActionTile())
            case .remove:
                Button(name, systemImage: "xmark") { removing = true }
                    .buttonStyle(ActionTile(destructive: true))
                    .removes(p, running: running, asking: $removing, then: done)
            }
        }
    }

    private func show() {
        done()
        app.openChat(boards.chat(for: p).id)
    }
}

extension View {
    /// Asks before giving up on a board being built, and says what else goes with it.
    fileprivate func removes(
        _ p: BoardsModel.Pending, running: Bool, asking: Binding<Bool>, then done: @escaping () -> Void = {}
    ) -> some View {
        confirmationDialog(
            running ? "Stop building “\(p.title)”?" : "Remove “\(p.title)”?", isPresented: asking,
            titleVisibility: .visible
        ) {
            Button(running ? "Stop and remove" : "Remove", role: .destructive) {
                Task { await AppModel.shared.boards.remove(p) }
                done()
            }
        } message: {
            Text("The automation that would have kept this board up to date is removed too.")
        }
    }
}

/// One board being built, in full: where it stands, why, since when, and every way on from here.
private struct BuildSheet: View {
    let p: BoardsModel.Pending
    @Environment(BoardsModel.self) private var boards
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { time in
                let facts = boards.facts(p)
                let build = BoardBuild(facts, now: time.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            BuildGlyph(build: build).font(.title2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.title).font(.title2.weight(.semibold))
                                Text(build.headline).font(.headline).foregroundStyle(.secondary)
                            }
                        }
                        Text(build.detail).font(.body).fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent("Asked for") { Text("\(Text(p.createdAt, style: .relative)) ago") }
                            if facts.running, let d = facts.doing, !d.isEmpty, d != build.headline {
                                LabeledContent("Right now", value: d)
                            }
                        }
                        .font(.subheadline)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                        ActionGrid { BuildActions(p: p, build: build, running: facts.running) { dismiss() } }
                    }
                    .padding()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Building a board").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        // Once the board is there, this page has nothing left to say.
        .onChange(of: boards.waiting.contains { $0.id == p.id }) { _, still in if !still { dismiss() } }
    }
}
