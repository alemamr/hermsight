import Charts
import HermsightKit
import SwiftUI

struct ChartCard: View {
    let chart: BoardWidget.Chart, accent: Color
    @State private var picked: String?
    private struct Mark: Identifiable {
        var id: String
        var series: String, x: String, y: Double
    }

    private var marks: [Mark] {
        chart.series.flatMap { s in
            s.points.enumerated().map {
                Mark(id: "\(s.name)-\($0.offset)", series: s.name, x: $0.element.x, y: $0.element.y)
            }
        }
    }

    private func label(_ v: Double) -> String {
        let n = v.formatted(.number.precision(.fractionLength(0...2)))
        return chart.unit == "$" ? "$" + n : n + chart.unit
    }

    var body: some View {
        let data = marks
        let multi = chart.series.count > 1
        VStack(alignment: .leading, spacing: 8) {
            if data.isEmpty {
                Text("No data yet").font(.subheadline).foregroundStyle(.secondary)
            } else {
                if let p = picked {
                    Text(
                        data.filter { $0.x == p }
                            .map { (multi ? $0.series + " " : "") + label($0.y) }
                            .joined(separator: "  ") + " · \(axis(p))"
                    )
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                }
                Chart(data) { m in
                    switch chart.style {
                    case .bar:
                        BarMark(x: .value("When", m.x), y: .value("Value", m.y))
                            .cornerRadius(5)
                            .foregroundStyle(by: .value("Series", m.series))
                            .position(by: .value("Series", m.series))
                    case .area:
                        AreaMark(x: .value("When", m.x), y: .value("Value", m.y))
                            .foregroundStyle(by: .value("Series", m.series))
                            .opacity(0.2)
                        LineMark(x: .value("When", m.x), y: .value("Value", m.y))
                            .foregroundStyle(by: .value("Series", m.series))
                    case .line:
                        LineMark(x: .value("When", m.x), y: .value("Value", m.y))
                            .foregroundStyle(by: .value("Series", m.series))
                            .lineStyle(.init(lineWidth: 2.5, lineCap: .round))
                        PointMark(x: .value("When", m.x), y: .value("Value", m.y))
                            .foregroundStyle(by: .value("Series", m.series))
                            .symbolSize(28)
                    case .donut:
                        SectorMark(angle: .value("Value", max(m.y, 0)), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .cornerRadius(4)
                            .foregroundStyle(by: .value("Name", m.x))
                    }
                }
                .chartForegroundStyleScale(
                    range: chart.style == .donut || multi
                        ? [accent, .orange, .teal, .purple, .pink, .green, .indigo] : [accent]
                )
                .chartLegend(chart.style == .donut || multi ? .visible : .hidden)
                .chartXAxis {
                    AxisMarks(values: ticks(data)) { v in
                        AxisValueLabel { if let s = v.as(String.self) { Text(axis(s)) } }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: chart.style != .line))
                .chartXSelection(value: chart.style == .donut ? .constant(nil) : $picked)
                .frame(height: 190)
                .accessibilityLabel("Chart")
            }
        }
    }

    /// A readable handful of labels, whatever the number of points.
    private func ticks(_ d: [Mark]) -> [String] {
        var seen = Set<String>()
        let xs = d.map(\.x).filter { seen.insert($0).inserted }
        let step = max(1, Int((Double(xs.count) / 5).rounded(.up)))
        return xs.enumerated().filter { $0.offset % step == 0 }.map(\.element)
    }

    private func axis(_ s: String) -> String {
        s.count >= 10 && s.contains("-")
            ? (HermesDate.parse(.string(s))?.formatted(.dateTime.month(.abbreviated).day()) ?? s) : s
    }
}
