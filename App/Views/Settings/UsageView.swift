import Charts
import HermsightKit
import SwiftUI

/// How much Hermes has been working, what it spent that on, and a few things worth a smile.
struct UsageView: View {
    @Environment(AppModel.self) private var app
    @State private var days = 30
    @State private var facts: UsageFacts?
    @State private var error: String?

    var body: some View {
        List {
            Picker("Period", selection: $days) {
                Text("7 days")
                    .tag(7)
                Text("30 days")
                    .tag(30)
                Text("90 days")
                    .tag(90)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if let error {
                ContentUnavailableView(
                    "Couldn’t load usage", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if let facts {
                if facts.tokens == 0 && facts.chats == 0 {
                    ContentUnavailableView(
                        "Nothing yet", systemImage: "chart.bar",
                        description: Text("Give Hermes something to do and it shows up here."))
                } else {
                    numbers(facts)
                    chart(facts)
                    highlights(facts)
                    shares("What it did most", facts.work, symbol: "hammer.fill", unit: "times")
                    shares(
                        "Skills it reached for",
                        facts.skills.map { .init(name: Wording.title($0.name), count: $0.count) },
                        symbol: "wand.and.stars", unit: "times")
                    shares("Models", facts.models, symbol: "cpu", unit: nil)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Usage").navigationBarTitleDisplayMode(.inline)
        .task(id: days) {
            guard let api = app.api else {
                facts = UsageFacts(DemoData.usage(days: days))
                return
            }
            do {
                facts = UsageFacts(try await api.usage(days: days))
                error = nil
            } catch { if !error.isCancellation { self.error = error.friendly } }
        }
    }

    private func numbers(_ f: UsageFacts) -> some View {
        Section {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Tile(
                        value: f.tokens.formatted(.number.notation(.compactName)), label: "Tokens",
                        symbol: "text.word.spacing")
                    Tile(
                        value: f.chats.formatted(), label: f.chats == 1 ? "Chat" : "Chats",
                        symbol: "bubble.left.and.bubble.right.fill")
                }
                GridRow {
                    Tile(
                        value: f.cost > 0 ? f.cost.formatted(.currency(code: "USD")) : "Free",
                        label: f.cost > 0 ? "Estimated cost" : "No paid model used", symbol: "creditcard.fill")
                    Tile(
                        value: "\(f.activeDays)", label: f.activeDays == 1 ? "Day at work" : "Days at work",
                        symbol: "calendar")
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func chart(_ f: UsageFacts) -> some View {
        Section {
            Chart {
                ForEach(f.days) {
                    BarMark(x: .value("Day", $0.date, unit: .day), y: .value("Tokens", $0.tokens))
                        .cornerRadius(4)
                        .foregroundStyle(
                            $0.id == f.busiest?.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.tint.opacity(0.45)))
                }
                if f.perActiveDay > 0 {
                    RuleMark(y: .value("A usual day", f.perActiveDay))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(.secondary)
                }
            }
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let n = v.as(Double.self) { Text(n.formatted(.number.notation(.compactName))) }
                    }
                }
            }
            .frame(height: 190)
            .accessibilityLabel("Tokens used each day")
        } header: {
            Text("Tokens per day")
        } footer: {
            Text("The dashed line is a usual working day. The dark bar is the busiest.")
        }
    }

    @ViewBuilder private func highlights(_ f: UsageFacts) -> some View {
        Section("Worth knowing") {
            if let b = f.busiest {
                Fact(
                    symbol: "flame.fill", tint: .orange,
                    text:
                        "The busiest day was \(b.date.formatted(.dateTime.weekday(.wide).month().day())), with \(b.tokens.formatted(.number.notation(.compactName))) tokens."
                )
            }
            if f.streak > 1 {
                Fact(
                    symbol: "bolt.fill", tint: .yellow, text: "Hermes worked \(f.streak) days in a row at its longest.")
            }
            if f.pages > 0 {
                Fact(
                    symbol: "book.fill", tint: .indigo,
                    text: f.pages == 1
                        ? "It wrote about one paperback page."
                        : "It wrote about \(f.pages.formatted()) paperback pages. A novel is around 300.")
            }
            if f.tokensIn > 0, f.tokensOut > 0 {
                let ratio = (f.tokensIn / f.tokensOut).rounded()
                if ratio >= 2 {
                    Fact(
                        symbol: "eyeglasses", tint: .teal,
                        text:
                            "It read about \(Int(ratio)) times as much as it wrote. That is normal: most of the work is reading."
                    )
                }
            }
        }
    }

    @ViewBuilder private func shares(
        _ title: String, _ rows: [UsageFacts.Share], symbol: String, unit: String?
    ) -> some View {
        let top = Array(rows.filter { $0.count > 0 }.prefix(6))
        if !top.isEmpty {
            let most = top.map(\.count).max() ?? 1
            Section(title) {
                ForEach(top) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(r.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(
                                unit == nil
                                    ? "\(r.count.formatted(.number.notation(.compactName))) tokens"
                                    : "\(Int(r.count).formatted()) \(unit ?? "")"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        }
                        GeometryReader { g in
                            Capsule().fill(.tint.opacity(0.18))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(.tint).frame(width: max(6, g.size.width * r.count / most))
                                }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private struct Tile: View {
        let value: String, label: String, symbol: String
        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                    .frame(height: 20)
                    .accessibilityHidden(true)
                Text(value).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
            .accessibilityElement(children: .combine)
        }
    }

    private struct Fact: View {
        let symbol: String, tint: Color, text: String
        var body: some View {
            Label {
                Text(text).font(.subheadline)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
        }
    }
}
