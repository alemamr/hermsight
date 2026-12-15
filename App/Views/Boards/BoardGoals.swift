import Charts
import HermsightKit
import SwiftUI

struct GoalsView: View {
    var boardID: String?
    @Environment(ProModel.self) private var pro
    @Environment(BoardsModel.self) private var boards
    @State private var editing: Goal?
    private var goals: [Goal] { boardID.map(pro.goals(for:)) ?? pro.goals }
    var body: some View {
        List {
            Section {
                ForEach(goals) { g in
                    Button {
                        editing = g
                    } label: {
                        GoalRow(goal: g)
                    }.tint(.primary)
                        .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { pro.delete(g) } }
                }
                if let b = boardID.flatMap(boards.board), !BoardFacts(b).metricKeys.isEmpty {
                    Button("Set a goal", systemImage: "plus") {
                        editing = Goal(
                            title: "", board: b.id, metric: BoardFacts(b).metricKeys.first ?? "", target: 5,
                            period: .week)
                    }
                }
            } footer: {
                if boardID != nil { Text("Progress comes from the board itself, so there’s nothing to log.") }
            }
        }
        .overlay {
            if goals.isEmpty && boardID == nil {
                ContentUnavailableView(
                    "No goals", systemImage: "target",
                    description: Text("Open a board, then choose Goals from its menu."))
            }
        }
        .navigationTitle("Goals").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { GoalEditor(goal: $0) }
    }
}

struct GoalRow: View {
    let goal: Goal
    @Environment(ProModel.self) private var pro
    var body: some View {
        let p = pro.progress(goal)
        let done = (p ?? 0) >= goal.target
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(goal.title).font(.body.weight(.medium)).lineLimit(2)
                Spacer(minLength: 8)
                if done {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Reached")
                }
                Text(p.map { "\(num($0)) of \(num(goal.target))" } ?? "Not on the board")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ProgressView(value: min(max((p ?? 0) / max(goal.target, 0.0001), 0), 1)).tint(done ? .green : nil)
            Text(goal.period == .week ? "This week" : goal.period == .month ? "This month" : "In total")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2).accessibilityElement(children: .combine)
    }

    private func num(_ d: Double) -> String { d.formatted(.number.precision(.fractionLength(0...1))) }
}

private struct GoalEditor: View {
    @State var goal: Goal
    @Environment(ProModel.self) private var pro
    @Environment(BoardsModel.self) private var boards
    @Environment(\.dismiss) private var dismiss
    init(goal: Goal) { _goal = State(initialValue: goal) }
    var body: some View {
        let facts = boards.board(goal.board).map(BoardFacts.init)
        NavigationStack {
            Form {
                Section("Goal") { TextField("Apply to ten jobs", text: $goal.title) }
                Section {
                    Picker("Count", selection: $goal.metric) {
                        if let facts {
                            ForEach(facts.metricKeys, id: \.self) { Text(facts.label($0)).tag($0) }
                            if !facts.metricKeys.contains(goal.metric) {
                                Text(facts.label(goal.metric)).tag(goal.metric)
                            }
                        }
                    }
                    Picker("Period", selection: $goal.period) {
                        Text("Gain each week")
                            .tag(Goal.Period.week)
                        Text("Gain each month")
                            .tag(Goal.Period.month)
                        Text("Reach in total")
                            .tag(Goal.Period.total)
                    }
                    TextField("Target", value: $goal.target, format: .number).keyboardType(.decimalPad)
                } footer: {
                    Text(
                        goal.period == .total
                            ? "Compares the number on the board with your target."
                            : "Counts how much the number grows, starting from the first update Hermsight sees in the period."
                    )
                }
                if pro.goals.contains(where: { $0.id == goal.id }) {
                    Section {
                        Button("Delete goal", role: .destructive) {
                            pro.delete(goal)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Goal").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if goal.title.trimmingCharacters(in: .whitespaces).isEmpty {
                            goal.title = facts?.label(goal.metric) ?? "Goal"
                        }
                        pro.save(goal)
                        dismiss()
                    }.disabled(goal.target <= 0 || goal.metric.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large]).presentationBackground(Color(.systemGroupedBackground))
    }
}
