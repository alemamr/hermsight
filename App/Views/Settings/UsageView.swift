import Charts
import HermsightKit
import SwiftUI

struct UsageView: View {
    @Environment(AppModel.self) private var app
    @State private var days = 7
    @State private var data: JSONValue = .null
    @State private var error: String?
    private struct Day: Identifiable { var id: String, date: Date, tokens: Double, sessions: Int }
    private var daily: [Day] {
        (data["daily"].array ?? []).compactMap { d in
            guard let s = d["day"].string, let date = HermesDate.parse(.string(s)) else { return nil }
            return Day(
                id: s, date: date, tokens: (d["input_tokens"].number ?? 0) + (d["output_tokens"].number ?? 0),
                sessions: d["sessions"].int ?? 0)
        }
    }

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
            } else if data.isNull {
                if app.isDemo {
                    Text("Usage appears here once you connect.").foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else {
                Section("Tokens per day") {
                    Chart(daily) {
                        BarMark(x: .value("Day", $0.date, unit: .day), y: .value("Tokens", $0.tokens)).cornerRadius(4)
                    }
                    .frame(height: 180)
                }
                Section {
                    LabeledContent("Chats", value: (data["totals"]["total_sessions"].int ?? 0).formatted())
                    LabeledContent(
                        "Tokens in",
                        value: (data["totals"]["total_input"].int ?? 0).formatted(.number.notation(.compactName)))
                    LabeledContent(
                        "Tokens out",
                        value: (data["totals"]["total_output"].int ?? 0).formatted(.number.notation(.compactName)))
                    if let c = data["totals"]["total_estimated_cost"].number, c > 0 {
                        LabeledContent("Estimated cost", value: c.formatted(.currency(code: "USD")))
                    }
                }
                Section("By model") {
                    ForEach((data["by_model"].array ?? []).prefix(12), id: \.self) { m in
                        LabeledContent(m["model"].string ?? "Unknown", value: "\(m["sessions"].int ?? 0) chats")
                    }
                }
            }
        }
        .navigationTitle("Usage").navigationBarTitleDisplayMode(.inline)
        .task(id: days) {
            guard let api = app.api else { return }
            do {
                data = try await api.usage(days: days)
                error = nil
            } catch { if !error.isCancellation { self.error = error.friendly } }
        }
    }
}
