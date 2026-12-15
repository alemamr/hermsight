import HermsightKit
import SwiftUI

/// How this chat thinks, what it may do without asking, and which model answers.
struct ControlsSheet: View {
    let store: ChatStore
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [ModelChoice] = []
    @State private var query = ""
    @State private var confirming: String?
    private let levels = ["none", "low", "medium", "high", "xhigh"]

    var body: some View {
        NavigationStack {
            List {
                permissions
                thinking
                models
            }
            .searchable(text: $query, prompt: "Search models")
            .navigationTitle("Chat controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                await store.readSettings()
                guard choices.isEmpty, let s = app.socket else { return }
                var p: [String: JSONValue] = [:]
                if let sid = store.sessionID { p["session_id"] = .string(sid) }
                if let v = try? await s.call("model.options", .object(p)) { choices = ModelChoice.parse(v) }
            }
            .confirmationDialog(
                confirming == "chat" ? "Allow everything in this chat?" : "Never ask, in any chat?",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                titleVisibility: .visible, presenting: confirming
            ) { what in
                Button("Allow", role: .destructive) {
                    Task {
                        if what == "chat" { await store.setAllowAll(true) } else { await store.setApprovals("off") }
                    }
                }
            } message: { _ in
                Text(
                    "Hermes will run commands on your computer without asking first, including ones that delete files.")
            }
        }
        .presentationDetents([.large])
        .presentationBackground(Color(.systemGroupedBackground))
    }

    @ViewBuilder private var permissions: some View {
        if query.isEmpty {
            Section {
                ForEach(Permission.all) { p in
                    Button {
                        choose(p)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: p.symbol)
                                .font(.title3)
                                .foregroundStyle(Color(board: p.tint))
                                .frame(width: 30)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.title).font(.body.weight(.medium))
                                Text(p.text).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if selected == p.id {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .tint(.primary)
                    .accessibilityAddTraits(selected == p.id ? .isSelected : [])
                }
            } header: {
                Text("Permission")
            } footer: {
                Text("“Everything here” is for this chat only. The others apply to every chat with this Hermes.")
            }
        }
    }

    @ViewBuilder private var thinking: some View {
        if query.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Effort")
                    Picker(
                        "Effort", selection: Binding(get: { effort }, set: { v in Task { await store.setEffort(v) } })
                    ) {
                        ForEach(levels, id: \.self) { Text(Effort.name($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Toggle(
                    "Show its thinking",
                    isOn: Binding(
                        get: { store.showsThinking ?? true }, set: { v in Task { await store.setThinking(v) } }))
                Toggle(
                    "Fast lane",
                    isOn: Binding(get: { store.transcript.fast }, set: { v in Task { await store.setFast(v) } }))
            } header: {
                Text("Thinking")
            } footer: {
                Text("More effort is slower and costs more. The fast lane works only with models that offer one.")
            }
        }
    }

    @ViewBuilder private var models: some View {
        let shown = choices.filter {
            query.isEmpty || $0.model.localizedCaseInsensitiveContains(query)
                || $0.providerName.localizedCaseInsensitiveContains(query)
        }
        Section("Model") {
            if query.isEmpty {
                row("Hermes’s default", store.transcript.model, on: store.model == nil) { store.model = nil }
            }
        }
        ForEach(Dictionary(grouping: shown, by: \.providerName).sorted { $0.key < $1.key }, id: \.key) { name, list in
            Section(name) {
                ForEach(list.prefix(query.isEmpty ? 8 : 60)) { c in
                    row(c.model, "", on: store.model == c) { store.model = c }
                }
                if query.isEmpty, list.count > 8 {
                    Text("\(list.count - 8) more. Search to find one.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ title: String, _ detail: String, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            tap()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if on { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var effort: String {
        let e = store.transcript.effort
        return levels.contains(e) ? e : e == "minimal" ? "low" : e == "max" || e == "ultra" ? "xhigh" : "medium"
    }

    private var selected: String { Permission.current(store) }

    private func choose(_ p: Permission) {
        Haptics.tap()
        switch p.id {
        case "chat": confirming = "chat"
        case "off": confirming = "off"
        default:
            Task {
                if store.transcript.allowsAll { await store.setAllowAll(false) }
                await store.setApprovals(p.id)
            }
        }
    }
}

struct Permission: Identifiable {
    var id: String, title: String, text: String, symbol: String, tint: String

    static let all: [Permission] = [
        .init(
            id: "manual", title: "Ask me", text: "Before anything risky", symbol: "hand.raised.fill", tint: "green"),
        .init(
            id: "smart", title: "Ask when it matters", text: "Hermes judges; only serious commands wait for you",
            symbol: "brain.head.profile", tint: "blue"),
        .init(
            id: "chat", title: "Everything here", text: "No questions, in this chat only", symbol: "bolt.fill",
            tint: "orange"),
        .init(
            id: "off", title: "Never ask", text: "No questions, in any chat", symbol: "exclamationmark.shield.fill",
            tint: "red"),
    ]

    static func current(_ s: ChatStore) -> String {
        // With "never ask" Hermes also reports every chat as allowed, so the wider setting is named first.
        if s.approvals == "off" { return "off" }
        if s.transcript.allowsAll { return "chat" }
        return s.approvals == "smart" ? "smart" : "manual"
    }

    static func of(_ id: String) -> Permission { all.first { $0.id == id } ?? all[0] }
}

enum Effort {
    static func name(_ e: String) -> String {
        switch e {
        case "none": "Off"
        case "minimal", "low": "Low"
        case "high": "High"
        case "xhigh", "max", "ultra": "Max"
        default: "Medium"
        }
    }
}
