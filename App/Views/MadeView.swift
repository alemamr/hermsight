import HermsightKit
import SwiftUI

/// Everything Hermes made for the person, newest first, wherever on the computer it put it.
struct MadeView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var only: MadeFile.Kind?
    @State private var reading: FileEntry?

    var body: some View {
        Fetched(title: "Made for you", sample: DemoFiles.made, load: load) { $files, _ in
            let found = files.filter { f in
                (only == nil || f.kind == only)
                    && (search.isEmpty || f.title.localizedStandardContains(search)
                        || f.name.localizedStandardContains(search))
            }
            if files.isEmpty {
                ContentUnavailableView(
                    "Nothing here yet", systemImage: "square.stack",
                    description: Text(
                        "Pages, games, documents and pictures Hermes makes for you appear here. Ask it for one in a chat."
                    )
                ).listRowBackground(Color.clear)
            } else if found.isEmpty {
                ContentUnavailableView.search(text: search).listRowBackground(Color.clear)
            }
            ForEach(MadeFile.grouped(found), id: \.title) { g in
                Section(g.title) {
                    ForEach(g.files) { f in
                        Row(file: f) {
                            reading = f.entry
                        } chat: {
                            app.openChat(f.session)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search what Hermes made")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Show", selection: $only) {
                        Text("Everything").tag(MadeFile.Kind?.none)
                        ForEach(MadeFile.Kind.allCases) { Text($0.title).tag(MadeFile.Kind?.some($0)) }
                    }
                } label: {
                    Label(
                        "Show \(only?.title ?? "everything")",
                        systemImage: only == nil
                            ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
            }
        }
        .sheet(item: $reading) { FileReader(entry: $0) }
    }

    private func load(_ api: HermesAPI) async throws -> [MadeFile] {
        guard let socket = app.socket else { throw HermesError.closed }
        do {
            let v = try await socket.call("plugin.hermsight-push.made", [:], timeout: 20)
            return (v["files"].array ?? []).compactMap(MadeFile.init)
        } catch HermesError.rpc(-32601, _, _) {
            throw NeedsPlugin(command: SetupGuide.command)
        }
    }

    private struct NeedsPlugin: LocalizedError {
        let command: String
        var errorDescription: String? {
            "This list needs a newer Hermsight plugin. To update it, run this on your computer:\n\n\(command)"
        }
    }

    private struct Row: View {
        let file: MadeFile
        let open: () -> Void, chat: () -> Void

        var body: some View {
            Button(action: open) {
                HStack(spacing: 12) {
                    Glyph(symbol: symbol, tint: tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.title).font(.body.weight(.medium)).lineLimit(2)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .tint(.primary)
            .accessibilityElement(children: .combine)
            .contextMenu {
                Button("Open", systemImage: "arrow.up.forward.app", action: open)
                if !file.session.isEmpty {
                    Button("Open the chat it came from", systemImage: "bubble.left", action: chat)
                }
            }
            .swipeActions {
                if !file.session.isEmpty { Button("Chat", systemImage: "bubble.left", action: chat).tint(.blue) }
            }
        }

        private var detail: String {
            let ext = (file.name as NSString).pathExtension.uppercased()
            let kind = file.kind == .page ? "Page" : ext
            return "\(kind), \(file.at.relative)"
        }

        private var symbol: String {
            switch file.kind {
            case .page: "safari.fill"
            case .document: "doc.text.fill"
            case .picture: "photo.fill"
            case .sound: "waveform"
            case .film: "film.fill"
            }
        }

        private var tint: Color {
            switch file.kind {
            case .page: .blue
            case .document: .orange
            case .picture: .purple
            case .sound: .green
            case .film: .pink
            }
        }
    }
}
