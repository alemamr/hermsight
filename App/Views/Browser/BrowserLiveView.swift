import HermsightKit
import SwiftUI
import UIKit

/// Hermes's own browser, live. Looking is all it does until the person takes control; then their taps, swipes
/// and typing go to the page and Hermes's browser steps wait.
struct BrowserLiveView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var wide
    @Environment(\.verticalSizeClass) private var tall
    @State private var zoomed = false
    @State private var typing = false
    @State private var handingBack = false
    @State private var closeAfter = false
    @State private var pickingTab = false

    var body: some View {
        let b = app.browser
        NavigationStack {
            // Once a second, so an old picture says how old it is without anything else having to change.
            TimelineView(.periodic(from: .now, by: 1)) { t in
                let screen = b.screen(now: t.date)
                VStack(spacing: 0) {
                    // On its own line, so it never covers part of the page.
                    if screen.phase == .live { WhoHasIt().padding(.vertical, 8) }
                    BrowserStage(screen: screen, zoomed: $zoomed)
                    BrowserControls(screen: screen, typing: $typing) {
                        closeAfter = false
                        handingBack = true
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        if b.mine {
                            closeAfter = true
                            handingBack = true
                        } else {
                            b.showing = false
                        }
                    }
                }
                ToolbarItem(placement: .principal) { title(b) }
                ToolbarItemGroup(placement: .primaryAction) {
                    if wide == .compact, tall == .regular, b.picture != nil {
                        Button(
                            zoomed ? "Show the whole page" : "Make the page bigger",
                            systemImage: zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass"
                        ) { zoomed.toggle() }
                    }
                    if let s = b.status, s.tabs.count > 1 {
                        Button("Tabs, \(s.tabs.count) open", systemImage: "square.on.square") { pickingTab = true }
                    }
                }
            }
        }
        .task { await b.watch(full: true) }
        .sheet(isPresented: $handingBack) { HandBackSheet(closeAfter: closeAfter) }
        .sheet(isPresented: $pickingTab) { BrowserTabsSheet() }
        .interactiveDismissDisabled()
    }

    private func title(_ b: BrowserModel) -> some View {
        let name = b.shot?.title ?? ""
        let site = b.shot?.site ?? ""
        return VStack(spacing: 1) {
            Text(name.isEmpty ? "Hermes’s browser" : name).font(.subheadline.weight(.semibold)).lineLimit(1)
            if !site.isEmpty { Text(site).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: The page

private struct Ripple: Identifiable {
    let id = UUID()
    let at: CGPoint
}

private struct BrowserStage: View {
    let screen: BrowserScreen
    @Binding var zoomed: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.displayScale) private var scale
    @State private var pan = 0.0
    @State private var panFrom: Double?
    @State private var sent = 0.0
    @State private var sideways: Bool?
    @State private var ripples: [Ripple] = []

    var body: some View {
        let b = app.browser
        GeometryReader { room in
            ZStack {
                if let image = b.picture, screen.keepsPicture {
                    let size = BrowserTouch.size(
                        picture: (image.size.width, image.size.height), room: (room.size.width, room.size.height),
                        zoomed: zoomed)
                    let slack = max(0, (size.width - room.size.width) / 2)
                    page(image, CGSize(width: size.width, height: size.height), slack)
                        .offset(x: max(-slack, min(slack, pan)))
                        .onChange(of: size.width, initial: true) { _, w in
                            b.wanted = Int(min(1400, max(320, w * scale)))
                        }
                }
                if screen.phase != .live { BrowserStateCard(screen: screen) }
                VStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if let n = b.notice {
                        Text(n)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .glassEffect(.regular, in: .rect(cornerRadius: 16))
                            .transition(.opacity)
                            .accessibilityIdentifier("browser.notice")
                    }
                }
                .padding(10)
                .animation(still ? nil : .easeOut(duration: 0.2), value: b.notice)
            }
            .frame(width: room.size.width, height: room.size.height)
            .clipped()
        }
        .onChange(of: zoomed) { _, z in if !z { pan = 0 } }
    }

    private func page(_ image: UIImage, _ size: CGSize, _ slack: Double) -> some View {
        let b = app.browser
        let live = screen.phase == .live
        return Image(uiImage: image)
            .resizable()
            .interpolation(.medium)
            .frame(width: size.width, height: size.height)
            .overlay {
                ForEach(ripples) { r in RippleMark(still: still).position(r.at) }
            }
            // A white page on a pale background still has an edge.
            .border(Color(.separator), width: 0.5)
            .opacity(live ? 1 : 0.35)
            .contentShape(.rect)
            .gesture(
                SpatialTapGesture().onEnded { v in
                    guard live else { return }
                    guard b.mine else { return b.say("Tap Take control to use the page yourself.") }
                    guard
                        let p = BrowserTouch.share(
                            x: v.location.x, y: v.location.y, width: size.width, height: size.height)
                    else { return }
                    b.tap(x: p.x, y: p.y)
                    let mark = Ripple(at: v.location)
                    ripples.append(mark)
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        ripples.removeAll { $0.id == mark.id }
                    }
                }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { v in
                        if sideways == nil {
                            sideways = slack > 0 && abs(v.translation.width) > abs(v.translation.height)
                            panFrom = pan
                            sent = 0
                        }
                        if sideways == true {
                            pan = max(-slack, min(slack, (panFrom ?? 0) + v.translation.width))
                        } else if b.mine, live, abs(v.translation.height - sent) >= 6,
                            let p = BrowserTouch.share(
                                x: v.startLocation.x, y: v.startLocation.y, width: size.width, height: size.height)
                        {
                            let swipe = v.translation.height - sent
                            sent = v.translation.height
                            b.scroll(
                                x: p.x, y: p.y,
                                dy: BrowserTouch.scroll(
                                    swipe: swipe, shownHeight: size.height,
                                    viewHeight: b.shot?.viewHeight ?? Int(size.height)))
                        }
                    }
                    .onEnded { _ in
                        sideways = nil
                        panFrom = nil
                    }
            )
            .simultaneousGesture(
                MagnifyGesture().onEnded { v in
                    if v.magnification > 1.15 { zoomed = true } else if v.magnification < 0.87 { zoomed = false }
                }
            )
            .accessibilityElement()
            .accessibilityLabel("The page in Hermes’s browser")
            .accessibilityValue(b.shot?.title ?? "")
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("browser.page")
    }
}

