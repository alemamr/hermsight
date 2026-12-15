import HermsightKit
import SwiftUI

/// Everything about the person's own Hermes in one place.
struct HermesHub: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            Section("What it can do") {
                link("Abilities", "Web, browser, terminal, files and more", "wrench.and.screwdriver.fill", .blue) {
                    AbilitiesView()
                }
                link("Skills", "Know-how for particular jobs", "wand.and.stars", .purple) { SkillsView() }
                link("Plugins", "Add new features to Hermes", "puzzlepiece.extension.fill", .indigo) { PluginsView() }
                link("Connected apps", "Mail, calendars, documents and more", "link", .teal) { ConnectionsView() }
                link("Channels", "Where else you can reach it", "bubble.left.and.bubble.right.fill", .green) {
                    ChannelsView()
                }
            }
            Section("Who it is") {
                link("Personality", "How it speaks and behaves", "theatermasks.fill", .pink) { PersonalityView() }
                link("Memory", "What it remembers about you", "brain.head.profile", .purple) { MemoryView() }
                link("Voice", "Dictation and reading aloud", "waveform", .mint) { VoiceView() }
            }
            Section("Your computer") {
                link("Usage", "Tokens, cost and models", "chart.bar.fill", .orange) { UsageView() }
                link("Files", "Look through your files", "folder.fill", .blue) {
                    FilesView(path: "~/.hermes", title: "Files")
                }
                link("Status", "Processor, memory and disk", "desktopcomputer", .gray) { SystemView() }
                link("Updates and upkeep", "Update, restart, check", "arrow.triangle.2.circlepath", .green) {
                    UpkeepView()
                }
            }
        }
        .navigationTitle("Manage Hermes")
    }

    private func link(
        _ title: String, _ text: String, _ symbol: String, _ tint: Color, @ViewBuilder to: @escaping () -> some View
    ) -> some View {
        NavigationLink {
            to()
        } label: {
            HStack(spacing: 12) {
                Glyph(symbol: symbol, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct VoiceView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.dictation) private var dictation = false
    @AppStorage(Prefs.hermesVoice) private var voice = false

    var body: some View {
        List {
            Section {
                Picker("Dictation", selection: $dictation) {
                    Text("This iPhone").tag(false)
                    Text("Hermes").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Dictation")
            } footer: {
                Text(
                    dictation
                        ? "What you say is sent to your computer and written down by the speech recognition you set up in Hermes."
                        : "What you say becomes text on this iPhone and never leaves it as sound.")
            }
            Section {
                Picker("Reading aloud", selection: $voice) {
                    Text("This iPhone").tag(false)
                    Text("Hermes").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Button("Try it", systemImage: "play.fill") {
                    Speaker.shared.speak("This is how I sound when I read to you.", app)
                }
            } header: {
                Text("Reading aloud")
            } footer: {
                Text(
                    voice
                        ? "Uses the voice you chose in Hermes. Depending on that choice, the text may go to the voice’s provider."
                        : "Uses the voice chosen in iOS Settings.")
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { Speaker.shared.stop() }
    }
}
