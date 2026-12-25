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
                Button {
                    app.browser.open()
                } label: {
                    HStack(spacing: 12) {
                        Glyph(symbol: "safari.fill", tint: .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Browser").font(.body.weight(.medium))
                            Text("Watch Hermes’s browser live and take control").font(.caption).foregroundStyle(
                                .secondary)
                        }
                    }
                }
                .tint(.primary)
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
                link("Made for you", "Pages, games, documents and pictures", "square.stack.fill", .pink) { MadeView() }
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
