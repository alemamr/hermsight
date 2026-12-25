import HermsightKit
import SwiftUI

/// Every claim here is one the person can check: the list of connections is the app's own, and the source is readable.
struct PrivacyView: View {
    @AppStorage(Prefs.dictation) private var dictation = false
    @Environment(AppModel.self) private var app
    @Environment(PushModel.self) private var push
    @State private var connections: [ConnectionLedger.Entry] = []
    @State private var erasing = false
    @State private var busy = false

    var body: some View {
        List {
            Section {
                Fact(
                    icon: "chart.bar.xaxis", title: "No analytics, no tracking, no ads",
                    text: "The app contains no code for any of them, and no other company’s code at all.")
                Fact(
                    icon: "person.crop.circle.badge.xmark", title: "No account with us",
                    text:
                        "There is nothing to sign up for, and nothing you type or make reaches the people who make Hermsight."
                )
                Fact(
                    icon: "doc.text.magnifyingglass", title: "No logs",
                    text: "The app writes no log of what you do, and sends no crash reports of its own.")
            }
            Section("What goes where") {
                Fact(
                    icon: "desktopcomputer", title: "Your computer",
                    text:
                        "Chats, boards and files travel only between this iPhone and the Hermes you connected\(app.server.flatMap { $0.url.host() }.map { " (\($0))" } ?? ""). The computer keeps a list of recent alerts for two weeks, so none is lost. It stays there."
                )
                Fact(
                    icon: "brain", title: "Your AI provider",
                    text:
                        "Hermes sends what it needs to the AI provider you chose in Hermes, under that provider’s terms. A model running on your own computer sends nothing."
                )
                Fact(
                    icon: "iphone", title: "This iPhone",
                    text:
                        "Recent chats and boards are kept so they open without a connection. They’re encrypted by iOS, left out of iCloud backup, and removed when you sign out."
                )
                Fact(
                    icon: "safari", title: "Pages Hermes makes",
                    text:
                        "They run on this iPhone, closed off. A page gets its own files from your computer and nothing from the internet. What it saves, such as your progress in a game, stays on this iPhone and in its backup, where no other page can read it, until you sign out. If one needs a well-known code library or font, the app names the site and asks you first."
                )
                Fact(icon: "bell", title: "Alerts", text: alerts)
                Fact(
                    icon: "mic", title: "Dictation",
                    text: dictation
                        ? "Sent to your own computer, where Hermes writes it down with what you set up there. The recording is deleted from this iPhone. Choose this iPhone instead in Settings, Manage Hermes, Voice."
                        : "Turned into text on this iPhone. Audio is never sent or kept.")
            }
            Section {
                if connections.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(connections) { c in
                    LabeledContent {
                        Text("\(c.count)×").monospacedDigit()
                    } label: {
                        Text(c.host).font(.callout.monospaced())
                        Ticking { Text("\(c.why), \(c.last.relative)") }
                    }
                }
            } header: {
                Text("Connections made since you opened the app")
            } footer: {
                Text(
                    "Kept in memory and forgotten when the app closes. Apple’s own notification connections are made by iOS. You can check this list against iOS: Settings, Privacy & Security, App Privacy Report."
                )
            }
            Section {
                Button("Erase everything on this iPhone", role: .destructive) { erasing = true }.disabled(busy)
            } footer: {
                Text(
                    "Signs out, and removes chats, boards, settings, keys and what pages saved from this iPhone. Your computer also forgets this iPhone. Nothing else on your computer changes."
                )
            }
        }
        .navigationTitle("Where your data goes").navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                connections = ConnectionLedger.shared.all
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .confirmationDialog("Erase everything on this iPhone?", isPresented: $erasing, titleVisibility: .visible) {
            Button("Erase", role: .destructive) {
                busy = true
                Task { await app.eraseEverything() }
            }
        } message: {
            Text("This can’t be undone.")
        }
    }

    private var alerts: String {
        let base =
            "Your computer locks each alert with a key only it and this iPhone have. Apple delivers it without being able to read it."
        let how =
            push.hasApplePush
            ? (push.macHasApple
                ? " Your computer sends it to Apple directly."
                : " On the way it passes a relay that can’t read it either and keeps nothing.") : ""
        return base + how
            + (push.ntfyEnabled
                ? " The ntfy app is also on: its server is told \(push.ntfyContents ? "what the alerts say, as you chose" : "only that something happened")."
                : "") + " Like any notification, Apple can see that one was sent, and when."
    }

    private struct Fact: View {
        let icon: String, title: String, text: String
        var body: some View {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .foregroundStyle(.tint)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2).accessibilityElement(children: .combine)
        }
    }
}
