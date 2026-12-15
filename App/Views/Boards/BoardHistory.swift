import Charts
import HermsightKit
import SwiftUI

struct HistoryView: View {
    let boardID: String
    @Environment(ProModel.self) private var pro
    @Environment(BoardsModel.self) private var boards
    @State private var metric = ""
    @State private var days = 30

    private var since: Date { .now.addingTimeInterval(-Double(days) * 86400) }
    var body: some View {
        let h = pro.history(boardID)
        let facts = boards.board(boardID).map(BoardFacts.init)
        let keys = (facts?.metricKeys ?? []).filter { !h.trend($0).isEmpty }
        let points = h.trend(metric, since: since)
        List {
            if let facts, !keys.isEmpty {
                Section {
                    Picker("Show", selection: $metric) { ForEach(keys, id: \.self) { Text(facts.label($0)).tag($0) } }
                    Picker("Period", selection: $days) {
                        Text("7 days")
                            .tag(7)
                        Text("30 days")
                            .tag(30)
                        Text("All")
                            .tag(36_500)
                    }.pickerStyle(.segmented)
                    if points.count > 1 {
                        Chart(points) { p in
                            LineMark(x: .value("When", p.at), y: .value("Value", p.value))
                                .interpolationMethod(.stepEnd)
                                .lineStyle(.init(lineWidth: 2.5, lineCap: .round))
                            PointMark(x: .value("When", p.at), y: .value("Value", p.value)).symbolSize(24)
                        }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 180)
                        .accessibilityLabel("\(facts.label(metric)) over time")
                        if let a = points.first, let b = points.last {
                            Text(
                                "From \(num(a.value)) to \(num(b.value)) since \(a.at.formatted(date: .abbreviated, time: .omitted))"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("One value so far. The chart starts with the next update.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(h.digests.filter { $0.at >= since && (!$0.changes.isEmpty) }.reversed().prefix(60)) { d in
                Section {
                    ForEach(d.changes, id: \.self) { ChangeRow(change: $0) }
                    if d.more > 0 { Text("and \(d.more) more").foregroundStyle(.secondary) }
                } header: {
                    Text(d.at.formatted(date: .abbreviated, time: .shortened))
                }
            }
            Section {
            } footer: {
                Text("Kept on this iPhone, from each update Hermsight sees.")
            }
        }
        .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        .onAppear { if metric.isEmpty { metric = keys.max { h.trend($0).count < h.trend($1).count } ?? "" } }
    }

    private func num(_ d: Double) -> String { d.formatted(.number.precision(.fractionLength(0...2))) }
}

struct ChangeRow: View {
    let change: BoardDigest.Change
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(change.title).font(.body.weight(.medium)).lineLimit(2)
            Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String { Self.describe(change) }
    static func describe(_ c: BoardDigest.Change) -> String {
        if c.from.isEmpty && c.to == "added" { return "Added" }
        if c.from.isEmpty && c.to == "removed" { return "Removed" }
        let f = c.field.isEmpty ? "" : c.field + ": "
        return c.from.isEmpty ? f + c.to : c.to.isEmpty ? "\(f)\(c.from) removed" : "\(f)\(c.from) to \(c.to)"
    }
}
