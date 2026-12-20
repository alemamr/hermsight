import HermsightKit
import SwiftUI

private struct StatusPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(status: text).opacity(0.16), in: .capsule).foregroundStyle(.primary)
            .overlay(alignment: .leading) { Circle().fill(Color(status: text)).frame(width: 0, height: 0) }
    }
}

private struct CellView: View {
    let column: BoardWidget.Column, value: JSONValue
    var body: some View {
        switch column.kind {
        case .status: StatusPill(text: value.display)
        case .money:
            Text(
                value.number.map {
                    $0.formatted(
                        .currency(code: Locale.current.currency?.identifier ?? "USD").precision(.fractionLength(0...2)))
                } ?? value.display
            )
            .monospacedDigit()
        case .number: Text(value.number.map { $0.formatted() } ?? value.display).monospacedDigit()
        case .date:
            Text(HermesDate.parse(value).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? value.display)
        case .link, .text: Text(value.display)
        }
    }
}

struct RowList: View {
    let table: BoardWidget.Table, boardID: String, widgetID: String
    let changes: BoardChanges?
    @State private var all = false
    @State private var sortKey: String?
    @State private var detail: BoardWidget.Row?
    @State private var shown: [BoardWidget.Row] = []

    private var sorted: [BoardWidget.Row] {
        guard let k = sortKey else { return table.rows }
        return table.rows.sorted { a, b in
            if let x = a.cells[k]?.number, let y = b.cells[k]?.number { return x < y }
            return a.text(k).localizedStandardCompare(b.text(k)) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if table.rows.count > 3 {
                Menu {
                    Button("Original order") { sortKey = nil }
                    ForEach(table.columns) { c in Button(c.label) { sortKey = c.key } }
                } label: {
                    Label(
                        sortKey.flatMap { k in table.columns.first { $0.key == k }?.label } ?? "Sort",
                        systemImage: "arrow.up.arrow.down"
                    )
                    .font(.footnote)
                }
                .frame(minHeight: 32)
            }
            ForEach(all ? shown : Array(shown.prefix(8))) { r in
                Button {
                    detail = r
                } label: {
                    TableRow(
                        table: table, row: r, isNew: changes?.added.contains(widgetID + "/" + r.id) ?? false,
                        changed: changes?.changed.contains(widgetID + "/" + r.id) ?? false)
                }
                .buttonStyle(.plain)
                if r.id != shown.last?.id { Divider() }
            }
            if shown.count > 8 {
                Button(all ? "Show fewer" : "Show all \(shown.count)") { withAnimation { all.toggle() } }
                    .font(.subheadline)
                    .padding(.top, 8)
            }
            if table.rows.isEmpty { Text("Nothing here yet").font(.subheadline).foregroundStyle(.secondary) }
        }
        .task(id: sortKey) { shown = sorted }
        .onChange(of: table) { shown = sorted }
        .sheet(item: $detail) { RowDetail(table: table, rowID: $0.id, boardID: boardID, widgetID: widgetID) }
    }
}

