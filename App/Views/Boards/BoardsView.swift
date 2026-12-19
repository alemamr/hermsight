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
                    ForEach(boards.waiting) { PendingTile(p: $0) }
                    ForEach(boards.visible) { b in
                        NavigationLink(value: b.id) {
                            BoardTile(
                                board: b, changes: boards.changes[b.id]?.count ?? 0, pinned: boards.isPinned(b.id))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(boards.isPinned(b.id) ? "Unpin" : "Pin to top", systemImage: "pin") {
                                boards.togglePin(b.id)
                            }
                            Button("Update now", systemImage: "arrow.clockwise") { Task { await boards.refreshNow(b) } }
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
                Text(board.title).font(.headline).lineLimit(1)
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
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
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
                Label("Updated \(u.relative)", systemImage: board.isStale() ? "exclamationmark.clock" : "clock")
                    .font(.caption)
                    .foregroundStyle(board.isStale() ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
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

private struct PendingTile: View {
    let p: BoardsModel.Pending
    @Environment(AppModel.self) private var app
    @Environment(BoardsModel.self) private var boards
    /// Finished, yet no board file appeared: say so instead of spinning forever.
    private var gaveUp: Bool {
        let chat = app.chat(p.chatID)
        return Date.now.timeIntervalSince(p.createdAt) > 20 && !chat.transcript.isRunning
            && chat.transcript.items.contains {
                if case .assistant = $0.content { return true }
                return false
            }
    }

    var body: some View {
        Button {
            app.openChat(p.chatID)
        } label: {
            HStack(spacing: 12) {
                if gaveUp {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    ProgressView()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title)
                        .font(.headline)
                    Text(
                        gaveUp
                            ? "Hermes finished without saving the board. Tap to see why."
                            : "Hermes is building this. Tap to watch."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Stop waiting for it", systemImage: "xmark") { boards.dismissPending(p.id) } }
    }
}
