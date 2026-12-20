import HermsightKit
import SwiftUI

/// What went wrong, said for a person: what happened, the likely reason, and what to do. The computer's own words
/// are one tap away and never the first thing read.
struct FailureCard: View {
    let name: String
    let failure: Failure
    /// What it means for what comes next: when it runs again, and whether this keeps happening.
    var outlook = ""
    var runAgain: (() -> Void)?
    @Environment(AppModel.self) private var app
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(failure.what).font(.headline).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            if !failure.why.isEmpty {
                Text(failure.why).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if !failure.next.isEmpty {
                Text(failure.next).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if !outlook.isEmpty {
                Text(outlook).font(.subheadline).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(alignment: .leading, spacing: 8) { actions }
            }
            if !failure.raw.isEmpty {
                DisclosureGroup("Show details", isExpanded: $details) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !failure.place.isEmpty {
                            Text("Where: \(failure.place)").font(.footnote).foregroundStyle(.secondary)
                        }
                        Text(failure.raw)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A faint red, so it reads as a card on a white page and on a grey one alike.
        .background(Color.red.opacity(0.07), in: .rect(cornerRadius: 16))
    }

    @ViewBuilder private var actions: some View {
        // A rejected email password is fixed by signing in, which Hermes opens in its browser for the person.
        Button(
            failure.action,
            systemImage: failure.cause == .emailSignIn ? "person.badge.key.fill" : "wrench.and.screwdriver"
        ) {
            app.newChat(draft: failure.prompt(job: name), send: true).titleOverride = "Fix “\(name)”"
        }
        .buttonStyle(.borderedProminent)
        if let runAgain {
            Button("Run again", systemImage: "arrow.clockwise", action: runAgain).buttonStyle(.bordered)
        }
    }
}

/// Answers something Hermes asked by way of a note. The answer goes to the chat that can still act on it.
struct ReplySheet: View {
    let event: InboxEvent
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var sending = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(event.displayTitle).font(.title3.weight(.semibold)).fixedSize(
                        horizontal: false, vertical: true)
                    if !event.body.isEmpty {
                        Text(event.body).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(
                            .enabled)
                    }
                    Ticking { Text("Asked \(event.date.relative)") }.font(.footnote).foregroundStyle(.secondary)
                    TextField(event.wantsACode ? "The code" : "Your answer", text: $text, axis: .vertical)
                        .keyboardType(event.wantsACode ? .numberPad : .default)
                        .textContentType(event.wantsACode ? .oneTimeCode : nil)
                        .font(event.wantsACode ? .title2.monospacedDigit() : .body)
                        .lineLimit(1...5)
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                        .focused($typing)
                    Button {
                        sending = true
                        Task {
                            await app.reply(to: event, text)
                            dismiss()
                        }
                    } label: {
                        Text("Send to Hermes").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                    if event.wantsACode || event.couldUseTheBrowser {
                        OpenBrowserButton { dismiss() }.frame(maxWidth: .infinity)
                    }
                    Text(
                        event.kind == .cron
                            ? "A scheduled job can’t take replies, so your answer starts a new chat with Hermes, with what the job found quoted."
                            : "Your answer goes to the main chat, which passes it on. A helper’s own chat ends when the helper does."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Hermes is asking").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        if let s = event.sessionID {
                            Button("Open the chat", systemImage: "bubble.left") {
                                dismiss()
                                Task { app.openChat(await app.rootSession(of: s)) }
                            }
                        }
                        Button("No answer needed", systemImage: "checkmark") {
                            app.inbox.markRead(event)
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                typing = true
                app.browser.nudge()
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Things the app can do in one tap, offered because of what has been happening.
struct SuggestionsSection: View {
    @Environment(ProModel.self) private var pro

    var body: some View {
        let all = pro.suggestions
        if !all.isEmpty {
            Section("Suggested for you") { ForEach(all) { SuggestionRow(suggestion: $0) } }
        }
    }
}

private struct SuggestionRow: View {
    let suggestion: Suggestion
    @Environment(ProModel.self) private var pro
    @Environment(BoardsModel.self) private var boards
    @Environment(\.dynamicTypeSize) private var size
    @State private var making: BoardIdeas.Idea?

    private func take() {
        if suggestion.kind == .board, let idea = boards.ideas.first(where: { $0.job.id == suggestion.jobID }) {
            making = idea
        } else {
            withAnimation { pro.take(suggestion) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                if !size.isAccessibilitySize {
                    Image(systemName: suggestion.icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color(board: suggestion.accent))
                        .frame(width: 36, height: 36)
                        .background(Color(board: suggestion.accent).opacity(0.15), in: .rect(cornerRadius: 10))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(suggestion.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(suggestion.why)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button(suggestion.action, action: take).buttonStyle(.borderedProminent)
                Button("Not now") { withAnimation { pro.turnDown(suggestion) } }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Not now: \(suggestion.title)")
            }
            .controlSize(.small)
            .buttonBorderShape(.capsule)
        }
        .padding(.vertical, 4)
        // On the row, not the section: a sheet on a section of a list never opens.
        .sheet(item: $making) { BoardFromJob(idea: $0) }
    }
}

/// The things a person can do about what they are looking at, all in view and each a real button. Two across,
/// one across at the largest text sizes.
struct ActionGrid<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10), count: size.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: columns, spacing: 10) { content }
    }
}

/// One choice in an `ActionGrid`. The main one is filled.
struct ActionTile: ButtonStyle {
    var main = false
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .foregroundStyle(main ? AnyShapeStyle(.white) : destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 12)
            .background(
                main ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.secondarySystemFill)), in: .rect(cornerRadius: 12)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect(cornerRadius: 12))
    }
}