private struct TableRow: View {
    let table: BoardWidget.Table, row: BoardWidget.Row
    let isNew: Bool, changed: Bool
    var body: some View {
        let cols = table.columns
        let first = cols[0]
        let second = cols.dropFirst().first { $0.kind == .text && !row.text($0.key).isEmpty }
        let side = cols.dropFirst().first { [.status, .money, .number].contains($0.kind) && !row.text($0.key).isEmpty }
        HStack(alignment: .center, spacing: 10) {
            if isNew || changed {
                Circle()
                    .fill(.tint)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel(isNew ? "New" : "Changed")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.text(first.key)).font(.body.weight(.medium)).lineLimit(2)
                if let second {
                    Text(row.text(second.key))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let side { CellView(column: side, value: row.cells[side.key] ?? .null).font(.subheadline) }
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10).frame(minHeight: 44).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct RowDetail: View {
    let table: BoardWidget.Table, rowID: String, boardID: String, widgetID: String
    @Environment(BoardsModel.self) private var boards
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(ProModel.self) private var pro
    @State private var event: Event?
    private struct Event: Identifiable {
        var id: Date { date }
        var date: Date, allDay: Bool
    }

    private var row: BoardWidget.Row? {
        for w in boards.board(boardID)?.widgets ?? [] where w.id == widgetID {
            switch w.content {
            case .table(let t), .kanban(let t, _): return t.rows.first { $0.id == rowID }
            default: break
            }
        }
        return table.rows.first { $0.id == rowID }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let row {
                    Section {
                        ForEach(table.columns) { c in
                            let v = row.cells[c.key] ?? .null
                            if table.editable.contains(c.key), let opts = table.options[c.key], !opts.isEmpty {
                                Picker(
                                    c.label,
                                    selection: Binding(
                                        get: { v.display },
                                        set: {
                                            boards.edit(
                                                boardID, widget: widgetID, item: rowID, field: c.key, value: .string($0)
                                            )
                                            Haptics.tap()
                                        })
                                ) {
                                    if !opts.contains(v.display) {
                                        Text(v.display.isEmpty ? "None" : v.display).tag(v.display)
                                    }
                                    ForEach(opts, id: \.self) { Text($0).tag($0) }
                                }
                            } else if c.kind == .link, let u = BoardLink.url(v.display) {
                                Link(destination: u) { Label("Open \(c.label.lowercased())", systemImage: "safari") }
                            } else if c.kind == .date, let d = HermesDate.parse(v) {
                                Button {
                                    event = Event(date: d, allDay: HermesDate.isDateOnly(v))
                                } label: {
                                    LabeledContent(c.label) {
                                        HStack {
                                            CellView(column: c, value: v)
                                            Image(systemName: "calendar.badge.plus").foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .tint(.primary)
                                .accessibilityHint("Adds it to your calendar")
                            } else if !v.display.isEmpty {
                                LabeledContent(c.label) {
                                    CellView(column: c, value: v)
                                        .multilineTextAlignment(.trailing)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    } footer: {
                        if !table.editable.isEmpty {
                            Text("Changes are saved to your computer, and Hermes picks them up at the next update.")
                        }
                    }
                    Section {
                        Button("Ask Hermes about this", systemImage: "bubble.left") {
                            let what = table.columns.map { "\($0.label): \(row.text($0.key))" }.joined(separator: ", ")
                            dismiss()
                            app.newChat(draft: "About this item on my dashboard (\(what)): ")
                        }
                    }
                    let past = Array(
                        pro.history(boardID)
                            .changes(widget: widgetID, item: rowID)
                            .prefix(12)
                            .enumerated())
                    if !past.isEmpty {
                        Section("History") {
                            ForEach(past, id: \.offset) { _, h in
                                LabeledContent {
                                    Ticking { Text(h.at.relative) }
                                } label: {
                                    Text(ChangeRow.describe(h.change))
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(row?.text(table.columns[0].key) ?? "Item").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
        .sheet(item: $event) { e in
            EventEditor(
                title: row?.text(table.columns[0].key) ?? "", date: e.date, allDay: e.allDay,
                notes: boards.board(boardID)?.title ?? ""
            ) { event = nil }.ignoresSafeArea()
        }
    }
}

enum BoardLink {
    static func url(_ s: String) -> URL? {
        guard let u = URL(string: s), ["https", "http"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return u
    }
}

struct Kanban: View {
    let table: BoardWidget.Table, group: String, boardID: String, widgetID: String
    let changes: BoardChanges?
    @State private var detail: BoardWidget.Row?
    @ScaledMetric(relativeTo: .subheadline) private var lane = 210.0
    private var columns: [String] {
        var out = table.options[group] ?? []
        for r in table.rows {
            let v = r.text(group)
            if !out.contains(v) { out.append(v) }
        }
        return out
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(columns, id: \.self) { c in
                    let rows = table.rows.filter { $0.text(group) == c }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Circle()
                                .fill(Color(status: c))
                                .frame(width: 8, height: 8)
                            Text(c.isEmpty ? "None" : c)
                                .font(.subheadline.weight(.semibold))
                            Text("\(rows.count)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(rows) { r in
                            Button {
                                detail = r
                            } label: {
                                KanbanCard(
                                    table: table, row: r, group: group,
                                    highlight: changes.map {
                                        $0.added.union($0.changed).contains(widgetID + "/" + r.id)
                                    } ?? false)
                            }
                            .buttonStyle(.plain)
                        }
                        if rows.isEmpty {
                            Text("Empty")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color(.tertiarySystemFill).opacity(0.5), in: .rect(cornerRadius: 12))
                        }
                    }
                    .frame(width: min(max(210, lane), 330))
                }
            }
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
        .sheet(item: $detail) { RowDetail(table: table, rowID: $0.id, boardID: boardID, widgetID: widgetID) }
    }
}

private struct KanbanCard: View {
    let table: BoardWidget.Table, row: BoardWidget.Row, group: String
    let highlight: Bool
    var body: some View {
        let text = table.columns.filter { $0.key != group && $0.kind != .link }
        VStack(alignment: .leading, spacing: 3) {
            if let a = text.first { Text(row.text(a.key)).font(.subheadline.weight(.semibold)).lineLimit(2) }
            ForEach(text.dropFirst().prefix(2)) { c in
                if !row.text(c.key).isEmpty {
                    CellView(column: c, value: row.cells[c.key] ?? .null)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        .overlay { if highlight { RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 1.5) } }
        .accessibilityElement(children: .combine)
    }
}
