import HermsightKit
import SwiftUI

struct ChatView: View {
    let store: ChatStore
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var atBottom = true
    @State private var jump = 0
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        @Bindable var router = app.router
        MessageList(store: store, atBottom: $atBottom, jump: jump)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    ConnectionBar()
                    // The plan stays in view while Hermes works through it, wherever the chat is scrolled.
                    if store.transcript.isRunning, let l = store.transcript.live, l.planTotal > 0 { PlanBar(live: l) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if Speaker.shared.isSpeaking, !Talk.shared.isOn(in: store) { ReadingBar() }
                    PromptCards(store: store)
                    if Talk.shared.isOn(in: store) {
                        TalkBar(store: store)
                    } else if let job = store.sessionID.flatMap(SessionRow.scheduledJobID(of:)) {
                        RunFooter(store: store, job: job)
                    } else if store.isReadOnly {
                        Text("This chat can be read here, but not continued from this app.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(12)
                            .glassEffect(.regular, in: .capsule)
                            .padding(.bottom, 10)
                    } else {
                        Composer(store: store) { jump += 1 }
                    }
                }
                .animation(still ? nil : .snappy(duration: 0.25), value: store.transcript.isRunning)
                .animation(still ? nil : .snappy(duration: 0.25), value: Speaker.shared.isSpeaking)
                .animation(still ? nil : .snappy(duration: 0.25), value: Talk.shared.phase == .off)
                // Over the bars rather than one of them, so showing it doesn't move the conversation.
                .overlay(alignment: .topTrailing) {
                    if !atBottom && !store.rows.isEmpty {
                        Button("Jump to latest", systemImage: "arrow.down") { jump += 1 }
                            .font(.headline)
                            .buttonStyle(IconTap())
                            .glassEffect(.regular.interactive(), in: .circle)
                            .padding(.trailing, 14)
                            .offset(y: -52)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: atBottom)
            }
            .navigationTitle(store.title)
            .navigationBarTitleDisplayMode(.inline)
            // A solid bar: a dark message sliding under a clear one tints it and hides the chat's name.
            .toolbarBackground(Color(.systemBackground), for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbarVisibility(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .principal) { ChatTitle(store: store) }
                ToolbarItem(placement: .primaryAction) { options }
            }
            .sheet(item: $router.chatPanel) { p in
                switch p {
                case .commands: CommandPalette(store: store)
                case .activity: ActivitySheet(store: store)
                case .model: ControlsSheet(store: store)
                }
            }
            .alert("Rename chat", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { store.rename(n) }
                }
            }
            .task(id: store.id) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled { await store.tick() }
                }
            }
            .onAppear {
                app.visibleChat = store.id
                store.open()
                app.inbox.opened(store.sessionID ?? store.id)
            }
            .onDisappear {
                if app.visibleChat == store.id { app.visibleChat = nil }
                router.chatPanel = nil
                if Speaker.shared.reading?.isEmpty == false { Speaker.shared.stop() }
            }
            .task(id: app.connection) {
                await store.readSettings()
                // Back online, a chat that couldn't open, or was showing what was saved, catches up in place.
                if app.connection == .online, store.rows.isEmpty || !store.attached { await store.reload() }
            }
            .task(id: store.id) { await app.browser.watch(full: false) }
            // Hermes has just gone to a page: look now, so the card with its picture is there within the second.
            .onChange(of: store.transcript.live?.kind == .browser, initial: true) { _, on in
                if on { app.browser.nudge() }
            }
    }

    private var options: some View {
        Menu("Chat options", systemImage: "ellipsis") {
            Section {
                Button("Activity", systemImage: "waveform.path.ecg") { app.router.chatPanel = .activity }
                Button("Model, effort and permission", systemImage: "slider.horizontal.3") {
                    app.router.chatPanel = .model
                }
                Button("Commands", systemImage: "chevron.left.forwardslash.chevron.right") {
                    app.router.chatPanel = .commands
                }
            }
            Section {
                if let row = app.chats.row(for: store.sessionID ?? "") {
                    Button(row.pinned ? "Unpin" : "Pin", systemImage: "pin") { Task { await app.chats.pin(row) } }
                    Button("Rename", systemImage: "pencil") {
                        name = store.title
                        renaming = true
                    }
                }
                Button("Make a dashboard from this", systemImage: "square.grid.2x2") {
                    let id = BoardPrompts.slug(store.title)
                    store.send(
                        text:
                            "Turn the results of this chat into a dashboard for my phone and save it to \(BoardPrompts.directory)/\(id).json. Create the folder if it doesn’t exist.\n\n\(BoardPrompts.format)"
                    )
                }
                if let ask = store.firstAsk {
                    Button("Save as playbook", systemImage: "bolt") {
                        app.pro.saveAsPlaybook(title: store.title, ask: ask)
                    }
                }
                ShareLink("Share transcript", item: store.exportText)
            }
            Section {
                Button("Undo last message", systemImage: "arrow.uturn.backward") { Task { await store.undo(1) } }
                Button("Try it in a copy", systemImage: "arrow.triangle.branch") { Task { await store.branch() } }
                Button("Make room", systemImage: "rectangle.compress.vertical") { Task { await store.compress("") } }
                Button("Reload", systemImage: "arrow.clockwise") { Task { await store.reload() } }
            }
            .disabled(app.isDemo)
        }
    }
}

