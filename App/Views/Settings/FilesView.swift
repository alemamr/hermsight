import HermsightKit
import QuickLook
import SwiftUI

struct FilesView: View {
    let path: String, title: String
    @Environment(AppModel.self) private var app
    @State private var entries: [FileEntry] = []
    @State private var loading = true
    @State private var error: String?
    @State private var reading: FileEntry?
    var body: some View {
        List(entries) { e in
            if e.isDirectory {
                NavigationLink {
                    FilesView(path: e.path, title: e.name)
                } label: {
                    Label(e.name, systemImage: "folder.fill")
                }
            } else {
                Button {
                    reading = e
                } label: {
                    LabeledContent {
                        Text(e.size.formatted(.byteCount(style: .file)))
                    } label: {
                        Label(e.name, systemImage: "doc").lineLimit(1)
                    }
                }
                .tint(.primary)
            }
        }
        .overlay {
            if let error {
                ContentUnavailableView(
                    "Couldn’t open this folder", systemImage: "folder.badge.questionmark", description: Text(error))
            } else if entries.isEmpty {
                if loading && !app.isDemo {
                    ProgressView()
                } else {
                    ContentUnavailableView("Empty", systemImage: "folder")
                }
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task { await load() }.refreshable { await load() }
        .sheet(item: $reading) { FileReader(entry: $0) }
    }

    private func load() async {
        guard let api = app.api else {
            loading = false
            return
        }
        do {
            entries = try await api.list(path)
            error = nil
        } catch { if !error.isCancellation { self.error = error.friendly } }
        loading = false
    }
}

struct FileReader: View {
    let entry: FileEntry
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var image: UIImage?
    @State private var document: URL?
    @State private var error: String?
    private var isMarkdown: Bool { entry.name.lowercased().hasSuffix(".md") }
    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    DocumentPreview(url: document).ignoresSafeArea(edges: .bottom)
                } else {
                    ScrollView { reading }
                }
            }
            .navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if let text { ToolbarItem(placement: .topBarLeading) { ShareLink(item: text) } }
                if let document { ToolbarItem(placement: .topBarLeading) { ShareLink(item: document) } }
            }
        }
        .task { await load() }
        .onDisappear { Previews.forget(document) }
    }

    @ViewBuilder private var reading: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit()
        } else if let text {
            Group {
                if isMarkdown {
                    MarkdownView(blocks: Markdown.parse(text))
                } else {
                    Text(text)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let error {
            ContentUnavailableView(
                "Can’t preview this file", systemImage: "doc.questionmark", description: Text(error))
        } else {
            ProgressView().padding(60)
        }
    }

    private func load() async {
        guard let api = app.api else {
            error = "Connect to your Hermes to open its files."
            return
        }
        do {
            if FileKind.of(entry.name) == .image, let d = try await api.media(entry.path) {
                image = await Images.display(d)
                if image == nil { error = "The picture couldn’t be read." }
                return
            }
            let v = try await api.call("GET", "/api/fs/read-text", query: ["path": entry.path])
            if v["binary"].bool != true {
                text = v["text"].string
            } else if FileKind.mayPreview(entry.name) {
                // PDFs, spreadsheets, slides and the like: the system's own viewer shows them, on the phone.
                let d = try await api.download(entry.path)
                document = try await Previews.keep(d, named: entry.name)
            } else {
                error = "It isn’t a text file."
            }
        } catch { if !error.isCancellation { self.error = error.friendly } }
    }
}

/// The system's viewer for a file that was fetched to the phone.
private struct DocumentPreview: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }

    func updateUIViewController(_ c: QLPreviewController, context: Context) {}

    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ u: URL) { url = u }
        func numberOfPreviewItems(in c: QLPreviewController) -> Int { 1 }
        func previewController(_ c: QLPreviewController, previewItemAt i: Int) -> any QLPreviewItem { url as NSURL }
    }
}

/// Files fetched for viewing. Each one is locked with the phone and removed when its viewer closes.
enum Previews {
    nonisolated private static var folder: URL { FileManager.default.temporaryDirectory.appending(path: "Previews") }

    @concurrent nonisolated static func keep(_ data: Data, named name: String) async throws -> URL {
        let dir = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appending(path: FileKind.safeName(name))
        try data.write(to: u, options: [.atomic, .completeFileProtection])
        return u
    }

    static func forget(_ u: URL?) {
        guard let u else { return }
        try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
    }

    /// What an app that was closed with a file open left behind.
    static func tidy() { try? FileManager.default.removeItem(at: folder) }
}
