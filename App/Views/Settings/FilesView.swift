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
    @State private var asSource = false
    @State private var page: [PageInline.Piece]?
    @State private var pagePictures: [String: UIImage] = [:]
    @State private var pageDone = false
    private var isMarkdown: Bool { entry.name.lowercased().hasSuffix(".md") }
    private var isPage: Bool { entry.name.lowercased().hasSuffix(".html") || entry.name.lowercased().hasSuffix(".htm") }
    var body: some View {
        NavigationStack {
            Group {
                if let page, !asSource {
                    PageReader(pieces: page, pictures: pagePictures, done: pageDone)
                } else if let document, page == nil {
                    DocumentPreview(url: document).ignoresSafeArea(edges: .bottom)
                } else {
                    ScrollView { reading }
                }
            }
            .navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if let document, page == nil {
                    ToolbarItem(placement: .topBarLeading) { ShareLink(item: document) }
                } else if let text {
                    ToolbarItem(placement: .topBarLeading) { ShareLink(item: text) }
                }
                if page != nil, text != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(
                            asSource ? "Show the page" : "Show the source",
                            systemImage: asSource ? "safari" : "curlybraces"
                        ) {
                            asSource.toggle()
                        }
                    }
                }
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
                if isPage, let html = text { await showPage(html, api) }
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

extension FileReader {
    /// A page is read as its words and pictures. Each picture it points at is fetched from the computer; nothing is
    /// loaded from anywhere else.
    fileprivate func showPage(_ html: String, _ api: HermesAPI) async {
        let pieces = PageInline.pieces(of: html)
        guard !pieces.isEmpty else { return }
        page = pieces
        var size = 0
        for case .picture(let ref) in pieces.prefix(200) where pagePictures[ref] == nil && size < 24_000_000 {
            if ref.hasPrefix("data:") || ref.lowercased().hasPrefix("http") { continue }
            // The picture service only serves some folders. The file service serves any file the person can open.
            let path = PageInline.resolve(ref, beside: entry.path)
            var d = try? await api.media(path)
            if d == nil { d = try? await api.download(path) }
            guard let d, let image = await Images.display(d) else { continue }
            pagePictures[ref] = image
            size += d.count
        }
        pageDone = true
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

/// A page Hermes made, shown as its words and pictures. The app has no web view on purpose, so a page's layout is
/// not reproduced: what it says and shows is, with each picture fetched from the computer.
private struct PageReader: View {
    let pieces: [PageInline.Piece]
    let pictures: [String: UIImage]
    let done: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, p in
                    switch p {
                    case .heading(let t):
                        Text(t).font(.title3.bold()).padding(.top, 6).accessibilityAddTraits(.isHeader)
                    case .text(let t): Text(t).textSelection(.enabled)
                    case .picture(let ref):
                        if let image = pictures[ref] {
                            Image(uiImage: image)
                                .resizable().scaledToFit()
                                .frame(maxWidth: min(image.size.width, 520))
                                .clipShape(.rect(cornerRadius: 12))
                                .accessibilityLabel("Picture from the page")
                        } else if done {
                            Label("A picture that couldn’t be fetched", systemImage: "photo")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            ProgressView().frame(width: 120, height: 90)
                                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                                .accessibilityLabel("Fetching a picture")
                        }
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
