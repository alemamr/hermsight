import HermsightKit
import SwiftUI
import UIKit

/// Reporting a problem. Nothing leaves the phone from here: the person sees the whole text, then sends it themselves.
struct ReportView: View {
    @State var report: ProblemReport
    var quote: String?
    @Environment(AppModel.self) private var app
    @Environment(PushModel.self) private var push
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var includeDetails = true
    @State private var includeQuote = false
    @State private var copied = false
    @FocusState private var writing: Bool

    private var full: ProblemReport {
        var r = report
        r.details = includeDetails ? details : nil
        r.quote = includeQuote ? quote : nil
        return r
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("About", selection: $report.kind) {
                        ForEach(ProblemReport.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    TextField(report.kind.question, text: $report.text, axis: .vertical)
                        .lineLimit(5...12)
                        .focused($writing)
                } footer: {
                    Text("Leave out passwords, pairing codes and anything private.")
                }
                if quote != nil {
                    Section {
                        Toggle("Include the reply", isOn: $includeQuote)
                    }
                }
                Section {
                    Toggle("Include these details", isOn: $includeDetails)
                    if includeDetails {
                        ForEach(details.lines, id: \.name) { LabeledContent($0.name, value: $0.value) }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(
                        "They help to find the cause. They don’t include your name, your computer’s address, chats or boards."
                    )
                }
                Section {
                    if let u = Links.contact.flatMap(full.email) {
                        Button("Send by email", systemImage: "envelope") { open(u) }
                    }
                    if let u = Links.repo.flatMap(full.issue) {
                        Button("Open a report on GitHub", systemImage: "globe") { open(u) }
                    }
                    Button(copied ? "Copied" : "Copy the report", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = full.subject + "\n\n" + full.body
                        Haptics.success()
                        copied = true
                    }
                    ShareLink(item: full.subject + "\n\n" + full.body) {
                        Label("Share the report", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text(
                        Links.repo == nil
                            ? "Nothing is sent until you send it."
                            : "Nothing is sent until you send it. GitHub reports are public."
                    )
                }
                .disabled(!full.isReady)
            }
            .navigationTitle("Report a problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .onChange(of: full) { copied = false }
        }
    }

    private func open(_ u: URL) {
        writing = false
        openURL(u) { ok in if !ok { app.toast("That couldn’t be opened. Copy the report instead.") } }
    }

    private var details: ProblemReport.Details {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        return .init(
            app: "\(version) (\(build))", system: UIDevice.current.systemVersion, device: Self.model,
            hermes: app.isDemo ? "Sample data" : app.serverVersion, connection: connection, alerts: alerts)
    }

    private var connection: String {
        if app.isDemo { return "" }
        if app.server == nil { return "Not set up" }
        return switch app.connection {
        case .online: "Connected"
        case .connecting: "Connecting"
        case .offline: "Offline"
        case .signInRequired: "Signed out"
        case .signInDown: "Computer not accepting sign-ins"
        }
    }

    private var alerts: String {
        guard app.server != nil else { return "" }
        let plugin = push.bridgeVersion.map { "plugin \($0)" } ?? "no plugin"
        let way = push.hasApplePush ? "Apple" : push.ntfyEnabled ? "ntfy" : "off"
        return "\(way), \(plugin)"
    }

    /// For example “iPhone18,2”. The same for everyone with that model.
    private static var model: String {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
