import AVFoundation
import HermsightKit
import SwiftUI

struct LooseEndsSection: View {
    @Environment(ProModel.self) private var pro
    var body: some View {
        let all = pro.loose
        if !all.isEmpty {
            Section("Loose ends") {
                ForEach(all.prefix(3)) { LooseEndRow(end: $0) }
                if all.count > 3 { NavigationLink(value: "loose") { Text("All \(all.count) loose ends") } }
            }
        }
    }
}

struct LooseEndRow: View {
    let end: LooseEnd
    @Environment(ProModel.self) private var pro
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size
    @State private var confirming = false
    var body: some View {
        Button {
            confirming = true
        } label: {
            HStack(alignment: .top, spacing: 12) {
                if !size.isAccessibilitySize {
                    Image(systemName: look.0)
                        .foregroundStyle(look.1)
                        .font(.title3)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(end.title).font(.body.weight(.medium)).lineLimit(2)
                    Text(end.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect).accessibilityElement(children: .combine)
        }
        .tint(.primary)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Done", systemImage: "checkmark") { withAnimation { pro.close(end) } }.tint(.green)
            Button("Later", systemImage: "clock") { withAnimation { pro.snooze(end, days: 3) } }.tint(.orange)
        }
        .confirmationDialog(end.title, isPresented: $confirming, titleVisibility: .visible) {
            if !end.prompt.isEmpty { Button(ask) { pro.handle(end) } }
            if let s = end.sessionID {
                Button("Open result") {
                    pro.handle(end)
                    app.openChat(s)
                }
            }
            if let b = end.boardID { Button("Open board") { app.openBoard(b) } }
            if end.jobID != nil { Button("Open automations") { app.router.tab = .automations } }
            Button("Done") { withAnimation { pro.close(end) } }
            Button("Remind me in 3 days") { withAnimation { pro.snooze(end, days: 3) } }
        } message: {
            Text(end.prompt.isEmpty ? end.detail : "\(end.detail)\n\nHermes would be asked: \(end.prompt.prefix(260))")
        }
    }

    private var ask: String {
        switch end.kind {
        case .noReply: "Check for a reply and draft a follow-up"
        case .soon: "Help me get ready"
        case .failing: "Find out why"
        case .stale: "Update it now"
        default: "Ask Hermes to help"
        }
    }

    private var look: (String, Color) {
        switch end.kind {
        case .soon: ("calendar", .blue)
        case .overdue: ("exclamationmark.circle.fill", .red)
        case .noReply: ("envelope.open.fill", .orange)
        case .failing: ("exclamationmark.triangle.fill", .red)
        case .stale: ("clock.badge.exclamationmark", .orange)
        case .unread: ("tray.full.fill", .purple)
        }
    }
}

struct LooseEndsList: View {
    @Environment(ProModel.self) private var pro
    @Environment(AppModel.self) private var app
    var body: some View {
        let groups: [(String, [LooseEnd.Kind])] = [
            ("Coming up", [.soon]), ("Past their date", [.overdue]), ("Gone quiet", [.noReply]),
            ("Not working", [.failing, .stale]), ("Unread for days", [.unread]),
        ]
        List {
            ForEach(groups, id: \.0) { name, kinds in
                let l = pro.loose.filter { kinds.contains($0.kind) }
                if !l.isEmpty { Section(name) { ForEach(l) { LooseEndRow(end: $0) } } }
            }
        }
        .overlay {
            if pro.loose.isEmpty {
                ContentUnavailableView(
                    "Nothing is slipping", systemImage: "checkmark.circle",
                    description: Text(
                        "Hermsight looks for dates coming up, replies that never came, and results you haven’t read."
                    ))
            }
        }
        .navigationTitle("Loose ends").navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.refreshAll() }
    }
}

// MARK: Brief

struct BriefView: View {
    @Environment(AppModel.self) private var app
    @Environment(ProModel.self) private var pro
    @State private var speaking = false
    var body: some View {
        let b = pro.brief
        List {
            if !b.isEmpty {
                Section {
                    Text(b.headline)
                        .font(.title3.weight(.semibold))
                        .listRowBackground(Color.clear)
                        .listRowInsets(.init(top: 0, leading: 4, bottom: 0, trailing: 4))
                }
            }
            ForEach(b.sections) { s in
                Section {
                    ForEach(s.lines, id: \.self) { Text($0) }
                } header: {
                    Label(s.title, systemImage: s.icon)
                }
            }
        }
        .overlay {
            if b.isEmpty {
                ContentUnavailableView(
                    "All caught up", systemImage: "checkmark.circle", description: Text("Nothing needs you right now."))
            }
        }
        .navigationTitle("Your brief").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !b.isEmpty {
                Button(speaking ? "Stop" : "Listen", systemImage: speaking ? "stop.fill" : "speaker.wave.2.fill") {
                    if speaking { Speaker.shared.stop() } else { Speaker.shared.speak(b.spoken, app) }
                    speaking.toggle()
                }
            }
        }
        .task(id: speaking) {
            while speaking, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                if !Speaker.shared.isSpeaking { speaking = false }
            }
        }
        .onDisappear { Speaker.shared.stop() }
    }
}

struct BriefSettings: View {
    @Environment(ProModel.self) private var pro
    @Environment(PushModel.self) private var push
    @AppStorage(Prefs.briefOn) private var on = false
    @AppStorage(Prefs.briefTime) private var minutes = 480
    @AppStorage(Prefs.reminders) private var reminders = true
    var body: some View {
        Form {
            Section {
                Toggle("Morning brief", isOn: $on)
                if on {
                    DatePicker(
                        "Time",
                        selection: Binding(
                            get: {
                                Calendar.current.date(
                                    bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
                            },
                            set: {
                                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                                minutes = (c.hour ?? 8) * 60 + (c.minute ?? 0)
                            }), displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text("It’s put together on your iPhone from the last time Hermsight checked your computer.")
            }
            Section {
                Toggle("Remind me about dates on boards", isOn: $reminders)
            } footer: {
                Text("An hour before anything with a time, or 9 in the morning for whole days.")
            }
            if push.permission != .allowed {
                Section { Button("Turn on notifications") { Task { await push.ask() } } }
            }
        }
        .navigationTitle("Brief and reminders").navigationBarTitleDisplayMode(.inline)
        .onChange(of: [on ? 1 : 0, minutes, reminders ? 1 : 0]) { pro.rethink() }
    }
}
