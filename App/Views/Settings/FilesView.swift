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
    /// How a page is shown: running, as its words and pictures, or as it was written.
    enum Look: String, CaseIterable, Identifiable {
        case page = "Page", words = "Words only", source = "Source"
        var id: String { rawValue }
    }
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment
    @AppStorage(Prefs.accent) private var accent = AccentTheme.bronze.rawValue
    @State private var text: String?
    @State private var image: UIImage?
    /// The file as it is on the computer, for sharing and for the system's viewer.
    @State private var original: URL?
    @State private var showsDocument = false
    @State private var error: String?
    @State private var look = Look.page
    @State private var room: PageRoom?
    @State private var startingOver = false
    @State private var words: [PageInline.Piece]?
    @State private var pictures: [String: UIImage] = [:]
    @State private var wordsDone = false
    private var isMarkdown: Bool { entry.name.lowercased().hasSuffix(".md") }

    var body: some View {
        NavigationStack {
            Group {
                if let room, look == .page {
                    PageScreen(room: room) { look = .words }
                } else if room != nil, look == .words {
                    if let words {
                        PageReader(pieces: words, pictures: pictures, done: wordsDone)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).task { await readWords() }
                    }
                } else if showsDocument, let original {
                    DocumentPreview(url: original).ignoresSafeArea(edges: .bottom)
                } else {
                    ScrollView { reading }
                }
            }
            .navigationTitle(room.flatMap { $0.title.isEmpty ? nil : $0.title } ?? entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if let original {
                    ToolbarItem(placement: .topBarLeading) { ShareLink(item: original) }
                }
                if room != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu("How to show it", systemImage: "textformat.size") {
                            Picker("Show", selection: $look) { ForEach(Look.allCases) { Text($0.rawValue).tag($0) } }
                            if look == .page {
                                Button("Start over", systemImage: "arrow.counterclockwise", role: .destructive) {
                                    startingOver = true
                                }
                            }
                        }
                    }
                }
            }
        }
        .alert("Start over?", isPresented: $startingOver) {
            Button("Start over", role: .destructive) {
                Task {
                    do { try await room?.startOver() } catch { app.toast(error.friendly) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This erases what the page saved on this iPhone, such as your progress in a game.")
        }
        // A drag inside a running page belongs to the page. Done closes it.
        .interactiveDismissDisabled(room != nil && look == .page)
        .task { await load() }
        .onDisappear {
            room?.close()
            Previews.forget(original)
        }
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
            if app.isDemo, let t = DemoFiles.text(entry.path) {
                await show(t, whole: true) { _ in throw URLError(.fileDoesNotExist) }
            } else {
                error = "Connect to your Hermes to open its files."
            }
            return
        }
        do {
            if FileKind.of(entry.name) == .image {
                let d = try await api.picture(entry.path)
                image = await Images.display(d)
                if image == nil { error = "The picture couldn’t be read." }
                original = try? await Previews.keep(d, named: entry.name)
                return
            }
            let v = try await api.call("GET", "/api/fs/read-text", query: ["path": entry.path])
            if v["binary"].bool != true {
                await show(v["text"].string ?? "", whole: v["truncated"].bool != true) { try await api.download($0) }
            } else if FileKind.mayPreview(entry.name) {
                // PDFs, spreadsheets, slides, sound and video: the system's own viewer shows them, on the phone.
                let d = try await api.download(entry.path)
                original = try await Previews.keep(d, named: entry.name)
                showsDocument = true
            } else {
                error = "It isn’t a text file."
            }
        } catch { if !error.isCancellation { self.error = error.friendly } }
    }

    private func show(_ t: String, whole: Bool, fetch: @escaping @Sendable (String) async throws -> Data) async {
        var t = t
        if !whole, PageRules.isPage(entry.name), let d = try? await fetch(entry.path) {
            t = String(decoding: d, as: UTF8.self)
        }
        text = t
        if PageRules.isPage(entry.name) {
            room = PageRoom(path: entry.path, html: t, accent: hex, fetch: fetch)
        }
        if whole { original = try? await Previews.keep(Data(t.utf8), named: entry.name) }
    }

    private var hex: String {
        let c = (AccentTheme(rawValue: accent) ?? .bronze).color.resolve(in: environment)
        func part(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", part(c.red), part(c.green), part(c.blue))
    }

    /// A page read as its words and pictures. Each picture it points at is fetched from the computer; nothing is
    /// loaded from anywhere else.
    private func readWords() async {
        let pieces = PageInline.pieces(of: text ?? "")
        guard !pieces.isEmpty else {
            look = .source
            app.toast("This page has no words of its own.")
            return
        }
        words = pieces
        Task {
            var size = 0
            for case .picture(let ref) in pieces.prefix(200) where pictures[ref] == nil && size < 24_000_000 {
                if ref.hasPrefix("data:") || ref.lowercased().hasPrefix("http") { continue }
                guard let api = app.api else { break }
                let path = PageInline.resolve(ref, beside: entry.path)
                guard let d = try? await api.picture(path), let image = await Images.display(d) else { continue }
                pictures[ref] = image
                size += d.count
            }
            wordsDone = true
        }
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

/// A page Hermes made, shown as its words and pictures instead of running. Its layout is not reproduced.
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
