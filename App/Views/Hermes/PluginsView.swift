import HermsightKit
import SwiftUI

/// What's installed in Hermes, what could be, and a way to add one from anywhere.
struct PluginsView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var mine = true
    @State private var busy: Set<String> = []
    @State private var removing: PluginRow?
    @State private var offer: PluginOffer?
    @State private var adding = false
    @State private var stamp = 0

    var body: some View {
        Fetched(title: "Plugins", sample: DemoData.plugins, stamp: stamp) { api in
            async let p = api.plugins()
            async let c = try? api.pluginCatalog()
            return try await (p, c ?? [])
        } content: { value, reload in
            let (plugins, offers) = value.wrappedValue
            Section {
                Picker("Show", selection: $mine) {
                    Text("Installed").tag(true)
                    Text("Discover").tag(false)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if mine {
                let added = useful(plugins.filter { $0.source != "bundled" && fits($0.name, $0.summary) })
                let own = useful(plugins.filter { $0.source == "bundled" && fits($0.name, $0.summary) })
                if !added.isEmpty { Section("Added by you") { ForEach(added) { row($0, value, reload) } } }
                if !own.isEmpty { Section("Comes with Hermes") { ForEach(own) { row($0, value, reload) } } }
            } else {
                ForEach(offers.filter { fits($0.name, $0.summary) }.sorted(by: Self.before)) { o in
                    Button {
                        offer = o
                    } label: {
                        HStack(spacing: 12) {
                            Glyph(symbol: "puzzlepiece.extension.fill", tint: .indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Wording.title(o.name)).font(.body.weight(.medium))
                                Text(Wording.oneLine(o.summary)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            if o.installed {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .accessibilityLabel("Installed")
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .searchable(text: $query)
        .toolbar { Button("Add from an address", systemImage: "plus") { adding = true } }
        .sheet(item: $offer, onDismiss: { stamp += 1 }) { PluginOfferSheet(offer: $0) }
        .sheet(isPresented: $adding, onDismiss: { stamp += 1 }) { AddPluginSheet() }
        .confirmationDialog(
            "Remove “\(removing?.name ?? "")”?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { p in
            Button("Remove", role: .destructive) {
                Task {
                    await app.attempt { try await app.api?.removePlugin(p.name) }
                    stamp += 1
                }
            }
        } message: { _ in
            Text("Its files are deleted from your computer.")
        }
    }

    /// What is switched on comes first, since that is what the person uses.
    private func useful(_ rows: [PluginRow]) -> [PluginRow] {
        rows.sorted { a, b in
            a.enabled != b.enabled
                ? a.enabled : Wording.title(a.name).localizedCompare(Wording.title(b.name)) == .orderedAscending
        }
    }

    /// In Discover: what isn't installed yet, with Hermes's own and reviewed ones ahead of the community's.
    private static func before(_ a: PluginOffer, _ b: PluginOffer) -> Bool {
        func rank(_ o: PluginOffer) -> Int {
            (o.installed ? 10 : 0)
                + (["official": 0, "core": 0, "verified": 1, "trusted": 1][o.tier.lowercased()] ?? 2)
        }
        return rank(a) != rank(b)
            ? rank(a) < rank(b) : Wording.title(a.name).localizedCompare(Wording.title(b.name)) == .orderedAscending
    }

    private func fits(_ n: String, _ t: String) -> Bool {
        query.isEmpty || n.localizedCaseInsensitiveContains(query) || t.localizedCaseInsensitiveContains(query)
    }

    private func row(
        _ p: PluginRow, _ value: Binding<([PluginRow], [PluginOffer])>, _ reload: @escaping () async -> Void
    ) -> some View {
        SwitchRow(
            title: Wording.title(p.name), text: String(Wording.oneLine(p.summary).characters),
            symbol: "puzzlepiece.extension.fill", tint: .indigo, on: p.enabled,
            note: p.needsSignIn ? "Needs setup on your computer" : nil
        ) { on in
            Task {
                guard let i = value.wrappedValue.0.firstIndex(where: { $0.id == p.id }), !busy.contains(p.id) else {
                    return
                }
                busy.insert(p.id)
                defer { busy.remove(p.id) }
                value.wrappedValue.0[i].enabled = on
                do {
                    try await app.api?.setPlugin(p.name, on: on)
                    app.toast("Takes effect in new chats")
                } catch {
                    if let n = value.wrappedValue.0.firstIndex(where: { $0.id == p.id }) {
                        value.wrappedValue.0[n].enabled = !on
                    }
                    if !error.isCancellation { app.toast(error.friendly) }
                }
            }
        }
        .disabled(busy.contains(p.id))
        .swipeActions {
            if p.canRemove { Button("Remove", systemImage: "trash", role: .destructive) { removing = p } }
            if p.canUpdate {
                Button("Update", systemImage: "arrow.down.circle") {
                    Task {
                        await app.attempt {
                            try await app.api?.updatePlugin(p.name)
                            app.toast("\(p.name) is up to date")
                        }
                        await reload()
                    }
                }
                .tint(.blue)
            }
        }
    }
}

private struct PluginOfferSheet: View {
    let offer: PluginOffer
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var done = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section { DetailText(text: offer.summary) }
                Section {
                    if !offer.maker.isEmpty { LabeledContent("By", value: offer.maker) }
                    if !offer.category.isEmpty { LabeledContent("Kind", value: offer.category.capitalized) }
                    if let u = URL(string: offer.repo), u.scheme == "https" {
                        Link(destination: u) {
                            Label("See the code", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                } footer: {
                    Text(
                        "A plugin runs on your computer with Hermes’s access. Install only what you trust. Hermes scans it first."
                    )
                }
                if let problem { Section { Text(problem).foregroundStyle(.red) } }
                Section {
                    if busy {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Installing on your computer").foregroundStyle(.secondary)
                        }
                    } else if done || offer.installed {
                        Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Install and turn on", systemImage: "arrow.down.circle.fill") {
                            Task { await install() }
                        }
                        .disabled(app.api == nil)
                    }
                }
            }
            .navigationTitle(Wording.title(offer.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(busy)
    }

    private func install() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            let v = try await api.installPlugin(offer.repo, enable: true)
            if v["ok"].bool == false { problem = v["error"].string ?? "It couldn’t be installed." } else { done = true }
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}

private struct AddPluginSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("owner/name or https://…", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } footer: {
                    Text(
                        "A plugin runs on your computer with Hermes’s access. Install only what you trust. Hermes scans it first."
                    )
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle("Add a plugin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Install") { Task { await install() } }
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || app.api == nil)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(busy)
    }

    private func install() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            let v = try await api.installPlugin(address.trimmingCharacters(in: .whitespacesAndNewlines), enable: true)
            if v["ok"].bool == false {
                problem = v["error"].string ?? "It couldn’t be installed."
            } else {
                app.toast("Installed. It’s used in new chats.")
                dismiss()
            }
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}
