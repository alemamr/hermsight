import Charts
import HermsightKit
import SwiftUI

struct AlertsView: View {
    var boardID: String?
    @Environment(ProModel.self) private var pro
    @Environment(BoardsModel.self) private var boards
    @Environment(PushModel.self) private var push
    @State private var editing: WatchRule?

    private var rules: [WatchRule] { boardID.map(pro.rules(for:)) ?? pro.rules }
    var body: some View {
        List {
            Section {
                ForEach(rules) { r in
                    Button {
                        editing = r
                    } label: {
                        LabeledContent {
                            Text(r.enabled ? "" : "Off").foregroundStyle(.secondary)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RuleText.describe(r, boards.board(r.board))).multilineTextAlignment(.leading)
                                if boardID == nil {
                                    Text(r.boardTitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .tint(.primary)
                    .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { pro.delete(r) } }
                }
                if let b = boardID.flatMap(boards.board) {
                    Button("Add an alert", systemImage: "plus") {
                        editing = WatchRule(board: b.id, boardTitle: b.title, kind: .newItem)
                    }
                }
            } footer: {
                if pro.macIsWatching {
                    Text(
                        "Your computer checks every few seconds and sends the alert, even while this iPhone is asleep.")
                } else {
                    Text(
                        "Checked whenever Hermsight refreshes. With the push add-on on your computer (Settings, Notifications) alerts are instant."
                    )
                }
            }
            if push.permission == .notAsked {
                Section { Button("Turn on notifications") { Task { await push.ask() } } }
            }
        }
        .overlay {
            if rules.isEmpty && boardID == nil {
                ContentUnavailableView(
                    "No alerts", systemImage: "bell",
                    description: Text("Open a board, then choose Alerts from its menu."))
            }
        }
        .navigationTitle("Alerts").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { RuleEditor(rule: $0) }
    }
}

enum RuleText {
    static func describe(_ r: WatchRule, _ b: Board?) -> String {
        let f = b.map(BoardFacts.init)
        let group = f?.groups[r.widget]
        let column =
            group?.columns.first { $0.key == r.field }?.label ?? (r.field == "value" ? "" : r.field.capitalized)
        let what =
            r.item.isEmpty
            ? (column.isEmpty ? "Any value" : "Any \(column.lowercased())")
            : (group?.items[r.item]?.title ?? r.item) + (column.isEmpty ? "" : "’s \(column.lowercased())")
        let n = r.number.formatted(.number.precision(.fractionLength(0...2)))
        switch r.kind {
        case .newItem: return group.map { $0.title.isEmpty ? "Something new" : "New in \($0.title)" } ?? "Something new"
        case .equals: return "\(what) becomes \(r.value)"
        case .below: return "\(what) drops below \(n)"
        case .above: return "\(what) rises above \(n)"
        case .changed: return r.widget.isEmpty ? "Anything changes" : "\(group?.title ?? "This part") changes"
        case .stale: return "Not updated for \(n) hours"
        }
    }
}

struct RuleEditor: View {
    @State var rule: WatchRule
    @Environment(ProModel.self) private var pro
    @Environment(BoardsModel.self) private var boards
    @Environment(\.dismiss) private var dismiss
    init(rule: WatchRule) { _rule = State(initialValue: rule) }

    private struct Target: Hashable { var widget: String, item: String, field: String, label: String }
    private var board: Board? { boards.board(rule.board) }
    private var facts: BoardFacts? { board.map(BoardFacts.init) }
    private var kinds: [WatchRule.Kind] {
        WatchRule.Kind.allCases.filter { k in
            switch k {
            case .equals: !statuses.isEmpty
            case .below, .above: !numbers.isEmpty
            default: true
            }
        }
    }

    private var numbers: [Target] {
        guard let f = facts else { return [] }
        return f.order.flatMap { w -> [Target] in
            guard let g = f.groups[w] else { return [] }
            if g.kind == "stats" || g.kind == "progress" {
                return g.order.filter { BoardFacts.number(g.items[$0]?.fields["value"]) != nil }.map {
                    Target(widget: w, item: $0, field: "value", label: $0)
                }
            }
            return g.columns.filter { [.money, .number].contains($0.kind) }
                .map {
                    Target(
                        widget: w, item: "", field: $0.key,
                        label: "\($0.label) in \(g.title.isEmpty ? "the table" : g.title)")
                }
        }
    }

    private var statuses: [Target] {
        guard let f = facts else { return [] }
        return f.order.flatMap { w in
            f.groups[w]!.columns.filter { $0.kind == .status }.map {
                Target(
                    widget: w, item: "", field: $0.key,
                    label: "\($0.label) in \(f.groups[w]!.title.isEmpty ? "the table" : f.groups[w]!.title)")
            }
        }
    }

    private var values: [String] {
        guard let b = board, let w = b.widgets.first(where: { $0.id == rule.widget }) else { return [] }
        switch w.content {
        case .table(let t), .kanban(let t, _):
            return Array(Set((t.options[rule.field] ?? []) + t.rows.map { $0.text(rule.field) }))
                .filter { !$0.isEmpty }
                .sorted()
        default: return []
        }
    }

    private var ready: Bool {
        switch rule.kind {
        case .equals: !rule.value.isEmpty && !rule.field.isEmpty
        case .below, .above: !rule.field.isEmpty
        case .stale: rule.number > 0
        default: true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Tell me when", selection: $rule.kind) {
                        ForEach(kinds, id: \.self) { Text(name($0)).tag($0) }
                    }
                    switch rule.kind {
                    case .below, .above:
                        targetPicker(numbers)
                        TextField("Amount", value: $rule.number, format: .number).keyboardType(.numbersAndPunctuation)
                    case .equals:
                        targetPicker(statuses)
                        Picker("Becomes", selection: $rule.value) {
                            Text("Choose").tag("")
                            ForEach(values, id: \.self) { Text($0).tag($0) }
                        }
                    case .stale:
                        Stepper(
                            "\(rule.number.clampedInt) hours", value: $rule.number, in: 1...336,
                            step: rule.number < 24 ? 1 : 12)
                    case .newItem, .changed:
                        Picker("Where", selection: $rule.widget) {
                            Text("Anywhere on the board").tag("")
                            ForEach(places, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                } footer: {
                    Text("You’re told once, at the moment it happens. Changes you make yourself are ignored.")
                }
                Section { Toggle("On", isOn: $rule.enabled) }
                if pro.rules.contains(where: { $0.id == rule.id }) {
                    Section {
                        Button("Delete alert", role: .destructive) {
                            pro.delete(rule)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Alert").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        pro.save(rule)
                        Haptics.success()
                        dismiss()
                    }.disabled(!ready)
                }
            }
            .onChange(of: rule.kind) { _, k in
                rule.widget = ""
                rule.item = ""
                rule.field = ""
                rule.value = ""
                rule.number = k == .stale ? 24 : 0
                if k == .below || k == .above { pick(numbers.first) } else if k == .equals { pick(statuses.first) }
            }
        }
        .presentationDetents([.medium, .large]).presentationBackground(Color(.systemGroupedBackground))
    }

    private func targetPicker(_ t: [Target]) -> some View {
        Picker(
            "Value",
            selection: Binding(
                get: { t.first { $0.widget == rule.widget && $0.item == rule.item && $0.field == rule.field } },
                set: { pick($0) })
        ) { ForEach(t, id: \.self) { Text($0.label).tag(Optional($0)) } }
    }

    private func pick(_ t: Target?) {
        guard let t else { return }
        rule.widget = t.widget
        rule.item = t.item
        rule.field = t.field
        rule.value = ""
        if let v = BoardFacts.number(facts?.groups[t.widget]?.items[t.item]?.fields["value"]), rule.number == 0 {
            rule.number = v
        }
    }

    private var places: [(String, String)] {
        (facts?.order ?? []).compactMap { w in
            facts?.groups[w].flatMap { g in
                (rule.kind == .changed || ["rows", "list", "checklist"].contains(g.kind)) && !g.title.isEmpty
                    ? (w, g.title) : nil
            }
        }
    }

    private func name(_ k: WatchRule.Kind) -> String {
        switch k {
        case .newItem: "Something new appears"
        case .equals: "A status becomes"
        case .below: "A number drops below"
        case .above: "A number rises above"
        case .changed: "Anything changes"
        case .stale: "It stops updating"
        }
    }
}
