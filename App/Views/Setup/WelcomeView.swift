import HermsightKit
import SwiftUI

struct WelcomeView: View {
    let start: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    AppMark()
                    Text("Your Hermes agent,\nprivate on your iPhone").font(.largeTitle.bold())
                    Text(
                        "Hermsight connects straight to the Hermes running on your own computer. There’s no account and nothing in between."
                    )
                    .font(.body).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 20) {
                    Feature(
                        icon: "bubble.left.and.text.bubble.right.fill", title: "Chat that keeps up",
                        text: "Replies stream in, and messages you send offline go out when you’re back.")
                    Feature(
                        icon: "square.grid.2x2.fill", title: "Dashboards that stay current",
                        text: "Ask for a board once. Hermes keeps it updated, and it never gets lost in a chat.")
                    Feature(
                        icon: "bell.badge.fill", title: "Know when it’s done",
                        text: "Get told when a task finishes or needs your approval.")
                }
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Text("Free, with nothing to buy and nothing to sign up for.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(action: start) { Text("Get started").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Look around with sample data") { app.startDemo() }.controlSize(.large)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(.bar)
        }
    }

    private struct Feature: View {
        let icon: String, title: String, text: String
        var body: some View {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct SignInForm: View {
    let existing: ServerProfile?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = "hermes"
    @State private var password = ""
    @State private var busy = false
    @State private var visible = false
    @State private var error: String?
    @State private var problem: Diagnosis?
    @State private var scanning = false
    @FocusState private var focus: Field?
    private enum Field { case address, username, password }

    var body: some View {
        Form {
            Section {
                TextField("https://your-mac.tailnet.ts.net", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .address).submitLabel(.next).onSubmit { focus = .username }
            } header: {
                Text("Address")
            } footer: {
                Text("The same address you open the Hermes web app with.")
            }
            Section {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .username).submitLabel(.next).onSubmit { focus = .password }
                SecureField("Password", text: $password).textContentType(.password)
                    .focused($focus, equals: .password).submitLabel(.go).onSubmit { Task { await submit() } }
            } header: {
                Text("Sign in")
            } footer: {
                Text(
                    "Your password goes only to your own Hermes and isn’t saved. The sign-in is kept in this iPhone’s Keychain."
                )
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
            Section {
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Spacer()
                        if busy { ProgressView() } else { Text("Connect").fontWeight(.semibold) }
                        Spacer()
                    }
                }
                .disabled(busy || address.isEmpty || username.isEmpty || password.isEmpty)
            }
            if let problem {
                Section {
                    FixCard(diagnosis: problem).listRowInsets(EdgeInsets())
                    if problem.needsTailscale { Button("Open Tailscale") { SetupGuide.openTailscale() } }
                }
            }
            Section {
                Button("Scan a code instead", systemImage: "qrcode.viewfinder") { scanning = true }
            } footer: {
                // Someone signing in again already has the add-on: one short command makes a new code.
                Text(
                    existing == nil
                        ? "On your computer, run  \(SetupGuide.command)  It adds Hermsight’s helper to Hermes if it isn’t there yet, then shows a code. There’s no password to type."
                        : "On your computer, open Terminal and type  hermes hermsight  It shows a code to scan. There’s no password to type."
                )
                .textSelection(.enabled)
            }
        }
        .navigationTitle(existing == nil ? "Connect" : "Sign in again")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if existing != nil { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        }
        .sheet(isPresented: $scanning) { RescanSheet() }
        .onDisappear { visible = false }
        .onAppear {
            visible = true
            if let e = existing {
                address = e.url.absoluteString
                username = e.username
                focus = .password
            } else {
                focus = .address
            }
        }
    }

    private func submit() async {
        guard !busy else { return }
        guard let url = ServerAddress.normalize(address) else {
            error = HermesError.badAddress.friendly
            return
        }
        busy = true
        error = nil
        problem = nil
        defer { busy = false }
        do {
            try await app.signIn(url: url, username: username.trimmingCharacters(in: .whitespaces), password: password)
            password = ""
            Haptics.success()
            if existing != nil { dismiss() }
        } catch HermesError.unreachable {
            // Say exactly what is wrong instead of "can't connect", and sign in by itself once it's fixed.
            while !Task.isCancelled, visible {
                let d = await Doctor.examine(url)
                if d.isOK {
                    problem = nil
                    busy = false
                    await submit()
                    return
                }
                problem = d
                try? await Task.sleep(for: .seconds(3))
            }
        } catch {
            self.error = error.friendly
            if (error as? HermesError) == .badCredentials { focus = .password }
        }
    }
}