/// One loose end, in full: what it is, why it is on the list, since when, where it came from, and everything
/// that can be done about it from here.
struct LooseEndSheet: View {
    let end: LooseEnd
    @Environment(ProModel.self) private var pro
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var details = false
    @State private var asking = false

    private var event: InboxEvent? { end.eventID.flatMap { id in app.inbox.events.first { $0.id == id } } }
    private var job: CronJob? {
        end.jobID.flatMap { id in app.automations.jobs.first { $0.id == id } } ?? event.flatMap(app.job(for:))
    }
    private var board: Board? { end.boardID.flatMap { id in app.boards.boards.first { $0.id == id } } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(end.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(end.detail).font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    facts
                    if end.kind == .unread, let event, !event.body.isEmpty {
                        // What it says, so nobody has to open it to find out whether it matters.
                        VStack(alignment: .leading, spacing: 8) {
                            Text("What it says").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            MarkdownView(blocks: Array(Markdown.parse(ResultText(event.body).markdown).prefix(4)))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                    }
                    ActionGrid { actions }
                    if !end.prompt.isEmpty && end.kind != .unread {
                        DisclosureGroup("What Hermes will be asked", isExpanded: $asking) {
                            Text(end.prompt.split(separator: "\n\nThe error:").first.map(String.init) ?? end.prompt)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 6)
                        }
                        .font(.subheadline)
                    }
                    if !end.technical.isEmpty {
                        DisclosureGroup("Show details", isExpanded: $details) {
                            Text(end.technical)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 6)
                        }
                        .font(.subheadline)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(kindName).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    /// Why it is here, since when, and what it belongs to.
    private var facts: some View {
        VStack(alignment: .leading, spacing: 10) {
            fact("info.circle", "Why it’s here", end.reason)
            if let d = end.date {
                if end.allDay {
                    let ahead = Calendar.current.startOfDay(for: d).addingTimeInterval(86400) > .now
                    fact("calendar", ahead ? "When" : "Since", HermesDate.label(d, allDay: true))
                } else {
                    Ticking {
                        fact(
                            "calendar", d > .now ? "When" : "Since",
                            "\(d.formatted(date: .abbreviated, time: .shortened)), \(d.relative)")
                    }
                }
            }
            if let job {
                fact(
                    "clock.arrow.2.circlepath", "From the automation",
                    "\(job.displayName), which runs \(ScheduleWords.clause(job.scheduleText))")
                if end.kind == .failing, let next = job.nextRun, !job.isPaused {
                    fact("forward.end", "Runs again", next.formatted(date: .abbreviated, time: .shortened))
                }
            } else if let board {
                fact("square.grid.2x2", "From the board", board.title)
            } else if end.sessionID != nil {
                fact("bubble.left", "From", "a chat")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
    }

    private func fact(_ symbol: String, _ name: String, _ value: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// Everything that settles it, by what kind of thing it is. The first is the one most worth doing.
    @ViewBuilder private var actions: some View {
        switch end.kind {
        case .unread:
            tile("Open the result", "doc.text", main: true) {
                if let s = end.sessionID {
                    pro.handle(end)
                    app.openChat(s)
                } else if let b = end.boardID {
                    app.openBoard(b)
                } else if let id = end.eventID {
                    app.openResult(id)
                }
            }
            if let event { tile("Ask Hermes about it", "bubble.left") { app.ask(about: event) } }
            tile("Mark as read", "checkmark") { pro.close(end) }
        case .failing:
            tile(end.action, "wrench.and.screwdriver", main: true) { pro.handle(end) }
            if let job { tile("Run it again", "arrow.clockwise") { Task { await app.automations.run(job) } } }
            if let job { tile("Open the automation", "clock.arrow.2.circlepath") { app.openAutomation(job.id) } }
            tile("Mark as done", "checkmark") { pro.close(end) }
        default:
            if !end.prompt.isEmpty { tile(end.action, "sparkles", main: true) { pro.handle(end) } }
            if let b = end.boardID { tile("Open the board", "square.grid.2x2") { app.openBoard(b) } }
            if let job { tile("Open the automation", "clock.arrow.2.circlepath") { app.openAutomation(job.id) } }
            tile("Mark as done", "checkmark") { pro.close(end) }
        }
        tile("Remind me in 3 days", "clock") { pro.snooze(end, days: 3) }
    }

    private func tile(_ title: String, _ symbol: String, main: Bool = false, _ go: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            withAnimation { go() }
        } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(ActionTile(main: main))
    }

    private var kindName: String {
        switch end.kind {
        case .soon: "Coming up"
        case .overdue: "Past its date"
        case .noReply: "Gone quiet"
        case .failing: "Not working"
        case .stale: "Out of date"
        case .unread: "Not read yet"
        }
    }
}

/// Asks what the person calls a job. The name is kept in the app and on their computer with the rest of the app's
/// own data; the job itself is not touched.
struct JobRenameAlert: ViewModifier {
    /// The job's name on the computer.
    let job: String
    @Binding var asking: Bool
    @Environment(ProModel.self) private var pro
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: asking) { if asking { name = PlainName.title(job) } }
            .alert("What do you call this?", isPresented: $asking) {
                TextField("Name", text: $name).textInputAutocapitalization(.sentences)
                Button("Cancel", role: .cancel) {}
                Button("Save") { pro.rename(job: job, to: name) }
            } message: {
                Text("Shown wherever this automation or its results appear. On your computer it stays “\(job)”.")
            }
    }
}

/// Touch and hold a job to call it what you like.
struct JobRenaming: ViewModifier {
    let job: String
    @Environment(ProModel.self) private var pro
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Rename", systemImage: "pencil") { asking = true }
                if PlainName.chosenName(for: job) != nil {
                    Button("Use the automatic name", systemImage: "arrow.uturn.backward") {
                        pro.rename(job: job, to: "")
                    }
                }
            }
            .modifier(JobRenameAlert(job: job, asking: $asking))
    }
}

extension View {
    /// Adds Rename to the touch-and-hold menu when there is a job to rename.
    @ViewBuilder func renames(job: String?) -> some View {
        if let job, !job.isEmpty { modifier(JobRenaming(job: job)) } else { self }
    }
}
