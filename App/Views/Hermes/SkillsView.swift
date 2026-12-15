import HermsightKit
import SwiftUI

struct SkillsView: View {
    @Environment(AppModel.self) private var app
    @State private var skills: [SkillRow] = []
    @State private var query = ""
    @State private var error: String?
    @State private var loading = true
    @State private var adding = false
    /// How often Hermes used each skill in the last 90 days, by its own count.
    @State private var uses: [String: Int] = [:]
    private var shown: [SkillRow] {
        query.isEmpty
            ? skills
            : skills.filter {
                $0.name.localizedCaseInsensitiveContains(query) || $0.summary.localizedCaseInsensitiveContains(query)
            }
    }
    private func used(_ s: SkillRow) -> Int { uses[s.name] ?? 0 }
    private func before(_ a: SkillRow, _ b: SkillRow) -> Bool {
        used(a) != used(b) ? used(a) > used(b) : a.enabled != b.enabled ? a.enabled : a.name < b.name
    }
    private var mostUsed: [SkillRow] {
        query.isEmpty ? Array(skills.filter { used($0) > 0 }.sorted(by: before).prefix(5)) : []
    }
    /// The kinds Hermes uses most come first, and within a kind the skills it uses most.
    private var groups: [(String, [SkillRow])] {
        Dictionary(grouping: shown, by: \.category)
            .map { ($0.key, $0.value.sorted(by: before)) }
            .sorted { a, b in
                let x = a.1.reduce(0) { $0 + used($1) }
                let y = b.1.reduce(0) { $0 + used($1) }
                return x != y ? x > y : a.0 < b.0
            }
    }

    var body: some View {
        List {
            if !mostUsed.isEmpty {
                Section("Most used") { ForEach(mostUsed) { row($0) } }
            }
            ForEach(groups, id: \.0) { name, rows in
                Section(Wording.title(name)) { ForEach(rows) { row($0) } }
            }
        }
        .overlay {
            if let error {
                ContentUnavailableView(
                    "Couldn’t load skills", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if skills.isEmpty {
                if loading && !app.isDemo {
                    ProgressView()
                } else {
                    ContentUnavailableView("No skills", systemImage: "wand.and.stars")
                }
            }
        }
        .searchable(text: $query).navigationTitle("Skills").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Find skills", systemImage: "plus") { adding = true } }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { FindSkills() }
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ s: SkillRow) -> some View {
        Toggle(isOn: Binding(get: { s.enabled }, set: { v in Task { await set(s, v) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Wording.title(s.name))
                Text(Wording.oneLine(s.summary))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if used(s) > 0 {
                    Text(used(s) == 1 ? "Used once lately" : "Used \(used(s)) times lately")
                        .font(.caption2)
                        .foregroundStyle(.tint)
                }
            }
        }
    }

    private func load() async {
        defer { loading = false }
        guard let api = app.api else {
            skills = DemoData.skills
            uses = ["trip-planner": 9, "pdf": 4]
            return
        }
        do {
            skills = try await api.skills()
            error = nil
        } catch { if !error.isCancellation, skills.isEmpty { self.error = error.friendly } }
        // Without the counts the list still works; it is only sorted by name.
        if let v = try? await api.usage(days: 90) {
            uses = Dictionary(
                (v["skills"]["top_skills"].array ?? []).compactMap { s in
                    s["skill"].string.map { ($0, s["total_count"].int ?? 0) }
                }, uniquingKeysWith: +)
        }
    }

    private func set(_ s: SkillRow, _ v: Bool) async {
        guard let i = skills.firstIndex(of: s), let api = app.api else { return }
        skills[i].enabled = v
        do { try await api.setSkill(s.name, enabled: v) } catch {
            if let n = skills.firstIndex(where: { $0.id == s.id }) { skills[n].enabled = !v }
            app.toast(error.friendly)
        }
    }
}

/// Skills others wrote, from the places Hermes knows.
private struct FindSkills: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var found: [SkillOffer] = []
    @State private var loading = true
    @State private var busy: String?
    @State private var added: Set<String> = []
    @State private var asking: SkillOffer?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List(found) { o in
                HStack(spacing: 12) {
                    Glyph(symbol: "wand.and.stars", tint: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Wording.title(o.name)).font(.body.weight(.medium))
                        Text(Wording.oneLine(o.summary)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        Text(trust(o)).font(.caption2).foregroundStyle(o.trust == "community" ? .orange : .secondary)
                    }
                    Spacer(minLength: 4)
                    if busy == o.id {
                        ProgressView()
                    } else if o.installed || added.contains(o.id) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityLabel("Installed")
                    } else {
                        Button("Add") { if o.trust == "community" { asking = o } else { Task { await add(o) } } }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .disabled(busy != nil || app.api == nil)
                    }
                }
            }
            .overlay {
                if loading {
                    ProgressView()
                } else if found.isEmpty {
                    ContentUnavailableView(
                        problem ?? "Nothing found", systemImage: "wand.and.stars",
                        description: Text(app.isDemo ? "Connect your Hermes to browse skills." : ""))
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Find skills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 500))
                guard !Task.isCancelled else { return }
                await search()
            }
            .confirmationDialog(
                "Add “\(asking?.name ?? "")”?",
                isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                titleVisibility: .visible, presenting: asking
            ) { o in
                Button("Add") { Task { await add(o) } }
            } message: { o in
                Text("It comes from \(o.repo) and nobody reviewed it. Hermes scans it before adding it.")
            }
        }
    }

    private func trust(_ o: SkillOffer) -> String {
        switch o.trust {
        case "builtin": "From Hermes"
        case "trusted": "Trusted · \(o.repo)"
        default: "Community · \(o.repo)"
        }
    }

    private func search() async {
        guard let api = app.api else {
            loading = false
            return
        }
        loading = found.isEmpty
        do {
            found = try await api.findSkills(query.trimmingCharacters(in: .whitespaces))
            problem = nil
        } catch {
            guard !error.isCancellation else { return }
            problem = error.friendly
            found = []
        }
        loading = false
    }

    private func add(_ o: SkillOffer) async {
        guard let api = app.api else { return }
        busy = o.id
        defer { busy = nil }
        await app.attempt {
            if let action = try await api.installSkill(o.identifier) {
                let end = try await app.follow(action)
                if let c = end.code, c != 0 {
                    throw HermesError.http(500, end.lines.last(where: { !$0.isEmpty }) ?? "It couldn’t be added.")
                }
            }
            added.insert(o.id)
        }
    }
}
