import HermsightKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Save first, then send. If sending isn't possible right now, the app delivers it, with the same ids, when it next runs.
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.discard()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.close = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await model.read(items) }
    }
}

@Observable final class ShareModel {
    enum Phase: Equatable { case reading, ready, sending, sent, saved, failed(String) }
    var phase = Phase.reading
    var note = ""
    var shared = ""
    var picked: SharedPlaybook?
    private(set) var files: [Capture.File] = []
    private(set) var skipped: [String] = []
    let playbooks = SharedPlaybook.load()
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored private let staging = UUID().uuidString.lowercased()
    @ObservationIgnored private var total = 0

    private var staged: URL { FileManager.default.temporaryDirectory.appending(path: staging) }
    private var folder: URL {
        try? FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        return staged
    }

    func read(_ items: [NSExtensionItem]) async {
        var texts: [String] = []
        for p in items.flatMap({ $0.attachments ?? [] }).prefix(10) {
            let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
            if types.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }),
                let u = await Self.url(p), !u.isFileURL
            {
                texts.append(u.absoluteString)
            } else if let t = types.first(where: { $0.conforms(to: .image) }) {
                await add(p, t, image: true)
            } else if types.contains(where: { $0.conforms(to: .plainText) })
                && !types.contains(where: { $0.conforms(to: .fileURL) }), let s = await Self.text(p)
            {
                texts.append(s)
            } else if let t = types.first(where: { $0.conforms(to: .data) }) {
                await add(p, t, image: false)
            }
        }
        if texts.isEmpty,
            let t = items.compactMap({ $0.attributedContentText?.string })
                .first(where: { !$0.isEmpty })
        {
            texts.append(t)
        }
        var seen = Set<String>()
        shared = String(texts.filter { seen.insert($0).inserted }.joined(separator: "\n").prefix(20_000))
        phase =
            shared.isEmpty && files.isEmpty ? .failed("There was nothing here that Hermsight can send.") : .ready
    }

    /// Extensions get little memory, so nothing is loaded before its size is known: photos are shrunk from disk and
    /// big files are refused.
    private func add(_ p: NSItemProvider, _ t: UTType, image: Bool) async {
        let refused = p.suggestedName ?? "One item"
        let name = UUID().uuidString
        let room = min(Self.largest, Self.largestTogether - total)
        let size = await Self.copy(p, t.identifier, to: folder.appending(path: name), image: image, limit: room)
        guard let size else {
            skipped.append(refused)
            return
        }
        total += size
        let ext = image ? "jpg" : t.preferredFilenameExtension ?? "dat"
        let base = p.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? (image ? "Photo" : "File")
        files.append(
            Capture.File(
                name: base + "." + ext, mime: image ? "image/jpeg" : t.preferredMIMEType ?? "application/octet-stream",
                file: name))
    }

    private static let largest = 12_000_000
    private static let largestTogether = 30_000_000

    var steps: [String] {
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = picked {
            let b = Playbook(title: p.title, steps: p.steps)
            let value = [shared, n].filter { !$0.isEmpty }
                .joined(separator: "\n")
            if let blank = p.blank { return b.filled([blank: value]) }
            return b.steps.enumerated()
                .map { $0.offset == 0 && !value.isEmpty ? $0.element + "\n\n" + value : $0.element }
        }
        return [[n, shared].filter { !$0.isEmpty }.joined(separator: "\n\n")]
    }

    func send() async {
        phase = .sending
        var s = steps
        if s.first?.isEmpty ?? true { s = ["Take a look at this."] }
        let c = Capture(steps: s, files: files, title: picked?.title ?? "")
        guard let box = CaptureBox.folder(c.id) else {
            phase = .failed("Open Hermsight and connect to your Hermes first.")
            return
        }
        do {
            try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
            for f in files {
                try FileManager.default.copyItem(at: folder.appending(path: f.file), to: box.appending(path: f.file))
            }
            // Written last: the app ignores a folder without it.
            try JSONEncoder()
                .encode(c)
                .write(
                    to: box.appending(path: "capture.json"),
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            CaptureBox.remove(c.id)
            phase = .failed("It couldn’t be saved. \(error.localizedDescription)")
            return
        }
        guard let d = Secrets.load(.sharePass),
            let pass = try? JSONDecoder()
                .decode(SharePass.self, from: d), pass.usable
        else {
            await finish(.saved)
            return
        }
        do {
            try await CaptureSender.send(c, pass: pass) { try? Data(contentsOf: box.appending(path: $0.file)) }
            CaptureBox.remove(c.id)
            await finish(.sent)
        } catch { await finish(.saved) }
    }

    /// Cancelled means gone: nothing that was about to be shared stays on the phone.
    func cancel() {
        discard()
        close()
    }

    func discard() { try? FileManager.default.removeItem(at: staged) }

    private func finish(_ p: Phase) async {
        phase = p
        discard()
        try? await Task.sleep(for: .seconds(p == .sent ? 1.1 : 2.4))
        close()
    }

    nonisolated private static func url(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) } }
    }

    nonisolated private static func text(_ p: NSItemProvider) async -> String? {
        await withCheckedContinuation { c in _ = p.loadObject(ofClass: String.self) { s, _ in c.resume(returning: s) } }
    }

    /// Puts the item at `to` and returns its size, or nil if it can't be read or is too big.
    nonisolated private static func copy(
        _ p: NSItemProvider, _ type: String, to: URL, image: Bool, limit: Int
    ) async -> Int? {
        await withCheckedContinuation { c in
            _ = p.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                guard let source else { return c.resume(returning: nil) }
                if image, let d = shrink(source) {
                    let saved = d.count <= limit && (try? d.write(to: to)) != nil
                    return c.resume(returning: saved ? d.count : nil)
                }
                guard let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= limit,
                    (try? FileManager.default.copyItem(at: source, to: to)) != nil
                else { return c.resume(returning: nil) }
                c.resume(returning: size)
            }
        }
    }

    nonisolated private static func shrink(_ u: URL) -> Data? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let o: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1800,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
            .flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.8) }
    }
}

