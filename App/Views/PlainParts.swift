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
        Button("Ask Hermes to fix it", systemImage: "wrench.and.screwdriver") {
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
                    Text("Asked \(event.date.relative)").font(.footnote).foregroundStyle(.secondary)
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
                    Text(
                        "Your answer goes to the main chat, which passes it on. A helper’s own chat ends when the helper does."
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
            .onAppear { typing = true }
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

/// One loose end, explained: what it is, why it is on the list, and the one thing most worth doing about it.
struct LooseEndSheet: View {
    let end: LooseEnd
    @Environment(ProModel.self) private var pro
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var details = false
    @State private var asking = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(end.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(end.detail).font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    Label(end.reason, systemImage: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        act()
                    } label: {
                        Text(end.action).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    VStack(spacing: 0) {
                        if let b = end.boardID {
                            row("Open the board", "square.grid.2x2") { app.openBoard(b) }
                        }
                        if let j = end.jobID {
                            row("Open the automation", "clock.arrow.2.circlepath") { app.openAutomation(j) }
                        }
                        row("Remind me in 3 days", "clock") { pro.snooze(end, days: 3) }
                        row("Mark as done", "checkmark", last: true) { pro.close(end) }
                    }
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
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
        .presentationDetents([.medium, .large])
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

    private func act() {
        dismiss()
        if end.kind == .unread, let id = end.eventID, end.sessionID == nil, end.boardID == nil {
            app.openResult(id)
        } else {
            pro.handle(end)
        }
    }

    private func row(_ title: String, _ symbol: String, last: Bool = false, _ go: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button {
                dismiss()
                withAnimation { go() }
            } label: {
                Label(title, systemImage: symbol)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
            .padding(.horizontal, 14)
            if !last { Divider().padding(.leading, 50) }
        }
    }
}

/// Touch and hold a job, or anything that came from one, to call it what you like. The name is kept in the app
/// and on your computer with the rest of the app's own data; the job itself is not touched.
struct JobRenaming: ViewModifier {
    /// The job's name on the computer.
    let job: String
    @Environment(ProModel.self) private var pro
    @State private var asking = false
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Rename", systemImage: "pencil") {
                    name = PlainName.title(job)
                    asking = true
                }
                if PlainName.chosenName(for: job) != nil {
                    Button("Use the automatic name", systemImage: "arrow.uturn.backward") {
                        pro.rename(job: job, to: "")
                    }
                }
            }
            .alert("What do you call this?", isPresented: $asking) {
                TextField("Name", text: $name).textInputAutocapitalization(.sentences)
                Button("Cancel", role: .cancel) {}
                Button("Save") { pro.rename(job: job, to: name) }
            } message: {
                Text("Shown wherever this automation or its results appear. On your computer it stays “\(job)”.")
            }
    }
}

extension View {
    /// Adds Rename to the touch-and-hold menu when there is a job to rename.
    @ViewBuilder func renames(job: String?) -> some View {
        if let job, !job.isEmpty { modifier(JobRenaming(job: job)) } else { self }
    }
}
