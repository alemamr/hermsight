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

    private var event: InboxEvent? { app.inbox.events.first { $0.id == id } }

    var body: some View {
        let event = event
        ScrollView {
            if let event {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(when(event)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    MarkdownView(blocks: blocks).textSelection(.enabled)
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
                    if event.jobID != nil {
                        Button("Open automations", systemImage: "clock.arrow.2.circlepath") {
                            app.router.tab = .automations
                        }
                        .buttonStyle(.bordered)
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
        .navigationTitle(event?.kind == .cron ? "Scheduled result" : "Result")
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
        .task(id: id) { await load() }
    }

    private func when(_ e: InboxEvent) -> String {
        "\(e.date.formatted(date: .abbreviated, time: .shortened)) · \(e.date.relative)"
    }

    private func show(_ text: String) {
        blocks = Markdown.parse(text)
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