private struct ShareView: View {
    @Bindable var model: ShareModel
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .reading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .sending: ProgressView("Sending to Hermes").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .sent:
                    ContentUnavailableView(
                        "Sent", systemImage: "checkmark.circle.fill", description: Text("Hermes is on it."))
                case .saved:
                    ContentUnavailableView(
                        "Saved", systemImage: "tray.and.arrow.down.fill",
                        description: Text("It sends when you next open Hermsight."))
                case .failed(let why):
                    ContentUnavailableView("Not sent", systemImage: "exclamationmark.triangle", description: Text(why))
                case .ready: form
                }
            }
            .navigationTitle("Send to Hermes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.phase != .sending && model.phase != .sent { Button("Cancel") { model.cancel() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.phase == .ready {
                        Button("Send") {
                            focused = false
                            Task { await model.send() }
                        }
                    }
                }
            }
        }
        .tint(.accentColor)
    }

    private var form: some View {
        Form {
            Section {
                TextField(
                    model.picked == nil ? "What should Hermes do with this?" : "Add a note", text: $model.note,
                    axis: .vertical
                )
                .lineLimit(2...6)
                .focused($focused)
            }
            Section("Sharing") {
                if !model.shared.isEmpty {
                    Text(model.shared)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                }
                ForEach(model.files, id: \.file) {
                    Label($0.name, systemImage: $0.mime.hasPrefix("image/") ? "photo" : "doc").lineLimit(1)
                }
                ForEach(model.skipped, id: \.self) {
                    Label("\($0) is too large to share", systemImage: "exclamationmark.triangle").foregroundStyle(
                        .orange)
                }
            }
            if !model.playbooks.isEmpty {
                Section("Playbook") {
                    ForEach(model.playbooks) { p in
                        Button {
                            model.picked = model.picked == p ? nil : p
                        } label: {
                            HStack {
                                Label(p.title, systemImage: p.icon)
                                Spacer()
                                if model.picked == p {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.tint)
                                }
                            }.contentShape(.rect)
                        }
                        .tint(.primary).accessibilityAddTraits(model.picked == p ? .isSelected : [])
                    }
                }
            }
        }
    }
}
