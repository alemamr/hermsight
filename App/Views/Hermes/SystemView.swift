import HermsightKit
import SwiftUI

struct SystemView: View {
    @Environment(AppModel.self) private var app
    @State private var s: JSONValue = .null
    @State private var st: JSONValue = .null
    @State private var error: String?
    var body: some View {
        List {
            if let error {
                ContentUnavailableView(
                    "Couldn’t reach your computer", systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                    description: Text(error))
            }
            if !s.isNull {
                Section("Hermes") {
                    LabeledContent("State", value: (st["gateway_state"].string ?? "").capitalized)
                    LabeledContent(
                        "Working on",
                        value: "\(st["active_agents"].int ?? 0) task\(st["active_agents"].int == 1 ? "" : "s")")
                    LabeledContent("Version", value: s["hermes_version"].string ?? "")
                }
                Section("Computer") {
                    LabeledContent("Name", value: s["hostname"].string ?? "")
                    Meter(title: "Processor", value: s["cpu_percent"].number ?? 0)
                    Meter(title: "Memory", value: s["memory"]["percent"].number ?? 0)
                    Meter(title: "Disk", value: s["disk"]["percent"].number ?? 0)
                    if let f = s["disk"]["free"].int {
                        LabeledContent("Free space", value: Int64(f).formatted(.byteCount(style: .file)))
                    }
                }
            } else if app.isDemo {
                Text("Your computer’s status appears here once you connect.").foregroundStyle(.secondary)
            }
        }
        .overlay { if s.isNull && error == nil && !app.isDemo { ProgressView() } }
        .navigationTitle("Computer status").navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(8))
            }
        }
        .refreshable { await load() }
    }

    private func load() async {
        guard let api = app.api else { return }
        do {
            s = try await api.systemStats()
            st = try await api.status()
            error = nil
        } catch { if !error.isCancellation, s.isNull { self.error = error.friendly } }
    }

    private struct Meter: View {
        let title: String, value: Double
        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent(title, value: (value / 100).formatted(.percent.precision(.fractionLength(0))))
                ProgressView(value: min(max(value / 100, 0), 1)).tint(value > 90 ? .red : value > 75 ? .orange : .green)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
