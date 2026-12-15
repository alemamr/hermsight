import HermsightKit
import SwiftUI

struct WidgetCard: View {
    let widget: BoardWidget, boardID: String, accent: Color
    let changes: BoardChanges?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !widget.title.isEmpty { Text(widget.title).font(.headline).accessibilityAddTraits(.isHeader) }
            switch widget.content {
            case .stats(let s): StatsGrid(stats: s)
            case .table(let t): RowList(table: t, boardID: boardID, widgetID: widget.id, changes: changes)
            case .kanban(let t, let g):
                Kanban(table: t, group: g, boardID: boardID, widgetID: widget.id, changes: changes)
            case .chart(let c): ChartCard(chart: c, accent: accent)
            case .list(let l): EntryList(entries: l, widgetID: widget.id, changes: changes)
            case .timeline(let l): Timeline(entries: l, accent: accent)
            case .checklist(let l): Checklist(entries: l, boardID: boardID, widgetID: widget.id)
            case .progress(let p): ProgressList(items: p, accent: accent)
            case .markdown(let t): MarkdownView(blocks: Markdown.parse(t))
            case .actions(let a): ActionRow(actions: a, boardID: boardID)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }
}

private struct StatsGrid: View {
    let stats: [BoardWidget.Stat]
    @ScaledMetric(relativeTo: .title) private var column = 130.0
    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: min(column, 300)), alignment: .topLeading)], alignment: .leading,
            spacing: 18
        ) {
            ForEach(stats) { s in
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.label).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Text(s.value)
                        .font(.title.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .contentTransition(.numericText())
                    if !s.delta.isEmpty {
                        Label(
                            s.delta,
                            systemImage: s.trend == "up"
                                ? "arrow.up.right" : s.trend == "down" ? "arrow.down.right" : "arrow.right"
                        )
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color(tone: s.tone))
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct EntryList: View {
    let entries: [BoardWidget.Entry], widgetID: String
    let changes: BoardChanges?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { e in
                if let u = e.url {
                    Link(destination: u) { row(e, link: true) }.tint(.primary)
                } else {
                    row(e, link: false)
                }
                if e.id != entries.last?.id { Divider() }
            }
            if entries.isEmpty { Text("Nothing here yet").font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private func row(_ e: BoardWidget.Entry, link: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if changes?.added.contains(widgetID + "/" + e.id) == true {
                Circle()
                    .fill(.tint)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel("New")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Inline.render(e.title)).font(.body)
                if !e.detail.isEmpty { Text(Inline.render(e.detail)).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if link {
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 9).frame(minHeight: 44).contentShape(.rect)
    }
}

private struct Timeline: View {
    let entries: [BoardWidget.Entry], accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(entries) { e in
                HStack(alignment: .top, spacing: 12) {
                    Circle()
                        .fill(e.tone.isEmpty ? accent : Color(tone: e.tone))
                        .frame(width: 9, height: 9)
                        .padding(.top, 6)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        if let d = e.date {
                            Text(d.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(Inline.render(e.title)).font(.body.weight(.medium))
                        if !e.detail.isEmpty {
                            Text(Inline.render(e.detail))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct Checklist: View {
    let entries: [BoardWidget.Entry], boardID: String, widgetID: String
    @Environment(BoardsModel.self) private var boards
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { e in
                let done = e.done ?? false
                Button {
                    boards.edit(boardID, widget: widgetID, item: e.id, field: "done", value: .bool(!done))
                    Haptics.tap()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .contentTransition(.symbolEffect(.replace))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).strikethrough(done).foregroundStyle(done ? .secondary : .primary)
                            if !e.detail.isEmpty { Text(e.detail).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(done ? .isSelected : [])
            }
        }
    }
}

private struct ProgressList: View {
    let items: [BoardWidget.Progress], accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(items) { p in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(p.label)
                            .font(.subheadline)
                        Spacer()
                        Text("\(p.value.formatted()) of \(p.total.formatted())")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: min(max(p.value / p.total, 0), 1))
                        .tint(p.tone.isEmpty ? accent : Color(tone: p.tone))
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct ActionRow: View {
    let actions: [BoardWidget.Action], boardID: String
    @Environment(AppModel.self) private var app
    @State private var confirming: BoardWidget.Action?
    var body: some View {
        FlowButtons(actions: actions) { confirming = $0 }
            // The wording comes from a file an agent wrote, so show exactly what will be sent before sending it.
            .confirmationDialog(
                confirming?.label ?? "",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                titleVisibility: .visible, presenting: confirming
            ) { a in
                Button("Send to Hermes") { app.newChat(draft: a.prompt, send: true) }
            } message: {
                Text($0.prompt)
            }
    }

    private struct FlowButtons: View {
        let actions: [BoardWidget.Action]
        let tap: (BoardWidget.Action) -> Void
        var body: some View {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], alignment: .leading, spacing: 8) {
                ForEach(actions) { a in
                    Button {
                        tap(a)
                    } label: {
                        Label(a.label, systemImage: UIImage(systemName: a.icon) == nil ? "bolt" : a.icon)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
    }
}
