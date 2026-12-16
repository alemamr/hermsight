import HermsightKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    let store: ChatStore
    let sent: () -> Void
    @Environment(AppModel.self) private var app
    @State private var dictation = Dictation()
    @State private var base = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var taking = false
    @Environment(CommandsModel.self) private var commands
    @AppStorage(Prefs.sendMode) private var modeName = SendMode.queue.rawValue
    @FocusState private var focused: Bool

    private var empty: Bool {
        store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.attachments.isEmpty
    }

    private var matches: [SlashCommand] {
        guard store.draft.hasPrefix("/"), !store.draft.contains(where: \.isWhitespace) else { return [] }
        return Array(SlashCommand.matches(commands.all, store.draft).prefix(5))
    }
    private var mode: SendMode { SendMode(rawValue: modeName) ?? .queue }
    private var running: Bool { store.transcript.isRunning }

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            if !matches.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(matches) { c in
                        Button {
                            Haptics.tap()
                            store.draft = c.name + " "
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: c.symbol).foregroundStyle(.tint).frame(width: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.name).font(.subheadline.monospaced().weight(.semibold))
                                    if !c.summary.isEmpty {
                                        Text(c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }
            if !store.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(store.attachments) { a in
                            AttachmentChip(a: a) {
                                store.attachments.removeAll { $0.id == a.id }
                                try? FileManager.default.removeItem(at: a.url)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let e = dictation.error { Text(e).font(.caption).foregroundStyle(.red).padding(.horizontal, 6) }
            if running, !empty { modes }
            TextField(prompt, text: $store.draft, axis: .vertical)
                .lineLimit(1...8)
                .focused($focused)
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .accessibilityLabel("Message Hermes")
                .background { PasteCatcher { paste($0) } }
            HStack(spacing: 4) {
                attach
                Button("Commands", systemImage: "chevron.left.forwardslash.chevron.right") {
                    app.router.chatPanel = .commands
                }
                .buttonStyle(IconTap(width: 44))
                controls
                Spacer(minLength: 0)
                Button(
                    dictation.isListening ? "Stop dictation" : "Dictate",
                    systemImage: dictation.isListening ? "waveform" : "mic"
                ) {
                    base = store.draft.isEmpty ? "" : store.draft + " "
                    Task { await dictation.toggle(app) }
                }
                .buttonStyle(IconTap(style: dictation.isListening ? AnyShapeStyle(.red) : AnyShapeStyle(.tint)))
                .symbolEffect(.variableColor, isActive: dictation.isListening)
                .overlay { if dictation.isWorking { ProgressView().controlSize(.small) } }
                send
            }
            .font(.body.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding(.horizontal, 10).padding(.bottom, 8)
        .readable()
        .onChange(of: dictation.text) { _, t in if !t.isEmpty { store.draft = base + t } }
        .onDisappear { dictation.cancel() }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 6, matching: .images)
        .onChange(of: photos) { _, p in
            guard !p.isEmpty else { return }
            photos = []
            Task {
                for (n, i) in p.enumerated() {
                    guard let d = try? await i.loadTransferable(type: Data.self), let small = await Images.prepare(d)
                    else {
                        app.toast("One photo couldn’t be read")
                        continue
                    }
                    attach(small, "Photo \(n + 1).jpg", "image/jpeg")
                }
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            for u in (try? r.get()) ?? [] {
                guard u.startAccessingSecurityScopedResource() else { continue }
                defer { u.stopAccessingSecurityScopedResource() }
                if let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 20_000_000 {
                    app.toast("“\(u.lastPathComponent)” is over 20 MB")
                    continue
                }
                guard let d = try? Data(contentsOf: u) else {
                    app.toast("“\(u.lastPathComponent)” couldn’t be read")
                    continue
                }
                attach(
                    d, u.lastPathComponent,
                    UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
            }
        }
        .fullScreenCover(isPresented: $taking) {
            CameraPicker { img in
                if let d = img?.jpegData(compressionQuality: 0.85) { attach(d, "Camera.jpg", "image/jpeg") }
                taking = false
            }.ignoresSafeArea()
        }
        .onAppear { if store.isNew && store.rows.isEmpty { focused = true } }
    }

    private var prompt: String {
        if dictation.isListening { return "Listening…" }
        if dictation.isWorking { return "Writing down what you said…" }
        return running ? mode.prompt : "Message Hermes"
    }

    private var attach: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { pickingPhotos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Camera", systemImage: "camera") { taking = true }
            }
            Button("Files", systemImage: "folder") { pickingFiles = true }
            Button("Paste", systemImage: "doc.on.clipboard") { paste(UIPasteboard.general.itemProviders) }
            Divider()
            Button("Playbooks", systemImage: "bolt") { app.router.playbooks = true }
        } label: {
            Label("Attach", systemImage: "plus").labelStyle(.iconOnly).frame(width: 40, height: 44).contentShape(.rect)
        }
    }

    /// The model and what it may do, always in view.
    private var controls: some View {
        Button {
            app.router.chatPanel = .model
        } label: {
            let p = Permission.of(Permission.current(store))
            HStack(spacing: 6) {
                Image(systemName: p.symbol).foregroundStyle(Color(board: p.tint))
                Text(modelName).lineLimit(1)
                if !store.transcript.effort.isEmpty, store.transcript.effort != "medium" {
                    Text(Effort.name(store.transcript.effort)).foregroundStyle(.secondary)
                }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .frame(height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model, effort and permission")
        .accessibilityValue("\(modelName), \(Permission.of(Permission.current(store)).title)")
    }

    private var modelName: String {
        let m = store.model?.model ?? store.transcript.model
        return m.isEmpty ? "Controls" : m.split(separator: "/").last.map(String.init) ?? m
    }

    /// With nothing written while Hermes works, the same button stops it.
    @ViewBuilder private var send: some View {
        if running && empty {
            StopButton(store: store)
        } else if empty, !dictation.isListening, !dictation.isWorking {
            // With nothing written, the same place starts a spoken conversation.
            Button("Talk to Hermes", systemImage: "waveform.circle.fill") {
                Haptics.tap()
                focused = false
                Talk.shared.start(store, app)
            }
            .buttonStyle(IconTap())
            .font(.title)
        } else {
            Button("Send", systemImage: running && !empty ? mode.symbol : "arrow.up.circle.fill") { submit() }
                .buttonStyle(IconTap())
                .font(.title)
                .contentTransition(.symbolEffect(.replace))
                .disabled(empty)
        }
    }

    /// While Hermes works there is more than one way to say something.
    private var modes: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(SendMode.allCases) { m in
                    Button {
                        Haptics.tap()
                        withAnimation(.snappy(duration: 0.2)) { modeName = m.rawValue }
                    } label: {
                        Label(m.title, systemImage: m.icon)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .foregroundStyle(mode == m ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .background(
                                mode == m ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.tertiarySystemFill)),
                                in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(m.prompt)
                    .accessibilityAddTraits(mode == m ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
    }

    private func submit() {
        guard !empty else { return }
        dictation.cancel()
        Haptics.tap()
        let text = store.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only plain words can be steered; files and commands go the ordinary way.
        if running, store.attachments.isEmpty, !text.hasPrefix("/"), mode != .queue {
            store.draft = ""
            Task {
                switch mode {
                case .queue: break
                case .steer: await store.steer(text)
                case .redirect: await store.redirect(text)
                case .aside: await store.side("prompt.btw", text, "Asked on the side. The answer appears here.")
                case .background:
                    await store.side("prompt.background", text, "Started in the background. The result appears here.")
                }
            }
        } else {
            store.send()
        }
        sent()
    }

    /// Pictures and files from the clipboard become attachments. Words go into the message.
    private func paste(_ providers: [NSItemProvider]) {
        let files = providers.filter(Pasted.isAttachment)
        guard !files.isEmpty else {
            if let words = UIPasteboard.general.string, !words.isEmpty {
                store.draft += words
            } else {
                app.toast("Nothing on the clipboard to paste")
            }
            return
        }
        Haptics.tap()
        let already = store.attachments.count
        Task {
            for (n, p) in files.prefix(6).enumerated() {
                guard let f = await Pasted.load(p, number: already + n + 1) else {
                    // iOS asks before an app reads the clipboard by itself, and the answer may have been no. Paste
                    // chosen in the box's own menu is the person's doing, so it is never asked about.
                    app.toast("Couldn’t read the clipboard. Touch and hold the message box and choose Paste")
                    continue
                }
                if f.data.count > 20_000_000 {
                    app.toast("“\(f.name)” is over 20 MB")
                    continue
                }
                attach(f.data, f.name, f.mime)
            }
        }
    }

    private func attach(_ d: Data, _ name: String, _ mime: String) {
        let a = Attachment(name: name, mime: mime, file: UUID().uuidString)
        do {
            try d.write(to: a.url, options: .completeFileProtectionUntilFirstUserAuthentication)
            store.attachments.append(a)
        } catch { app.toast("Couldn’t attach “\(name)”") }
    }
}

private struct AttachmentChip: View {
    let a: Attachment
    let remove: () -> Void
    @State private var thumb: UIImage?
    var body: some View {
        HStack(spacing: 8) {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(.rect(cornerRadius: 8))
            } else {
                Image(systemName: a.isImage ? "photo" : "doc").frame(width: 36, height: 36)
            }
            Text(a.name).font(.footnote).lineLimit(1).frame(maxWidth: 130)
            Button("Remove \(a.name)", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, minHeight: 40)
        }
        .padding(.leading, 6).background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12))
        .task { if a.isImage { thumb = await Images.thumbnail(a.url) } }
    }
}
