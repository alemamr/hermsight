import HermsightKit
import SwiftUI

struct BoardScreen: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(BoardsModel.self) private var boards
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var asking = false
    @State private var question = ""
    @State private var tool: Tool?
    @State private var exporting = false
    @Environment(ProModel.self) private var pro
    private enum Tool: String, Identifiable {
        case alerts, history, goals
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            if let b = boards.board(id) {
                VStack(alignment: .leading, spacing: 16) {
                    if !b.summary.isEmpty {
                        Text(b.summary)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                    if let c = boards.changes[id], c.count > 0 {
                        HStack {
                            Label(
                                "\(c.count) change\(c.count == 1 ? "" : "s") since you last looked",
                                systemImage: "sparkles"
                            )
                            .font(.subheadline.weight(.medium))
                            Spacer()
                            Button("Got it") { withAnimation { boards.clearChanges(id) } }.font(.subheadline)
                        }
                        .padding(12).background(Color(board: b.accent).opacity(0.14), in: .rect(cornerRadius: 14))
                    }
                    ForEach(b.widgets) { w in
                        WidgetCard(widget: w, boardID: id, accent: Color(board: b.accent), changes: boards.changes[id])
                    }
                    ForEach(pro.goals(for: id).prefix(3)) { g in
                        GoalRow(goal: g)
                            .padding(16)
                            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                    }
                    BoardFooter(board: b)
                }
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .overlay {
            if boards.board(id) == nil {
                ContentUnavailableView(
                    "Board not found", systemImage: "square.grid.2x2",
                    description: Text("It may have been removed on your computer."))
            }
        }
        .navigationTitle(boards.board(id)?.title ?? "Board").navigationBarTitleDisplayMode(.inline)
        .refreshable { await boards.refresh() }
        .toolbar {
            if let b = boards.board(id) {
                ToolbarItem(placement: .primaryAction) {
                    Button("Ask about this board", systemImage: "bubble.left") { asking = true }
                }
                ToolbarItem(placement: .secondaryAction) { Button("Alerts", systemImage: "bell") { tool = .alerts } }
                ToolbarItem(placement: .secondaryAction) {
                    Button("History", systemImage: "clock.arrow.circlepath") { tool = .history }
                }
                ToolbarItem(placement: .secondaryAction) { Button("Goals", systemImage: "target") { tool = .goals } }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Export", systemImage: "square.and.arrow.up") { exporting = true }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Update now", systemImage: "arrow.clockwise") { Task { await boards.refreshNow(b) } }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button(boards.isPinned(id) ? "Unpin" : "Pin to top", systemImage: "pin") { boards.togglePin(id) }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Delete board", systemImage: "trash", role: .destructive) { deleting = true }
                }
            }
        }
        .navigationDestination(item: $tool) { t in
            switch t {
            case .alerts: AlertsView(boardID: id)
            case .history: HistoryView(boardID: id)
            case .goals: GoalsView(boardID: id)
            }
        }
        .sheet(isPresented: $exporting) { if let b = boards.board(id) { ExportView(board: b) } }
        .alert("Ask about this board", isPresented: $asking) {
            TextField("For example, what should I do next?", text: $question)
            Button("Cancel", role: .cancel) {}
            Button("Ask") {
                let q = question.trimmingCharacters(in: .whitespaces)
                question = ""
                if !q.isEmpty {
                    app.newChat(draft: "About my dashboard at \(BoardPrompts.directory)/\(id).json: \(q)", send: true)
                }
            }
        }
        .confirmationDialog("Delete this board?", isPresented: $deleting, titleVisibility: .visible) {
            if let b = boards.board(id) {
                Button("Delete board and its schedule", role: .destructive) {
                    Task {
                        await app.attempt {
                            try await boards.delete(b)
                            dismiss()
                        }
                    }
                }
            }
        } message: {
            Text("The board file and the automation that updates it are removed from your computer.")
        }
        .task {
            boards.markSeen(id)
            app.visibleChat = nil
            while !Task.isCancelled {
                // A board's update runs on the computer with nothing to listen for, so look often while it's open.
                try? await Task.sleep(for: .seconds(15))
                await boards.refresh()
            }
        }
        .onDisappear {
            boards.markSeen(id)
            boards.clearChanges(id)
        }
    }
}

struct BoardFooter: View {
    let board: Board
    @Environment(BoardsModel.self) private var boards
    @Environment(AutomationsModel.self) private var automations
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let u = board.updatedAt {
                Ticking {
                    Label("Updated \(u.relative)", systemImage: board.isStale() ? "exclamationmark.clock" : "clock")
                        .accessibilityLabel(
                            "Updated \(u.relative), \(u.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            if let j = boards.jobs(for: board.id).first {
                Ticking {
                    Text(
                        j.isPaused
                            ? "Automatic updates are paused"
                            : "Updates \(ScheduleWords.clause(j.scheduleText))" + (j.nextText().map { ", \($0)" } ?? "")
                    )
                }
                if j.failing {
                    let f = Failure(j.lastError)
                    Label(
                        "The last update didn’t work, so this may be out of date. \(f.line)"
                            + (f.next.isEmpty ? "" : " \(f.next)"),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if board.unreadable > 0 {
                Text("\(board.unreadable) part\(board.unreadable == 1 ? "" : "s") of this board couldn’t be shown.")
            }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
    }
}
