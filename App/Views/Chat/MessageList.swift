import HermsightKit
import SwiftUI

struct MessageList: View {
    let store: ChatStore
    @Binding var atBottom: Bool
    let jump: Int
    @Environment(AppModel.self) private var app
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var touching = false
    @State private var settled = Date.distantPast
    @State private var ours = Date.distantPast

    private struct End: Equatable {
        var reached: Bool, past: Bool, content: Double, room: Double
    }

    private func toEnd() {
        ours = .now
        position.scrollTo(edge: .bottom)
    }

    /// Puts the list back on its last row. When a long run of steps folds into one line the chat becomes much shorter
    /// at a stroke, and the list can be left showing the empty stretch where the steps were. Asking for the end again
    /// does nothing then, because the end is where the list already believes it is, so the spot is named first.
    private func settle(content: Double, room: Double) {
        guard Date.now.timeIntervalSince(settled) > 0.25 else { return }
        settled = .now
        ours = .now
        position.scrollTo(y: max(0, content - room))
        if !atBottom { atBottom = true }
        Task { toEnd() }
    }

    /// The last block of work is the one that's still moving.
    private func isLive(_ r: ChatRow) -> Bool { store.transcript.isRunning && r.id == store.rows.last?.id }

    var body: some View {
        ScrollView {
            // Not a lazy stack. A lazy one guesses its height from the rows it has drawn, and after a few very tall
            // answers the guess can be several times too big: the chat then opens at the end of an empty stretch and
            // stays blank until it is touched. The store limits how much is here, so measuring all of it is quick.
            VStack(alignment: .leading, spacing: 16) {
                if store.hasEarlier {
                    Button("Show earlier messages") { store.showEarlier() }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .opacity(store.loadingEarlier ? 0 : 1)
                        .overlay { if store.loadingEarlier { ProgressView() } }
                        .disabled(store.loadingEarlier)
                }
                ForEach(store.rows) { r in RowView(row: r, store: store, live: isLive(r)) }
                // A step that is running says so on its own line. Between steps, this line does.
                if store.transcript.isRunning, let l = store.transcript.live, l.kind == nil, !l.thoughtShown {
                    // Redrawn every few seconds: what Hermes's window says between steps depends on how long it's been.
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        LiveLine(status: store.transcript.live ?? l) { app.router.chatPanel = .activity }
                    }
                }
                if !store.transcript.todos.isEmpty {
                    TodoCard(
                        todos: store.transcript.todos, intro: store.transcript.planIntro, live: store.transcript.live,
                        running: store.transcript.isRunning
                    ) { app.router.chatPanel = .activity }
                }
                if store.transcript.isRunning, store.transcript.live?.kind == .computer { ScreenNote() }
                BrowserCard(store: store)
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                if store.transcript.agents.contains(where: \.isActive) {
                    HelpersCard(agents: store.transcript.agents) { app.router.chatPanel = .activity }
                    if !store.transcript.isRunning {
                        Label(
                            "Hermes will continue when the helper finishes", systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Color.clear.frame(height: 1)
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
            .readable()
        }
        .scrollPosition($position)
        .background(Color(.systemBackground))
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, p, context in
            // A move the app didn't ask for is the reader's, whether by finger, by a tap on the status bar, by
            // VoiceOver or by a keyboard.
            touching =
                p == .interacting || p == .tracking || p == .decelerating
                || (p == .animating && Date.now.timeIntervalSince(ours) > 0.6)
            let g = context.geometry
            let top = g.contentOffset.y + g.contentInsets.top
            if p == .idle, ChatScroll.isPast(top: top, room: g.containerSize.height, content: g.contentSize.height) {
                settle(content: g.contentSize.height, room: g.containerSize.height)
            }
        }
        .onScrollGeometryChange(for: End.self) { g in
            // The size of the container leaves out the bars over it; the offset counts from under the top one.
            let top = g.contentOffset.y + g.contentInsets.top
            return End(
                reached: top + g.containerSize.height >= g.contentSize.height - 120,
                past: ChatScroll.isPast(top: top, room: g.containerSize.height, content: g.contentSize.height),
                content: g.contentSize.height, room: g.containerSize.height)
        } action: { _, new in
            // A finger pulling past the end is the system's own bounce and comes back by itself.
            if new.past, !touching { return settle(content: new.content, room: new.room) }
            if new.reached {
                if !atBottom { atBottom = true }
            } else if atBottom {
                // Only the reader leaves the end. Anything else that moves the list off it is put right: a bar
                // that appeared, a reply that grew, or the screen still settling as the chat slides in.
                if touching { atBottom = false } else { toEnd() }
            }
        }
        // Follow the reply only while the reader is already at the end; never pull them away from what they're reading.
        .onChange(of: store.transcript.version) { if atBottom { toEnd() } }
        .onChange(of: jump) { withAnimation(.spring(duration: 0.35, bounce: 0)) { toEnd() } }
        .overlay {
            if store.rows.isEmpty {
                ViewThatFits(in: .vertical) {
                    MessagePlaceholder(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Above the keyboard, or at large text sizes.
                    ScrollView { MessagePlaceholder(store: store, small: true).frame(maxWidth: .infinity) }
                        .scrollDismissesKeyboard(.interactively)
                }
            }
        }
    }
}

private struct MessagePlaceholder: View {
    let store: ChatStore
    var small = false
    @Environment(AppModel.self) private var app
    var body: some View {
        if store.rows.isEmpty {
            if store.isLoading {
                ProgressView()
            } else if let e = store.loadError {
                ContentUnavailableView {
                    Label("Couldn’t open this chat", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(e)
                } actions: {
                    Button("Try again") { Task { await store.reload() } }
                }
            } else if store.isNew {
                NewChatHero(store: store, small: small)
            } else if app.connection != .online && !app.isDemo {
                // Nothing saved yet for this chat: it opens by itself when the computer can be reached.
                ContentUnavailableView {
                    Label("Offline", systemImage: "wifi.slash")
                } description: {
                    Text("This chat opens as soon as your computer can be reached. Nothing you write is lost.")
                }
            } else if store.hasLoaded || app.isDemo {
                // Never a bare white screen: a chat can hold nothing but notes Hermes wrote to itself.
                ContentUnavailableView(
                    "Nothing to show yet", systemImage: "bubble.left.and.bubble.right",
                    description: Text("What you and Hermes say in this chat appears here."))
            }
        }
    }
}

private struct RowView: View {
    let row: ChatRow
    let store: ChatStore
    let live: Bool

    var body: some View {
        switch row {
        case .work(_, let items):
            WorkRow(items: items, live: live, recent: items.contains { store.latestWork.contains($0.id) }, store: store)
        case .item(let i):
            switch i.content {
            case .user(let t, _, _) where ScheduledPrompt.isInstructions(t): ScheduledInstructions(text: t)
            case .user(let t, let a, let d): UserBubble(id: i.id, text: t, attachments: a, delivery: d, store: store)
            case .assistant(let t, let streaming):
                AssistantMessage(
                    id: i.id, text: t, blocks: store.blocks(for: i), streaming: streaming, date: i.date,
                    worked: store.worked[i.id])
                if !streaming, !store.transcript.isRunning, let f = store.failed[i.id] {
                    FailedSteps(kinds: f, store: store)
                }
            case .command(let c, let o): CommandAnswer(command: c, output: o)
            case .aside(let title, let t, let symbol): AsideCard(title: title, text: t, symbol: symbol)
            case .notice(let t, let bad):
                VStack(spacing: 8) {
                    Label(t, systemImage: bad ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.footnote)
                        .foregroundStyle(bad ? .red : .secondary)
                        .multilineTextAlignment(.center)
                    if store.rows.last?.id == row.id, !store.transcript.isRunning, !store.isReadOnly {
                        Button("Continue") { store.send(text: "Continue where you left off.") }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity)
            case .decision(let d): DecisionRow(decision: d)
            case .tool, .thought: EmptyView()
            }
        }
    }
}

private struct UserBubble: View {
    let id: String, text: String, attachments: [String], delivery: ChatItem.Delivery
    let store: ChatStore
    @State private var whole = false
    private let shape = UnevenRoundedRectangle(
        topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 6, topTrailingRadius: 22)

    /// A pasted page of text would otherwise push the answer to it screens away.
    private var isLong: Bool { text.count > 700 || text.count(where: \.isNewline) > 12 }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            ForEach(attachments, id: \.self) { a in
                Label(a, systemImage: "paperclip")
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: .capsule)
            }
            if !text.isEmpty {
                Text(text)
                    .lineLimit(isLong && !whole ? 10 : nil)
                    .textSelection(.enabled)
                    .foregroundStyle(.white)
                    .tint(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background { shape.fill(.tint).overlay { shape.fill(.black.opacity(0.12)) } }
                    .contentShape(shape)
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                        Button("Edit and resend", systemImage: "pencil") { store.draft = text }
                        Button("Send again", systemImage: "arrow.clockwise") { store.send(text: text) }
                        Button("Ask in the background", systemImage: "moon.stars") {
                            Task { await store.side("prompt.background", text, "Working on it in the background") }
                        }
                    }
            }
            if isLong, !text.isEmpty {
                Button(whole ? "Show less" : "Show all of it") { whole.toggle() }
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 30)
            }
            switch delivery {
            case .sending: Label("Waiting to send", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            case .queued:
                Label("Next in line", systemImage: "text.line.last.and.arrowtriangle.forward")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .sent: EmptyView()
            case .failed(let why):
                VStack(alignment: .trailing, spacing: 4) {
                    Label(why, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                    HStack {
                        Button("Try again") { store.retry(id) }
                        Button("Delete", role: .destructive) { store.discard(id) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
    }
}

private struct AssistantMessage: View {
    let id: String, text: String, blocks: [MarkdownBlock], streaming: Bool
    let date: Date?
    var worked: Double?
    @State private var reporting = false
    @Environment(AppModel.self) private var app

    private var speaker: Speaker { .shared }
    private var isRead: Bool { speaker.reading == id }
    private func read(from part: Int = 0) { speaker.read(blocks.map(\.spoken), id: id, from: part, app) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isRead {
                MarkdownView(blocks: blocks, reading: speaker.part) { speaker.jump(to: $0) }
            } else {
                MarkdownView(blocks: blocks)
            }
            ForEach(MediaTags.paths(text), id: \.self) { MediaItem(path: $0) }
            if !streaming {
                HStack(spacing: 0) {
                    action("Copy", "doc.on.doc") {
                        UIPasteboard.general.string = text
                        Haptics.success()
                        app.toast("Copied")
                    }
                    if isRead {
                        action(
                            speaker.isPaused ? "Carry on reading" : "Pause reading",
                            speaker.isPaused ? "play.fill" : "pause.fill", .tint
                        ) { speaker.toggle() }
                        action("Stop reading", "stop.fill", .tint) { speaker.stop() }
                    } else {
                        action("Read aloud", "speaker.wave.2") { read() }
                    }
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(IconTap(width: 40, style: AnyShapeStyle(.secondary)))
                        .accessibilityLabel("Share")
                    if let date {
                        Text(date, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(.tertiary)
                            .padding(.leading, 6)
                    }
                    if let worked {
                        Text("Worked for \(Timing.short(worked))").font(.caption2).foregroundStyle(.tertiary)
                            .padding(.leading, 8)
                            .accessibilityLabel("Worked for \(Elapsed.spoken(worked))")
                    }
                }
                .font(.footnote)
                .padding(.leading, -12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
            ShareLink(item: text)
            if isRead {
                Button("Stop reading", systemImage: "stop.fill") { speaker.stop() }
            } else {
                Button("Read aloud", systemImage: "speaker.wave.2") { read() }
            }
            Button("Report this reply", systemImage: "exclamationmark.bubble") { reporting = true }
        }
        .sheet(isPresented: $reporting) { ReportView(report: .init(kind: .reply), quote: text) }
        .accessibilityElement(children: .contain)
    }

    private func action(
        _ name: String, _ symbol: String, _ style: some ShapeStyle = .secondary, _ tap: @escaping () -> Void
    ) -> some View {
        Button(name, systemImage: symbol, action: tap)
            .buttonStyle(IconTap(width: 40, style: AnyShapeStyle(style)))
    }
}

/// A file Hermes made, shown where it was mentioned.
private struct MediaItem: View {
    let path: String
    @State private var reading = false
    private var name: String { (path as NSString).lastPathComponent }
    private var isImage: Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains((path as NSString).pathExtension.lowercased())
    }

    var body: some View {
        if isImage {
            RemoteImage(path: path)
        } else {
            Button {
                reading = true
            } label: {
                Label(name, systemImage: "doc.fill")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $reading) { FileReader(entry: FileEntry(name: name, path: path)) }
        }
    }
}

/// What a scheduled job was told to do. Hermes's notes to itself go; the job's own words wait behind Show details,
/// below what the run found.
private struct ScheduledInstructions: View {
    let text: String
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(ScheduledPrompt.strip(text))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Label(open ? "What it was asked to do" : "Show details", systemImage: "clock.arrow.circlepath")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .accessibilityIdentifier("run.instructions")
    }
}

/// Said under a reply when a step in its turn failed and wasn't done again, so "Done" can't hide it.
private struct FailedSteps: View {
    let kinds: [WorkKind]
    let store: ChatStore
    var body: some View {
        let line = Timing.failureLine(kinds)
        VStack(alignment: .leading, spacing: 8) {
            Label(line, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if !store.isReadOnly, SessionRow.scheduledJobID(of: store.sessionID ?? "") == nil {
                Button("Try again", systemImage: "arrow.clockwise") {
                    store.send(text: "\(line) Please try that again, and tell me plainly if it still doesn’t work.")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .font(.subheadline)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reply.failed")
    }
}
