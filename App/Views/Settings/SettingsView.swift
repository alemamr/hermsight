import HermsightKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(PushModel.self) private var push
    @AppStorage(Prefs.accent) private var accent = AccentTheme.bronze.rawValue
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(Prefs.lock) private var lock = false
    @AppStorage(Prefs.hideInSwitcher) private var hide = true
    @AppStorage(Prefs.haptics) private var haptics = true
    @AppStorage(Prefs.toolDetails) private var toolDetails = false
    @AppStorage(Prefs.progress) private var progress = true
    @AppStorage(Prefs.stopGuard) private var stopGuard = StopGuard.ask.rawValue
    @State private var signingOut = false
    @State private var reporting = false

    var body: some View {
        @Bindable var router = router
        NavigationStack {
            List {
                Section {
                    if app.isDemo {
                        Label("Sample data", systemImage: "theatermasks")
                        Button("Connect to your Hermes") { Task { await app.signOut() } }
                    } else if let s = app.server {
                        LabeledContent {
                            Text(state).foregroundStyle(app.connection == .online ? .green : .secondary)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(s.name)
                                Text(s.url.host() ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if app.connection != .online { Button("Fix the connection") { app.router.fixing = true } }
                        if app.needsSignIn || app.connection == .signInRequired {
                            Button("Sign in again") { app.needsSignIn = true }
                        }
                    }
                    NavigationLink {
                        HermesHub()
                    } label: {
                        HStack(spacing: 12) {
                            Glyph(symbol: "slider.horizontal.3", tint: .accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Manage Hermes").font(.body.weight(.medium))
                                Text("Skills, plugins, apps, memory, voice")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Your Hermes")
                }

                Section {
                    NavigationLink {
                        NotificationSettings()
                    } label: {
                        Label("Notifications", systemImage: "bell.badge")
                    }
                    NavigationLink {
                        BriefSettings()
                    } label: {
                        Label("Brief and reminders", systemImage: "sun.horizon")
                    }
                    NavigationLink {
                        AlertsView()
                    } label: {
                        Label("Board alerts", systemImage: "bell.and.waves.left.and.right")
                    }
                    NavigationLink {
                        GoalsView()
                    } label: {
                        Label("Goals", systemImage: "target")
                    }
                    if progress {
                        NavigationLink {
                            MomentumView()
                        } label: {
                            Label("Progress and badges", systemImage: "trophy")
                        }
                    }
                }
                Section("Look and feel") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                    }
                    Picker("Accent", selection: $accent) {
                        ForEach(AccentTheme.allCases) { t in
                            Label {
                                Text(t.title)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(t.color)
                            }.tag(t.rawValue)
                        }
                    }
                    Toggle("Keep steps open in older messages", isOn: $toolDetails)
                    Toggle("Haptics", isOn: $haptics)
                    Toggle("Progress and badges", isOn: $progress)
                }
                Section {
                    Picker("Stop button", selection: $stopGuard) {
                        ForEach(StopGuard.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } header: {
                    Text("Chats")
                } footer: {
                    Text((StopGuard(rawValue: stopGuard) ?? .ask).footer)
                }
                Section {
                    NavigationLink {
                        PrivacyView()
                    } label: {
                        Label("Where your data goes", systemImage: "hand.raised")
                    }
                    Toggle("Require Face ID", isOn: $lock)
                    Toggle("Hide in the app switcher", isOn: $hide)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Locks after 30 seconds away.")
                }

                Section("Help") {
                    Button {
                        reporting = true
                    } label: {
                        Label("Report a problem", systemImage: "exclamationmark.bubble")
                    }
                    if let u = Links.support {
                        Link(destination: u) { Label("Support", systemImage: "questionmark.circle") }
                    }
                    if let u = Links.privacy {
                        Link(destination: u) { Label("Privacy policy", systemImage: "doc.text") }
                    }
                    if let u = Links.source {
                        Link(destination: u) {
                            Label("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                }
                Section {
                    if app.server != nil { Button("Sign out", role: .destructive) { signingOut = true } }
                    LabeledContent(
                        "App version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                    )
                    if !app.serverVersion.isEmpty && !app.isDemo {
                        LabeledContent("Hermes version", value: app.serverVersion)
                    }
                } footer: {
                    Text(
                        "Hermsight is an independent app for Hermes Agent and isn’t affiliated with Nous Research.")
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(isPresented: $router.managing) { HermesHub() }
            .sheet(isPresented: $reporting) { ReportView(report: .init(kind: .bug)) }
            .confirmationDialog("Sign out?", isPresented: $signingOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await app.signOut() } }
            } message: {
                Text(
                    "This removes cached chats, boards and unsent messages from this iPhone. Nothing on your computer is deleted."
                )
            }
        }
    }

    private var state: String {
        switch app.connection {
        case .online: "Connected"
        case .connecting: "Connecting"
        case .offline: "Offline"
        case .signInRequired: "Signed out"
        case .signInDown: "Waiting for your computer’s sign-in"
        }
    }
}
