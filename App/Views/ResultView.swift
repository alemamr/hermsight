import HermsightKit
import SwiftUI

/// One result read in full: what a scheduled job reported, or anything else with no chat or board of its own to open.
/// The alert and the list show a few lines. This is the whole of it, the way a chat app would have shown the message.
struct ResultView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @State private var whole: String?
    @State private var blocks: [MarkdownBlock] = []
    @State private var looked = false
    @State private var fetching = false
    @State private var short = false
    @State private var answering = false

    private var event: InboxEvent? { app.inbox.events.first { $0.id == id } }

    var body: some View {
        let event = event
        let job = event.flatMap { e in app.automations.jobs.first { $0.id == e.jobID || $0.name == e.title } }
        ScrollView {
            if let event {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        let headline = event.headline
                        Text(headline ?? event.displayTitle)
                            .font(.title2.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if headline != nil {
                            Text(event.displayTitle).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        }
                        Ticking {
                            Label(
                                when(event),
                                systemImage: event.kind == .failed ? "exclamationmark.triangle.fill" : "clock"
                            )
                        }
                        .font(.subheadline)
                        .foregroundStyle(event.kind == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    if event.asksForReply, app.inbox.isUnread(event) {
                        Button("Answer Hermes", systemImage: "arrowshape.turn.up.left.fill") { answering = true }
                            .buttonStyle(.borderedProminent)
                    }
                    // A long report would push its own actions off the screen, so they go first.
                    let long = (whole ?? event.body).count > 900
                    if long { ActionGrid { actions(event, job) } }
                    if event.kind == .failed {
                        // A failure is explained first. What the computer printed is inside the card, on request.
                        FailureCard(
                            name: event.displayTitle, failure: Failure(whole ?? event.body),
                            outlook: job?.outlook() ?? "",
                            runAgain: job.map { j in { Task { await app.automations.run(j) } } })
                    } else {
                        MarkdownView(blocks: blocks).textSelection(.enabled)
                    }
                    if fetching {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Getting the rest…").font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else if short {
                        Label(
                            "This is the start of it. The rest is on your computer and couldn’t be reached just now.",
                            systemImage: "wifi.exclamationmark"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    if !long { ActionGrid { actions(event, job) } }
                    if let job {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(
                                "From the automation “\(job.displayName)”, which runs \(ScheduleWords.clause(job.scheduleText))."
                            )
                            if job.displayName != job.name { Text("On your computer it is called \(job.name).") }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            } else if looked {
                ContentUnavailableView(
                    "This result is gone", systemImage: "tray",
                    description: Text("Your computer keeps results for two weeks.")
                )
                .padding(.top, 60)
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        .navigationTitle(
            event?.kind == .cron ? "Scheduled result" : event?.kind == .failed ? "A run that failed" : "Result"
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let text = whole ?? event?.body, !text.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = text
                        Haptics.tap()
                        app.toast("Copied")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: text) }
            }
        }
        .sheet(isPresented: $answering) { if let event { ReplySheet(event: event) } }
        .task(id: id) { await load() }
    }

    /// Everything a person might do with a result, in view, so they can act from where they are.
    @ViewBuilder private func actions(_ e: InboxEvent, _ job: CronJob?) -> some View {
        let text = whole ?? e.body
        if e.kind != .failed {
            Button {
                app.ask(about: e, whole: whole)
            } label: {
                Label("Ask Hermes about this", systemImage: "bubble.left")
            }
            .buttonStyle(ActionTile(main: true))
            if let job {
                Button {
                    Task { await app.automations.run(job) }
                } label: {
                    Label("Run again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(ActionTile())
            }
        }
        if let job {
            Button {
                app.openAutomation(job.id)
            } label: {
                Label("Open the automation", systemImage: "clock.arrow.2.circlepath")
            }
            .buttonStyle(ActionTile())
        } else if e.jobID != nil {
            // The job has been renamed or removed since. The list is the nearest place.
            Button {
                app.router.tab = .automations
            } label: {
                Label("Open automations", systemImage: "clock.arrow.2.circlepath")
            }
            .buttonStyle(ActionTile())
        }
        if !text.isEmpty {
            ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }.buttonStyle(ActionTile())
        }
        Button {
            app.inbox.keepAsNew(e)
            app.toast("Kept as new")
        } label: {
            Label("Keep as new", systemImage: "tray.and.arrow.down")
        }
        .buttonStyle(ActionTile())
    }

    private func when(_ e: InboxEvent) -> String {
        "\(e.date.formatted(date: .abbreviated, time: .shortened)) · \(e.date.relative)"
    }

    /// Jobs lay their reports out for a chat app: a symbol for a heading, "•" for an item. Read as that, not as one
    /// paragraph.
    private func show(_ text: String) {
        var all = Markdown.parse(ResultText(text).markdown)
        // The page's title is the report's own headline, so it isn't said twice.
        if let h = event?.headline, let first = all.first {
            switch first {
            case .heading(_, let t) where ResultText.bare(t) == h: all.removeFirst()
            case .paragraph(let t) where ResultText.plain(t) == h: all.removeFirst()
            default: break
            }
        }
        blocks = all
    }

    private func load() async {
        // Opened from a notification, the list may not have this one yet.
        if event == nil { await app.inbox.refresh() }
        looked = true
        guard let e = event else { return }
        app.inbox.markRead(e)
        show(e.body)
        guard let path = e.wholePath, let api = app.api else { return }
        fetching = true
        let text = try? await api.readText(path)
        fetching = false
        if let text, !text.isEmpty {
            whole = text
            show(text)
        } else {
            short = true
        }
    }
}
