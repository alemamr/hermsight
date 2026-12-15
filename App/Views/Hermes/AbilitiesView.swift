import HermsightKit
import SwiftUI

/// What Hermes may use while it works.
struct AbilitiesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Fetched(title: "Abilities", sample: DemoData.abilities) {
            try await $0.toolsets()
        } content: { value, _ in
            Section {
                ForEach(value.wrappedValue) { t in
                    let look = Self.look(t.name)
                    SwitchRow(
                        title: t.label, text: t.summary.replacingOccurrences(of: "_", with: " "), symbol: look.0,
                        tint: look.1, on: t.enabled, note: t.configured ? nil : "Needs setup on your computer"
                    ) { on in
                        Task {
                            guard let i = value.wrappedValue.firstIndex(where: { $0.id == t.id }) else { return }
                            value.wrappedValue[i].enabled = on
                            do { try await app.api?.setToolset(t.name, on: on) } catch {
                                if let n = value.wrappedValue.firstIndex(where: { $0.id == t.id }) {
                                    value.wrappedValue[n].enabled = !on
                                }
                                if !error.isCancellation { app.toast(error.friendly) }
                            }
                        }
                    }
                }
            } footer: {
                Text("Changes apply to new chats.")
            }
        }
    }

    static func look(_ n: String) -> (String, Color) {
        switch n {
        case "web", "search", "x_search": ("magnifyingglass", .blue)
        case "browser": ("safari.fill", .teal)
        case "terminal": ("terminal.fill", .green)
        case "file", "coding": ("doc.fill", .orange)
        case "vision", "image_gen": ("photo.fill", .pink)
        case "video", "video_gen": ("film.fill", .pink)
        case "skills": ("wand.and.stars", .purple)
        case "memory", "session_search": ("brain.head.profile", .purple)
        case "todo", "kanban": ("checklist", .indigo)
        case "tts", "voice": ("speaker.wave.2.fill", .mint)
        case "cronjob": ("clock.fill", .orange)
        case "delegation": ("person.2.fill", .indigo)
        case "code_execution": ("curlybraces", .green)
        case "messaging", "discord", "discord_admin": ("bubble.left.and.bubble.right.fill", .blue)
        case "homeassistant": ("house.fill", .orange)
        case "computer_use": ("cursorarrow.motionlines", .teal)
        default: ("wrench.and.screwdriver.fill", .gray)
        }
    }
}

/// Where else Hermes can be reached.
struct ChannelsView: View {
    @Environment(AppModel.self) private var app
    @State private var setup: ChannelRow?
    @State private var stamp = 0
    @State private var query = ""

    var body: some View {
        Fetched(title: "Channels", sample: DemoData.channels, stamp: stamp) {
            try await $0.channels()
        } content: { value, reload in
            let shown = value.wrappedValue.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            let used = shown.filter { $0.enabled || $0.configured }
            if !used.isEmpty { Section("In use") { ForEach(used) { row($0, reload) } } }
            Section {
                ForEach(shown.filter { !($0.enabled || $0.configured) }) { row($0, reload) }
            } header: {
                Text(used.isEmpty ? "Available" : "More")
            } footer: {
                Text("A new channel starts working after Hermes restarts.")
            }
        }
        .sheet(item: $setup) { c in
            ChannelSetup(channel: c) { stamp += 1 }
        }
        .searchable(text: $query)
    }

    private func row(_ c: ChannelRow, _ reload: @escaping () async -> Void) -> some View {
        Button {
            setup = c
        } label: {
            let guide = ChannelGuide.of(c.id, summary: c.summary)
            HStack(spacing: 12) {
                Glyph(
                    symbol: UIImage(systemName: guide.symbol) == nil ? "bubble.left.fill" : guide.symbol,
                    tint: Color(board: guide.accent))
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.body.weight(.medium))
                    Text(c.problem.isEmpty ? (c.state == "connected" ? "Connected" : guide.what) : c.problem)
                        .font(.caption)
                        .foregroundStyle(c.problem.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                if c.state == "connected" {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                } else if !c.configured {
                    Text("Set up").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .swipeActions {
            if c.configured {
                Button(c.enabled ? "Turn off" : "Turn on", systemImage: "power") {
                    Task {
                        await app.attempt { try await app.api?.setChannel(c.id, on: !c.enabled) }
                        await reload()
                    }
                }
                .tint(c.enabled ? .orange : .green)
                Button("Test", systemImage: "stethoscope") {
                    Task {
                        await app.attempt {
                            if let r = try await app.api?.testChannel(c.id) {
                                app.toast(r.message.isEmpty ? (r.ok ? "It works" : "It didn’t answer") : r.message)
                            }
                        }
                    }
                }
                .tint(.blue)
            }
        }
    }
}
