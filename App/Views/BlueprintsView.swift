import HermsightKit
import SwiftUI

/// Ready-made automations from Hermes: pick one, fill in a blank or two, done.
struct BlueprintsView: View {
    @Environment(AppModel.self) private var app
    @State private var chosen: Blueprint?
    @State private var picked: ReadyAutomation?

    var body: some View {
        Fetched(title: "Ready-made", sample: DemoData.blueprints) {
            try await $0.blueprints()
        } content: { value, _ in
            let groups = Dictionary(grouping: value.wrappedValue, by: \.category).sorted { $0.key < $1.key }
            Section {
                ForEach(ReadyAutomation.all) { r in
                    Button {
                        picked = r
                    } label: {
                        HStack(spacing: 12) {
                            Glyph(symbol: r.icon, tint: Color(board: r.accent))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(.body.weight(.medium))
                                Text(r.summary).font(.caption).foregroundStyle(.secondary)
                                Text(r.when).font(.caption).foregroundStyle(.tint)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text("Picked for Hermsight")
            } footer: {
                Text("Each one stays silent when it has nothing to tell you.")
            }
            if !groups.isEmpty {
                Section {
                } header: {
                    Text("More from Hermes")
                }
            }
            ForEach(groups, id: \.key) { name, rows in
                Section(name.replacingOccurrences(of: "-", with: " ").capitalized) {
                    ForEach(rows) { b in
                        Button {
                            chosen = b
                        } label: {
                            HStack(spacing: 12) {
                                Glyph(symbol: Self.symbol(b.category), tint: .accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(b.title).font(.body.weight(.medium))
                                    Text(b.summary).font(.caption).foregroundStyle(.secondary)
                                    Text(b.schedule.prefix(1).uppercased() + b.schedule.dropFirst())
                                        .font(.caption)
                                        .foregroundStyle(.tint)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .sheet(item: $chosen) { BlueprintSheet(blueprint: $0) }
        .sheet(item: $picked) { ReadySheet(ready: $0) }
    }

    static func symbol(_ c: String) -> String {
        switch c {
        case "daily": "sun.horizon.fill"
        case "email": "envelope.fill"
        case "weekly": "calendar"
        case "finance", "money": "creditcard.fill"
        case "health", "wellness": "heart.fill"
        case "news", "research": "newspaper.fill"
        case "learning": "graduationcap.fill"
        default: "clock.fill"
        }
    }
}

private struct BlueprintSheet: View {
    let blueprint: Blueprint
    @Environment(AppModel.self) private var app
    @Environment(AutomationsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var busy = false
    @State private var problem: String?

    /// Where the result is sent is for people who reach Hermes elsewhere; here it always arrives in the app.
    private var fields: [Blueprint.Field] { blueprint.fields.filter { $0.name != "deliver" } }
    private var ready: Bool { fields.allSatisfy { $0.optional || !(values[$0.name] ?? "").isEmpty } }

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(blueprint.summary) }
                ForEach(fields) { f in
                    Section {
                        field(f)
                    } header: {
                        Text(f.label).textCase(nil)
                    } footer: {
                        if !f.help.isEmpty, f.kind == "text" { Text(f.help) }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle(blueprint.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Start") { Task { await start() } }.disabled(!ready || app.api == nil)
                    }
                }
            }
            .onAppear { if values.isEmpty { for f in blueprint.fields { values[f.name] = f.value } } }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func field(_ f: Blueprint.Field) -> some View {
        let text = Binding(get: { values[f.name] ?? "" }, set: { values[f.name] = $0 })
        switch f.kind {
        case "time":
            DatePicker(
                f.label,
                selection: Binding(get: { Self.time(text.wrappedValue) }, set: { text.wrappedValue = Self.text($0) }),
                displayedComponents: .hourAndMinute)
        case "enum", "weekdays":
            if f.options.isEmpty {
                TextField(f.label, text: text)
            } else {
                Picker(f.label, selection: text) {
                    ForEach(f.options, id: \.self) {
                        Text($0.replacingOccurrences(of: "_", with: " ").capitalized).tag($0)
                    }
                }
            }
        default: TextField(f.label, text: text, axis: .vertical).lineLimit(1...5)
        }
    }

    private static func time(_ s: String) -> Date {
        let p = s.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(from: DateComponents(hour: p.first ?? 8, minute: p.count > 1 ? p[1] : 0)) ?? .now
    }
    private static func text(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 8, c.minute ?? 0)
    }

    private func start() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            var v = values
            if v["deliver"] != nil { v["deliver"] = "local" }
            try await api.start(blueprint, values: v)
            await model.refresh()
            app.toast("\(blueprint.title) is set up")
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}

/// One of our own ready-made automations: fill in what it should be about, and it starts.
private struct ReadySheet: View {
    let ready: ReadyAutomation
    @Environment(AppModel.self) private var app
    @Environment(AutomationsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var busy = false
    @State private var problem: String?

    private var filledIn: Bool {
        ready.blanks.allSatisfy { !(values[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(ready.summary)
                    Label(ready.when, systemImage: "clock").foregroundStyle(.secondary)
                }
                ForEach(ready.blanks, id: \.self) { b in
                    Section {
                        TextField(
                            ReadyAutomation.example(for: b).isEmpty
                                ? b.prefix(1).uppercased() + b.dropFirst()
                                : "For example: \(ReadyAutomation.example(for: b))",
                            text: Binding(get: { values[b] ?? "" }, set: { values[b] = $0 }), axis: .vertical
                        )
                        .lineLimit(1...4)
                    } header: {
                        Text(b.prefix(1).uppercased() + b.dropFirst()).textCase(nil)
                    }
                }
                Section {
                    Text(
                        ready.filled(
                            values.filter { !$0.value.isEmpty }.merging(
                                Dictionary(
                                    uniqueKeysWithValues: ready.blanks.filter { (values[$0] ?? "").isEmpty }.map {
                                        ($0, "…")
                                    })
                            ) { a, _ in a })
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } header: {
                    Text("What Hermes is told").textCase(nil)
                } footer: {
                    Text("You can change the wording and the time afterwards under Automations.")
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle(ready.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Start") { Task { await start() } }.disabled(!filledIn)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func start() async {
        busy = true
        defer { busy = false }
        do {
            try await model.save(id: nil, name: ready.title, prompt: ready.filled(values), schedule: ready.schedule)
            app.toast("\(ready.title) is set up")
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}