/// The name of the chat, and under it how it's doing.
private struct ChatTitle: View {
    let store: ChatStore
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Text(store.title).font(.headline).lineLimit(1)
            Ticking {
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(status).contentTransition(.opacity)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .animation(.easeOut(duration: 0.2), value: status)
        }
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        let t = store.transcript
        if !t.prompts.isEmpty { return "Needs you" }
        if t.isRunning || t.isBusy {
            let s = WorkState.of(listed: t.isRunning, confirmed: app.chats.confirmedAt != nil, transcript: t)
            if let words = s.text { return s.isWorking ? "Working" : words }
        }
        if app.isDemo { return "Sample chat" }
        switch app.connection {
        case .online:
            let m = store.model?.model ?? t.model
            return m.isEmpty ? "Ready" : m.split(separator: "/").last.map(String.init) ?? m
        case .connecting: return "Connecting"
        case .offline: return store.rows.isEmpty ? "Offline, messages will wait" : "Offline · showing saved messages"
        case .signInRequired: return "Signed out"
        case .signInDown: return "Waiting for your computer, messages will wait"
        }
    }

    private var color: Color {
        let t = store.transcript
        if !t.prompts.isEmpty { return .orange }
        if t.isRunning { return t.isStalled() ? .secondary : .blue }
        return app.connection == .online ? .green : .secondary
    }
}

/// What a new chat offers before anything has been said.
struct NewChatHero: View {
    let store: ChatStore
    var small = false
    var chosen: () -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size

    private struct Idea: Identifiable {
        var id: String { title }
        var symbol: String, tint: Color, title: String, text: String, draft: String
    }
    private let ideas: [Idea] = [
        .init(
            symbol: "magnifyingglass", tint: .blue, title: "Find out", text: "Search, read and compare for me",
            draft: "Find and compare three good options for "),
        .init(
            symbol: "safari.fill", tint: .teal, title: "Do it online", text: "Fill forms, book, apply, check",
            draft: "Use the browser to "),
        .init(
            symbol: "terminal.fill", tint: .green, title: "Work on my computer", text: "Files, code, clean-up",
            draft: "On my computer, "),
        .init(
            symbol: "square.grid.2x2.fill", tint: .purple, title: "Keep track of it",
            text: "A board that stays current",
            draft: "Make me a dashboard that tracks "),
    ]

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                if !small { AppMark() }
                Text("What should Hermes do?").font(.title2.bold()).multilineTextAlignment(.center)
                Text("It works on your computer. You can put the phone away.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if size.isAccessibilitySize {
                VStack(spacing: 12) { ForEach(ideas, content: card) }
            } else {
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow { ForEach(ideas.prefix(2), content: card) }
                    GridRow { ForEach(ideas.suffix(2), content: card) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560)
            }
            HStack(spacing: 10) {
                Button("Playbooks", systemImage: "bolt.fill") { app.router.playbooks = true }
                if app.visibleChat != nil {
                    Button("Commands", systemImage: "chevron.left.forwardslash.chevron.right") {
                        app.router.chatPanel = .commands
                    }
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(20)
    }

    private func card(_ i: Idea) -> some View {
        Button {
            Haptics.tap()
            store.draft = i.draft
            chosen()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: i.symbol)
                    .font(.title3)
                    .foregroundStyle(i.tint)
                    .frame(width: 40, height: 40)
                    .background(i.tint.opacity(0.16), in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                Text(i.title).font(.headline).multilineTextAlignment(.leading)
                Text(i.text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
    }
}

/// Gives way the moment it's touched.
struct Pressable: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .scaleEffect(c.isPressed && !still ? 0.97 : 1)
            .opacity(c.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.25, bounce: 0), value: c.isPressed)
    }
}

/// A scheduled run's chat refuses anything typed into it, so it offers none. A question about it goes to a new chat,
/// with the run quoted so Hermes knows what it is about.
private struct RunFooter: View {
    let store: ChatStore
    let job: String
    @Environment(AppModel.self) private var app
    private var name: String { app.automations.jobs.first { $0.id == job }?.displayName ?? "a scheduled job" }
    var body: some View {
        VStack(spacing: 8) {
            Text("One run of “\(name)”. Hermes can’t take messages here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Ask Hermes about this", systemImage: "bubble.left") {
                let found = store.transcript.lastAnswer
                let quote =
                    found.isEmpty
                    ? ""
                    : "\n\nWhat it found:\n> " + String(found.prefix(600)).replacingOccurrences(of: "\n", with: "\n> ")
                _ = app.newChat(draft: "About the latest run of my scheduled job “\(name)”.\(quote)\n\n")
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityIdentifier("run.footer")
    }
}
