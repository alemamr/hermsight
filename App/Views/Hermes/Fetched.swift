import HermsightKit
import SwiftUI

/// A list that comes from Hermes: waiting, failing, pulling to refresh and sample mode look the same everywhere.
struct Fetched<Value, Content: View>: View {
    let title: String
    let sample: Value
    /// Goes up when something outside the list changed what it shows.
    var stamp = 0
    let load: (HermesAPI) async throws -> Value
    @ViewBuilder let content: (Binding<Value>, @escaping () async -> Void) -> Content
    @Environment(AppModel.self) private var app
    @State private var value: Value?
    @State private var problem: String?

    var body: some View {
        List {
            if value != nil {
                content(Binding(get: { value ?? sample }, set: { value = $0 }), { await fetch() })
            }
        }
        .overlay {
            if value == nil {
                if let problem {
                    ContentUnavailableView {
                        Label("Couldn’t load this", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(problem)
                    } actions: {
                        Button("Try again") { Task { await fetch() } }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: stamp) { await fetch() }
        .refreshable { await fetch() }
    }

    private func fetch() async {
        guard let api = app.api else {
            if app.isDemo { value = sample } else { problem = "Connect to your computer first." }
            return
        }
        do {
            value = try await load(api)
            problem = nil
        } catch {
            guard !error.isCancellation else { return }
            if value == nil { problem = error.friendly } else { app.toast(error.friendly) }
        }
    }
}

/// One thing that can be on or off, with what it is.
struct SwitchRow: View {
    let title: String, text: String, symbol: String, tint: Color, on: Bool
    var note: String? = nil
    let change: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { change($0) })) {
            HStack(spacing: 12) {
                Glyph(symbol: symbol, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    if !text.isEmpty { Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    if let note { Text(note).font(.caption).foregroundStyle(.orange) }
                }
            }
        }
    }
}

struct Glyph: View {
    let symbol: String, tint: Color
    @ScaledMetric(relativeTo: .body) private var side = 34.0

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(tint.opacity(0.15), in: .rect(cornerRadius: side * 0.28))
            .accessibilityHidden(true)
    }
}

/// Keys go from this screen to the person's own Hermes and are never kept on the phone.
struct KeyForm: View {
    let title: String, keys: [KeyField]
    var footer = ""
    let save: ([String: String]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var busy = false
    @State private var problem: String?

    private var given: [String: String] {
        values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
    }
    private var ready: Bool {
        !given.isEmpty && keys.allSatisfy { !$0.required || $0.isSet || given[$0.name] != nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(keys) { k in
                    Section {
                        let text = Binding(get: { values[k.name] ?? "" }, set: { values[k.name] = $0 })
                        Group {
                            if k.secret {
                                SecureField(k.isSet ? "Saved. Type to replace" : "Paste it here", text: text)
                            } else {
                                TextField(k.isSet ? "Saved. Type to replace" : "Value", text: text)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(k.label)
                    } header: {
                        Text(k.required ? k.label : "\(k.label) (optional)").textCase(nil)
                    } footer: {
                        if !k.help.isEmpty { Text(k.help) }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                Section {
                } footer: {
                    Text(footer + "Sent to your Hermes only. Nothing is kept on this iPhone.")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await send() } }.disabled(!ready)
                    }
                }
            }
            .interactiveDismissDisabled(busy || !given.isEmpty)
        }
    }

    private func send() async {
        busy = true
        defer { busy = false }
        do {
            try await save(given)
            values = [:]
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}

extension AppModel {
    /// Follows something long on the computer until it ends, however long that takes.
    func follow(_ action: String, limit: Duration = .seconds(600)) async throws -> LongAction {
        let end = ContinuousClock.now + limit
        var last = LongAction(.null)
        var misses = 0
        while ContinuousClock.now < end {
            try await Task.sleep(for: .seconds(1.5))
            guard let api else { throw HermesError.closed }
            do {
                last = try await api.action(action)
                misses = 0
                if !last.running { return last }
            } catch {
                // Updating and restarting make Hermes go away for a moment.
                misses += 1
                if error.isCancellation || misses > 60 { throw error }
            }
        }
        throw HermesError.timeout(action)
    }
}