private struct RippleMark: View {
    let still: Bool
    @State private var grown = false
    var body: some View {
        Circle()
            .stroke(.tint, lineWidth: 3)
            .frame(width: 40, height: 40)
            .scaleEffect(still ? 1 : grown ? 1.2 : 0.4)
            .opacity(grown ? 0 : 0.9)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { withAnimation(.easeOut(duration: 0.5)) { grown = true } }
    }
}

/// Who has the browser, and what is happening in it, in a line over the page.
private struct WhoHasIt: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let b = app.browser
        let you = b.status?.youHaveIt == true
        HStack(spacing: 8) {
            Image(systemName: you ? "hand.tap.fill" : "eye.fill").foregroundStyle(
                you ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
            VStack(alignment: .leading, spacing: 1) {
                Text(you ? "You have control" : "Hermes has control").font(.footnote.weight(.semibold))
                if let more = more(b, you) {
                    Text(more).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("browser.who")
    }

    private func more(_ b: BrowserModel, _ you: Bool) -> String? {
        if you {
            guard let left = b.status?.idleLeft, left < 60 else { return nil }
            return "Goes back to Hermes in \(BrowserScreen.span(left)) unless you touch the page"
        }
        // What Hermes is doing there, in the words the chat already uses for it.
        if let c = b.status?.chat, let live = app.openStore(c)?.transcript.live, !live.waiting { return live.text }
        // Or what the page itself says Hermes is doing there.
        return b.shot?.doing
    }
}

/// Every state that isn't a live picture says what it is and what will happen next.
private struct BrowserStateCard: View {
    let screen: BrowserScreen
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 10) {
            switch screen.phase {
            case .connecting: ProgressView().controlSize(.large)
            case .stale: Image(systemName: "clock.badge.exclamationmark").font(.largeTitle).foregroundStyle(.orange)
            case .unreachable: Image(systemName: "wifi.slash").font(.largeTitle).foregroundStyle(.secondary)
            case .closed: Image(systemName: "safari").font(.largeTitle).foregroundStyle(.secondary)
            case .noView: Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(.secondary)
            case .needsPlugin: Image(systemName: "arrow.down.circle").font(.largeTitle).foregroundStyle(.tint)
            case .live: EmptyView()
            }
            Text(screen.headline).font(.headline).multilineTextAlignment(.center)
            if !screen.detail.isEmpty {
                Text(screen.detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if screen.phase == .needsPlugin, SetupGuide.published != nil {
                let line = SetupGuide.command.components(separatedBy: " && ").first ?? SetupGuide.command
                Text(line).font(.caption.monospaced()).textSelection(.enabled).multilineTextAlignment(.leading)
                    .padding(10)
                    .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
                Button("Copy the command", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = line
                    app.browser.say("Copied. Run it in a terminal on your computer.")
                }
                .buttonStyle(.bordered)
            }
            if screen.phase == .stale || screen.phase == .needsPlugin {
                Button("Try again") { app.browser.nudge() }.buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(maxWidth: 360)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser.state")
    }
}

// MARK: Controls

private struct BrowserControls: View {
    let screen: BrowserScreen
    @Binding var typing: Bool
    let handBack: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let b = app.browser
        VStack(spacing: 10) {
            if b.mine {
                if typing { TypeBar() }
                HStack(spacing: 4) {
                    Button("Back", systemImage: "chevron.left") { b.go("back") }
                    Button("Forward", systemImage: "chevron.right") { b.go("forward") }
                    Button("Reload", systemImage: "arrow.clockwise") { b.go("reload") }
                    Spacer()
                    Button(
                        typing ? "Hide the keyboard" : "Type into the page",
                        systemImage: typing ? "keyboard.chevron.compact.down" : "keyboard"
                    ) {
                        typing.toggle()
                    }
                }
                .buttonStyle(IconTap())
                Button(action: handBack) { Text("Give back control").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(b.changing)
            } else {
                if let s = b.status, s.turnedAway > 0, s.waitingChat != nil, !b.told {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(
                            s.turnedAway == 1
                                ? "Hermes tried to use the browser once while you had it, and is waiting to hear from you."
                                : "Hermes tried to use the browser \(s.turnedAway) times while you had it, and is waiting to hear from you."
                        )
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        Button("Tell Hermes to carry on") { Task { await b.give(tell: true) } }
                            .font(.footnote.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                }
                Button {
                    Task { await b.take() }
                } label: {
                    Text("Take control").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!screen.canTakeControl || b.changing)
                Text(
                    "Your taps and typing go to the page, and Hermes’s own browser steps wait. Control goes back by itself when you leave the app or stop touching the page."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .onChange(of: b.mine) { _, mine in if !mine { typing = false } }
        // A tap on a field raises the keyboard, as it would in Safari. A tap the computer says hit nothing to type
        // into puts it away.
        .onChange(of: b.fieldAnswers) { if b.mine { typing = b.field != .none } }
    }
}

/// The phone's keyboard, typing into whatever was tapped on the page. Each letter goes as it is typed. A field for a
/// code gets the number pad and a way to paste the code; a password field hides what is typed.
private struct TypeBar: View {
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var sent = ""
    @State private var hidden = false
    @State private var letters = false
    @FocusState private var focus: Bool

    var body: some View {
        let b = app.browser
        let code = b.field == .code && !letters
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Group {
                    if hidden {
                        SecureField(code ? "The code" : "Type into the page", text: $text)
                    } else {
                        TextField(code ? "The code" : "Type into the page", text: $text)
                    }
                }
                .focused($focus)
                .keyboardType(code ? .numberPad : b.field == .number ? .numbersAndPunctuation : .default)
                .textContentType(code ? .oneTimeCode : nil)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit {
                    b.key("Enter")
                    clear()
                    focus = true
                }
                // A different keyboard only shows once the field is made again.
                .id("\(code)\(hidden)\(b.field == .number)")
                .padding(.horizontal, 12).frame(minHeight: 40)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("browser.type")
                Button(hidden ? "Show what I type" : "Hide what I type", systemImage: hidden ? "eye.slash" : "eye") {
                    // What is already in the page's field stays there. Only this copy of it starts again.
                    clear()
                    hidden.toggle()
                }
                Button("Delete", systemImage: "delete.left") {
                    if text.isEmpty { b.key("Backspace") } else { text.removeLast() }
                }
                if b.field == .code {
                    // The number pad has no Enter key.
                    Button("Press Enter", systemImage: "return") {
                        b.key("Enter")
                        clear()
                    }
                } else {
                    Button("Next field", systemImage: "arrow.right.to.line") {
                        b.key("Tab")
                        clear()
                    }
                }
            }
            .buttonStyle(IconTap(width: 40, height: 40))
            if b.field == .code {
                HStack(spacing: 10) {
                    // The system's own paste button: it pastes only when tapped, so iOS never asks for permission.
                    PasteButton(payloadType: String.self) { got in
                        Task { @MainActor in paste(got.first ?? "") }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .accessibilityHint("Pastes the code you copied into the page’s field")
                    Text("Copied the code? Paste it here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(letters ? "Numbers" : "Letters") { letters.toggle() }
                        .font(.caption.weight(.semibold))
                        .accessibilityLabel(letters ? "Use the number pad" : "Use the keyboard with letters")
                }
            } else {
                Text("Tap a field on the page first. What you type goes into it as you type.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: text) { _, new in
            b.typed(from: sent, to: new)
            sent = new
        }
        // A tap may have moved to another field. This copy no longer matches what that field holds.
        .onChange(of: b.taps) { clear() }
        .onChange(of: b.fieldAnswers, initial: true) {
            hidden = b.field == .secret
            letters = false
        }
        .onChange(of: "\(code)\(hidden)") { focus = true }
        .onAppear { focus = true }
    }

    /// Only the code goes in, even when the whole message it came in was copied.
    private func paste(_ s: String) {
        let code = BrowserField.code(in: s) ?? s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        text = code
        focus = true
    }

    private func clear() {
        sent = ""
        text = ""
    }
}

// MARK: Sheets

/// Handing the browser back, with the choice to tell the chat so Hermes knows it may go on.
private struct HandBackSheet: View {
    let closeAfter: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var tell = true
    @State private var note = ""
    @State private var busy = false

    var body: some View {
        let b = app.browser
        let chat = b.chat
        let away = b.status?.turnedAway ?? 0
        NavigationStack {
            Form {
                Section {
                    Text(
                        away > 0
                            ? "Hermes tried to use the browser while you had it and is waiting to hear from you."
                            : "Hermes can use its browser again as soon as you hand it back. The page stays as you leave it."
                    )
                }
                if chat != nil {
                    Section {
                        Toggle("Tell Hermes to carry on", isOn: $tell)
                        if tell {
                            TextField("What you did (optional)", text: $note, axis: .vertical).lineLimit(1...4)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    // Over the button rather than under the list, where the half-height sheet hid it.
                    if let chat {
                        Text(
                            tell
                                ? "Sends a short message to “\(name(chat))” saying the browser is free and the page is where you left it."
                                : "Hermes isn’t told. It finds the browser free the next time it tries."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    handBack
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("Give back control").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Keep control") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            tell = away > 0 || chat.flatMap { app.openStore($0)?.transcript.isRunning } == true
        }
    }

    private var handBack: some View {
        let b = app.browser
        let chat = b.chat
        return Button {
            busy = true
            Task {
                await b.give(tell: tell && chat != nil, note: note)
                dismiss()
                if closeAfter { b.showing = false }
            }
        } label: {
            Text(closeAfter ? "Give back control and close" : "Give back control").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(busy)
        .accessibilityIdentifier("browser.handback")
    }

    private func name(_ chat: String) -> String {
        app.openStore(chat)?.title ?? app.chats.row(for: chat)?.title ?? "the chat"
    }
}

/// The browser's tabs by title and site. Never a page's whole address.
private struct BrowserTabsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let b = app.browser
        let tabs = b.status?.tabs ?? []
        let shown = b.tab ?? b.shot?.tab
        NavigationStack {
            List {
                Section {
                    ForEach(tabs) { t in
                        Button {
                            b.choose(t)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name).font(.body).lineLimit(2)
                                    if !t.site.isEmpty, t.site != t.name {
                                        Text(t.site).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                if t.id == shown {
                                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Showing")
                                }
                            }
                            .contentShape(.rect)
                        }
                        .tint(.primary)
                        .swipeActions {
                            if b.mine, tabs.count > 1 {
                                Button("Close", systemImage: "xmark", role: .destructive) { b.close(t) }
                            }
                        }
                    }
                } footer: {
                    Text(
                        b.mine
                            ? "Tap a tab to bring it to the front. Swipe one to close it."
                            : "Tap a tab to look at it. Take control to close tabs or bring one to the front."
                    )
                }
            }
            .navigationTitle("Tabs").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: The card

/// A small live picture of Hermes's browser with who has it. In a chat it shows while that chat's work is in the
/// browser; on Today it stands for the browser as a whole. Tapping it opens the live view.
struct BrowserCard: View {
    var store: ChatStore? = nil
    @Environment(AppModel.self) private var app

    var body: some View {
        let b = app.browser
        if let s = b.status, s.isInUse, belongs(s) {
            Button {
                b.open()
            } label: {
                HStack(spacing: 12) {
                    thumbnail(b)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.youHaveIt ? "You have the browser" : "Hermes is using its browser")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(place(b, s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(s.youHaveIt ? "Open" : "Watch or take control")
                            .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the live view of Hermes’s browser")
            .accessibilityIdentifier("browser.card")
        }
    }

    private func belongs(_ s: BrowserStatus) -> Bool {
        guard let store else { return true }
        let id = store.sessionID ?? store.id
        if s.chat == id || s.waitingChat == id { return true }
        guard store.transcript.isRunning, let live = store.transcript.live else { return false }
        return live.kind == .browser || live.helpers > 0
    }

    private func place(_ b: BrowserModel, _ s: BrowserStatus) -> String {
        let site = b.shot?.site ?? s.tabs.first?.site ?? ""
        let parts = [site.isEmpty ? nil : site, s.tabs.count > 1 ? "\(s.tabs.count) tabs" : nil].compactMap { $0 }
        return parts.isEmpty ? "See the page as it is now" : parts.joined(separator: " · ")
    }

    private func thumbnail(_ b: BrowserModel) -> some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image = b.picture {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "safari").font(.title3).foregroundStyle(.secondary)
            }
        }
        .frame(width: 88, height: 56)
        .clipShape(.rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(.separator), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

/// On a request for a code or a sign-in: the way to do it by hand instead, when Hermes's browser is open.
struct OpenBrowserButton: View {
    /// Called first, to put away the sheet this sits in.
    var before: () -> Void = {}
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.browser.status?.isOpen == true {
            Button("Open the browser and do it myself", systemImage: "safari") {
                before()
                app.browser.open(after: 0.45)
            }
            .font(.subheadline.weight(.semibold))
            .accessibilityHint("Shows the page Hermes has open so you can take control of it")
        }
    }
}
