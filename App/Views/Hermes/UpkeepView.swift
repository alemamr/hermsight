import HermsightKit
import SwiftUI

/// Keeping Hermes itself in order: new versions, restarting, checking that everything works.
struct UpkeepView: View {
    @Environment(AppModel.self) private var app
    @State private var confirming: Step?
    @State private var running: Step?
    @State private var lines: [String] = []
    @State private var outcome: String?
    @State private var failed = false
    @State private var stamp = 0

    enum Step: String, Identifiable {
        case update, restart, check
        var id: String { rawValue }
    }

    private var working: Int { app.chats.rows.filter(\.isActive).count }

    var body: some View {
        Fetched(title: "Updates and upkeep", sample: JSONValue.object(["current_version": "0.23.5"]), stamp: stamp) {
            try await $0.updateCheck()
        } content: { value, _ in
            let v = value.wrappedValue
            Section {
                LabeledContent("Version", value: v["current_version"].string ?? app.serverVersion)
                if v["update_available"].bool == true {
                    LabeledContent("Available", value: v["source_version"].string ?? "A newer version")
                    if v["can_apply"].bool == true {
                        Button("Update Hermes", systemImage: "arrow.down.circle.fill") { confirming = .update }
                    } else {
                        Text(
                            v["message"].string
                                ?? "Update it on your computer with “\(v["update_command"].string ?? "hermes update")”."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    Label("Up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            Section {
                Button("Check that everything works", systemImage: "stethoscope") { Task { await start(.check) } }
                Button("Restart Hermes", systemImage: "arrow.clockwise") { confirming = .restart }
            } footer: {
                Text("Restarting stops whatever Hermes is doing.")
            }
            .disabled(running != nil || app.api == nil)
            if running != nil || outcome != nil {
                Section {
                    if running != nil {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(running == .check ? "Checking" : running == .update ? "Updating" : "Restarting")
                                .foregroundStyle(.secondary)
                        }
                    } else if let outcome {
                        Label(outcome, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(failed ? .orange : .green)
                    }
                    if !lines.isEmpty {
                        ScrollView(.horizontal) {
                            Text(lines.suffix(80).joined(separator: "\n"))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            confirming == .update ? "Update Hermes?" : "Restart Hermes?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible, presenting: confirming
        ) { step in
            Button(step == .update ? "Update" : "Restart", role: .destructive) { Task { await start(step) } }
        } message: { _ in
            let n = working
            Text(
                n > 0
                    ? "Hermes is working on \(n) task\(n == 1 ? "" : "s") right now. They will be stopped."
                    : "Hermes is away for a minute. Anything it is doing stops.")
        }
    }

    private func start(_ step: Step) async {
        guard let api = app.api, running == nil else { return }
        running = step
        outcome = nil
        lines = []
        defer { running = nil }
        do {
            switch step {
            case .restart:
                try await api.restartHermes()
                try await waitUntilBack()
                failed = false
                outcome = "Hermes is back"
            case .check:
                guard let name = try await api.checkUp() else { return }
                let end = try await app.follow(name)
                lines = end.lines
                failed = (end.code ?? 0) != 0
                outcome = failed ? "Something needs a look" : "Everything works"
            case .update:
                let v = try await api.update()
                guard v["ok"].bool == true, let name = v["name"].string else {
                    throw HermesError.http(409, v["message"].string ?? "Hermes can’t update itself here.")
                }
                let end = try await app.follow(name, limit: .seconds(1200))
                lines = end.lines
                failed = (end.code ?? 0) != 0
                outcome = failed ? "The update didn’t finish" : "Updated"
            }
            stamp += 1
        } catch {
            guard !error.isCancellation else { return }
            failed = true
            outcome = error.friendly
        }
    }

    private func waitUntilBack() async throws {
        try await Task.sleep(for: .seconds(3))
        for _ in 0..<60 {
            if (try? await app.api?.status()) != nil { return }
            try await Task.sleep(for: .seconds(2))
        }
        throw HermesError.timeout("restart")
    }
}
