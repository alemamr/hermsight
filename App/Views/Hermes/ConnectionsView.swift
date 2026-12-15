import HermsightKit
import SwiftUI

/// Apps and services Hermes may use.
struct ConnectionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @State private var adding = false
    @State private var setup: ServerOffer?
    @State private var keyed: ConnectableApp?
    @State private var removing: ServerRow?
    @State private var busy: String?
    @State private var signingIn: SignInFlow?
    @State private var stamp = 0

    var body: some View {
        Fetched(title: "Connected apps", sample: DemoData.connections, stamp: stamp) { api in
            async let s = api.servers()
            async let c = try? api.serverCatalog()
            return try await (s, c ?? [])
        } content: { value, reload in
            let (servers, offers) = value.wrappedValue
            if !servers.isEmpty {
                Section("Connected") {
                    ForEach(servers) { s in
                        SwitchRow(
                            title: ConnectableApp.all.first { $0.id == s.name.lowercased() }?.title
                                ?? Wording.title(s.name),
                            text: s.tools > 0 ? "\(s.tools) actions" : s.detail, symbol: "link",
                            tint: .teal, on: s.enabled
                        ) { on in
                            Task {
                                guard let i = value.wrappedValue.0.firstIndex(of: s) else { return }
                                value.wrappedValue.0[i].enabled = on
                                await app.attempt { try await app.api?.setServer(s.name, on: on) }
                                await reload()
                            }
                        }
                        .disabled(busy == s.name)
                        .contextMenu { actions(s, reload) }
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) { removing = s }
                            Button("Test", systemImage: "stethoscope") { Task { await test(s) } }.tint(.blue)
                        }
                    }
                }
            }
            let apps = ConnectableApp.missing(from: servers).filter {
                query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                    || $0.summary.localizedCaseInsensitiveContains(query)
            }
            if !apps.isEmpty {
                Section {
                    ForEach(apps) { a in
                        Button {
                            if case .key = a.access { keyed = a } else { Task { await connect(a, key: "", reload) } }
                        } label: {
                            HStack(spacing: 12) {
                                Glyph(symbol: Self.symbol(a), tint: .teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.title).font(.body.weight(.medium))
                                    Text(a.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer(minLength: 4)
                                if busy == a.id {
                                    ProgressView()
                                } else {
                                    Text(Self.verb(a)).font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .foregroundStyle(.primary)
                        .disabled(busy != nil || app.api == nil)
                    }
                } header: {
                    Text(servers.isEmpty ? "Connect an app" : "More to connect")
                } footer: {
                    Text(
                        "Hermes connects to these from your computer. This iPhone never talks to them. For anything not listed, use the plus."
                    )
                }
            }
            let listed = offers.filter { !$0.installed && fits($0) }
            if !listed.isEmpty {
                Section("From Hermes") {
                    ForEach(listed) { o in
                        Button {
                            if o.keys.isEmpty { Task { await connect(o, [:], reload) } } else { setup = o }
                        } label: {
                            HStack(spacing: 12) {
                                Glyph(symbol: "plus.app.fill", tint: .teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.name.capitalized).font(.body.weight(.medium))
                                    Text(o.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer(minLength: 4)
                                if busy == o.name {
                                    ProgressView()
                                } else {
                                    Text(o.signsIn ? "Sign in" : o.keys.isEmpty ? "Add" : "Set up")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .foregroundStyle(.primary)
                        .disabled(busy != nil || app.api == nil)
                    }
                }
            }
        }
        .sheet(item: $keyed) { a in
            AppKeySheet(app: a) { key in
                await connect(a, key: key, {})
                stamp += 1
            }
        }
        .sheet(item: $setup) { o in
            KeyForm(title: o.name.capitalized, keys: o.keys) { keys in
                _ = try await app.api?.install(o, keys: keys)
                stamp += 1
            }
        }
        .sheet(isPresented: $adding, onDismiss: { stamp += 1 }) { AddServerSheet() }
        .confirmationDialog(
            "Disconnect “\(removing?.name ?? "")”?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { s in
            Button("Disconnect", role: .destructive) {
                Task {
                    await app.attempt { try await app.api?.removeServer(s.name) }
                    stamp += 1
                }
            }
        }
        .searchable(text: $query)
        .toolbar { Button("Add by address", systemImage: "plus") { adding = true } }
        .onDisappear {
            // A sign-in nobody is waiting for would block the next try.
            if let f = signingIn, let api = app.api { Task { try? await api.cancelSignIn(f.id) } }
        }
    }

    @ViewBuilder private func actions(_ s: ServerRow, _ reload: @escaping () async -> Void) -> some View {
        Button("Test", systemImage: "stethoscope") { Task { await test(s) } }
        Button("Sign in", systemImage: "person.badge.key") {
            Task {
                await signIn(s.name)
                await reload()
            }
        }
        Button("Remove", systemImage: "trash", role: .destructive) { removing = s }
    }

    private func fits(_ o: ServerOffer) -> Bool {
        query.isEmpty || o.name.localizedCaseInsensitiveContains(query)
            || o.summary.localizedCaseInsensitiveContains(query)
    }

    private func connect(_ o: ServerOffer, _ keys: [String: String], _ reload: @escaping () async -> Void) async {
        guard let api = app.api else { return }
        busy = o.name
        defer { busy = nil }
        await app.attempt {
            let v = try await api.install(o, keys: keys)
            if let action = v["action"].string, v["background"].bool == true {
                let end = try await app.follow(action)
                if let c = end.code, c != 0 { throw HermesError.http(500, end.lines.last ?? "It couldn’t be added.") }
            }
        }
        await reload()
        if o.signsIn { await signIn(o.name) }
        await reload()
    }

    private static func symbol(_ a: ConnectableApp) -> String {
        switch a.access {
        case .open: "book.fill"
        case .signIn: "person.crop.circle.badge.plus"
        case .key: "key.fill"
        }
    }
    private static func verb(_ a: ConnectableApp) -> String {
        switch a.access {
        case .open: "Add"
        case .signIn: "Sign in"
        case .key: "Set up"
        }
    }

    /// Adds one of the listed apps, then opens its sign-in page when it has one.
    private func connect(_ a: ConnectableApp, key: String, _ reload: @escaping () async -> Void) async {
        guard let api = app.api else { return }
        busy = a.id
        defer { busy = nil }
        var added = false
        await app.attempt {
            try await api.addServer(name: a.id, url: a.address, signIn: a.access == .signIn, token: key)
            added = true
        }
        await reload()
        guard added else { return }
        if a.access == .signIn { await signIn(a.id) } else { app.toast("\(a.title) is connected") }
        await reload()
    }

    private func test(_ s: ServerRow) async {
        busy = s.name
        defer { busy = nil }
        await app.attempt {
            guard let v = try await app.api?.testServer(s.name) else { return }
            let n = v["tools"].array?.count ?? 0
            app.toast(
                v["ok"].bool == true ? "\(s.name) works: \(n) actions" : v["error"].string ?? "It didn’t answer.")
        }
    }

    private func signIn(_ name: String) async {
        guard let api = app.api else { return }
        await app.attempt {
            guard var f = try await api.signIn(server: name) else { return }
            signingIn = f
            defer { signingIn = nil }
            guard let page = f.page else {
                throw HermesError.http(400, f.problem.isEmpty ? "There’s no sign-in page for this." : f.problem)
            }
            openURL(page)
            let end = ContinuousClock.now + .seconds(300)
            while ContinuousClock.now < end {
                try await Task.sleep(for: .seconds(2))
                f = try await api.signIn(flow: f.id) ?? f
                if f.status == "approved" || f.status == "complete" || f.status == "success" {
                    app.toast("\(name.capitalized) is connected")
                    return
                }
                if f.status == "error" || f.status == "cancelled" {
                    throw HermesError.http(400, f.problem.isEmpty ? "The sign-in didn’t finish." : f.problem)
                }
            }
            try? await api.cancelSignIn(f.id)
        }
    }
}

private struct AddServerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var signIn = false
    @State private var busy = false
    @State private var problem: String?

    private var valid: Bool {
        !name.isEmpty && URL(string: url)?.host() != nil && ["https", "http"].contains(URL(string: url)?.scheme ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("https://…", text: $url).keyboardType(.URL)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Section {
                    Toggle("Sign in on its website", isOn: $signIn)
                    if !signIn { SecureField("Access key, if it needs one", text: $token) }
                } footer: {
                    Text("For any server that speaks MCP. The key goes to your Hermes only.")
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle("Connect an app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Add") { Task { await add() } }.disabled(!valid || app.api == nil)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() async {
        busy = true
        defer { busy = false }
        let id = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        do {
            try await app.api?.addServer(name: id, url: url, signIn: signIn, token: token)
            token = ""
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}

/// An app that wants a key: where to make one, a step at a time, and one place to paste it.
private struct AppKeySheet: View {
    let app: ConnectableApp
    let connect: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if case .key(let steps, let page) = app.access {
                    Section("How to get a key") {
                        ForEach(Array(steps.enumerated()), id: \.offset) { n, line in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(n + 1)").font(.footnote.bold().monospacedDigit()).foregroundStyle(.tint)
                                Text(line).font(.subheadline)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        if let url = URL(string: page) {
                            Button("Open \(url.host() ?? "the page")", systemImage: "arrow.up.right.square") {
                                openURL(url)
                            }
                        }
                    }
                }
                Section {
                    HStack {
                        SecureField("Paste the key here", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if key.isEmpty {
                            PasteButton(payloadType: String.self) { found in
                                if let s = found.first { key = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                            }
                            .labelStyle(.iconOnly)
                            .buttonBorderShape(.capsule)
                        }
                    }
                } footer: {
                    Text("The key goes to your Hermes only. Nothing is kept on this iPhone.")
                }
                Section {
                    if busy {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Button("Connect \(app.title)") {
                            Task {
                                busy = true
                                await connect(key.trimmingCharacters(in: .whitespacesAndNewlines))
                                key = ""
                                busy = false
                                dismiss()
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationTitle(app.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
