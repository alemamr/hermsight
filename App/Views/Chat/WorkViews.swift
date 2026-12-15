import HermsightKit
import SwiftUI

/// The colored badge that says at a glance what kind of work something is.
struct WorkGlyph: View {
    let kind: WorkKind
    var live = false
    var failed = false
    @ScaledMetric(relativeTo: .footnote) private var size = 28.0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let color = failed ? Color.red : Color(board: kind.tint)
        Image(systemName: failed ? "exclamationmark" : kind.symbol)
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(color)
            .symbolEffect(.pulse, options: .repeating, isActive: live && !still)
            .frame(width: size, height: size)
            .background(color.opacity(0.16), in: .circle)
            .overlay { if live { Circle().strokeBorder(color.opacity(0.5), lineWidth: 1.5) } }
            .accessibilityHidden(true)
    }
}

/// Steps and thoughts between two messages. Open and moving while Hermes works; one quiet line when it's done.
struct WorkRow: View {
    let items: [ChatItem]
    let live: Bool
    /// Part of the turn being watched or just watched. Those stay open; older ones fold to one line.
    var recent = false
    let store: ChatStore
    @State private var open: Bool?
    @AppStorage(Prefs.toolDetails) private var alwaysOpen = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var runs: [ToolRun] {
        items.compactMap {
            if case .tool(let r) = $0.content { return r }
            return nil
        }
    }

    var body: some View {
        let isOpen = open ?? (live || recent || alwaysOpen)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(still ? nil : .snappy(duration: 0.28)) { open = !isOpen }
                Haptics.tap()
            } label: {
                summary(isOpen)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Hides the steps" : "Shows the steps")
            if isOpen {
                WorkTimeline(items: shown, hidden: hidden, live: live, store: store) {
                    withAnimation { showAll = true }
                }
                .padding(.top, 4)
                .transition(still ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
        .overlay {
            if live { RoundedRectangle(cornerRadius: 20).strokeBorder(.tint.opacity(0.35), lineWidth: 1) }
        }
        .animation(still ? nil : .snappy(duration: 0.3), value: items.count)
    }

    @State private var showAll = false
    /// Every step shows. Only a very long run keeps its beginning a tap away, so the list stays quick.
    private var hidden: Int { showAll ? 0 : max(0, items.count - 80) }
    private var shown: [ChatItem] { Array(items.suffix(items.count - hidden)) }

    private func summary(_ isOpen: Bool) -> some View {
        let runs = runs
        let failed = runs.filter { $0.state == .failed }.count
        return HStack(spacing: 10) {
            GlyphStack(kinds: kinds(runs), thinking: runs.isEmpty)
            VStack(alignment: .leading, spacing: 1) {
                Text(title(runs, open: isOpen))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .contentTransition(.opacity)
                if let d = detail(runs, failed) {
                    Text(d).font(.caption).foregroundStyle(failed > 0 ? .orange : .secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isOpen ? 0 : -90))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func kinds(_ r: [ToolRun]) -> [WorkKind] {
        var seen: [WorkKind] = []
        for x in r where !seen.contains(x.kind) { seen.append(x.kind) }
        return Array(seen.suffix(4))
    }

    /// Folded, the line says what happened. Open, the steps under it say that, so it only counts them.
    private func title(_ r: [ToolRun], open: Bool) -> String {
        if open {
            if live { return r.isEmpty ? "Thinking" : "Working" }
            if !r.isEmpty { return r.count == 1 ? "1 step" : "\(r.count) steps" }
        }
        if live { return r.last { $0.state == .running }?.headline ?? "Thinking" }
        if r.isEmpty { return "Thought about it" }
        if r.count == 1 { return r[0].headline }
        let k = kinds(r)
        if k.count == 1 { return k[0].past + (r.count > 1 ? " \(r.count) times" : "") }
        return "\(r.count) steps"
    }

    private func detail(_ r: [ToolRun], _ failed: Int) -> String? {
        var d: [String] = []
        let seconds = r.compactMap(\.seconds).reduce(0, +)
        if r.count > 1, live { d.append("Step \(r.count)") }
        if !live, seconds >= 1 { d.append(Elapsed.text(seconds)) }
        let thoughts = items.count - r.count
        if !live, thoughts > 0, !r.isEmpty { d.append(thoughts == 1 ? "1 thought" : "\(thoughts) thoughts") }
        let files = Set(r.filter { $0.kind == .edit && $0.state == .done }.map(\.detail)).count
        if files > 0 { d.append(files == 1 ? "1 file changed" : "\(files) files changed") }
        if failed > 0 { d.append(failed == 1 ? "1 didn’t work" : "\(failed) didn’t work") }
        return d.isEmpty ? nil : d.joined(separator: " · ")
    }
}

/// Overlapping badges, newest in front.
private struct GlyphStack: View {
    let kinds: [WorkKind]
    let thinking: Bool

    var body: some View {
        HStack(spacing: -9) {
            if thinking {
                WorkGlyph(kind: .memory)
            } else {
                ForEach(kinds, id: \.self) { k in
                    WorkGlyph(kind: k).background(Color(.secondarySystemBackground), in: .circle)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

enum Elapsed {
    static func text(_ s: Double) -> String {
        let n = max(0, s).rounded().clampedInt
        return n < 60 ? "\(n)s" : n < 3600 ? "\(n / 60)m \(n % 60)s" : "\(n / 3600)h \(n % 3600 / 60)m"
    }

    /// The same length of time, as VoiceOver should say it.
    static func spoken(_ s: Double) -> String {
        if s < 1 { return "\(max(0, s * 1000).rounded().clampedInt) milliseconds" }
        return Duration.seconds(s.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

private struct WorkTimeline: View {
    let items: [ChatItem]
    let hidden: Int
    let live: Bool
    let store: ChatStore
    let showAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hidden > 0 {
                Button(action: showAll) {
                    Text(hidden == 1 ? "Show 1 earlier step" : "Show \(hidden) earlier steps")
                        .font(.footnote.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
            }
            ForEach(items) { i in
                switch i.content {
                case .tool(let r): StepRow(run: r, last: i.id == items.last?.id)
                case .thought(let t, let streaming): ThoughtRow(text: t, streaming: streaming && live)
                default: EmptyView()
                }
            }
        }
    }
}

private struct StepRow: View {
    let run: ToolRun
    let last: Bool
    @State private var showing = false
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            showing = true
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 0) {
                    WorkGlyph(kind: run.kind, live: run.state == .running, failed: run.state == .failed)
                    if !last { Rectangle().fill(.quaternary).frame(width: 2).frame(maxHeight: .infinity) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(run.headline)
                            .font(run.kind == .terminal ? .footnote.monospaced() : .footnote)
                            .fontWeight(.medium)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        if let s = run.seconds, run.state != .running {
                            Text(Timing.short(s)).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                                .accessibilityLabel(Elapsed.spoken(s))
                        }
                    }
                    extras
                }
                .padding(.top, 5)
                .padding(.bottom, last ? 4 : 14)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows what happened")
        .sheet(isPresented: $showing) { StepDetail(run: run) }
        if let p = run.imagePath { RemoteImage(path: p).padding(.leading, 40).padding(.bottom, 10) }
    }

    @ViewBuilder private var extras: some View {
        if let p = run.progress, run.state == .running {
            ProgressView(value: p).tint(Color(board: run.kind.tint))
        }
        if !run.note.isEmpty, run.state == .running {
            Text(run.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        if let r = run.risk {
            Label("Looks unsafe: \(r)", systemImage: "exclamationmark.shield.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
        let c = run.changed
        if c.added + c.removed > 0 {
            HStack(spacing: 8) {
                if c.added > 0 { Text("+\(c.added)").foregroundStyle(.green) }
                if c.removed > 0 { Text("−\(c.removed)").foregroundStyle(.red) }
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .accessibilityLabel("\(c.added) lines added, \(c.removed) removed")
        } else if run.kind == .terminal || run.kind == .code, run.state != .running, let l = preview {
            Text(l)
                .font(.caption.monospaced())
                .foregroundStyle(run.state == .failed ? .red : .secondary)
                .lineLimit(2)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
        } else if run.state == .failed {
            Text("This step didn’t work. Hermes may try another way.").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The last thing the command printed.
    private var preview: String? {
        var text = run.output
        if text.hasPrefix("{"), let v = try? JSONValue.parse(text) {
            let error = v["error"].string ?? ""
            text = error.isEmpty ? v["output"].string ?? v["stdout"].string ?? "" : error
        }
        return text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(160)) }
    }
}

/// One step in full.
struct StepDetail: View {
    let run: ToolRun
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        WorkGlyph(kind: run.kind, live: run.state == .running, failed: run.state == .failed)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(run.state == .failed ? "Didn’t work" : run.state == .running ? "Working" : "Done")
                                .font(.headline)
                            Text(
                                [
                                    run.name.replacingOccurrences(of: "_", with: " "),
                                    run.seconds.map(Timing.short) ?? "",
                                ]
                                .filter { !$0.isEmpty }
                                .joined(separator: " · ")
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                    }
                    if let r = run.risk {
                        Label(r, systemImage: "exclamationmark.shield.fill").foregroundStyle(.orange)
                    }
                    if !run.detail.isEmpty {
                        CodeBlock(language: run.kind == .terminal ? "Command" : "About", code: run.detail)
                    }
                    if let p = run.imagePath { RemoteImage(path: p) }
                    if let d = run.diff, !d.isEmpty { DiffBlock(diff: d) }
                    if !output.isEmpty { CodeBlock(language: "Result", code: output) }
                }
                .padding()
            }
            .navigationTitle(run.kind.past)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemBackground))
    }

    /// Tools answer in JSON; people read text.
    private var output: String {
        guard run.output.hasPrefix("{"), let v = try? JSONValue.parse(run.output) else { return run.output }
        for k in ["output", "content", "stdout", "text", "summary"] {
            if let s = v[k].string, !s.isEmpty {
                let e = v["error"].string ?? ""
                return e.isEmpty ? s : s + "\n\n" + e
            }
        }
        if let e = v["error"].string, !e.isEmpty { return e }
        return String(decoding: v.data(pretty: true), as: UTF8.self)
    }
}

struct DiffBlock: View {
    let diff: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Changes").font(.caption).foregroundStyle(.secondary).padding(12)
            Divider()
            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        Text(l.isEmpty ? " " : l)
                            .font(.caption.monospaced())
                            .foregroundStyle(
                                l.hasPrefix("@@") ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                l.hasPrefix("+")
                                    ? Color.green.opacity(0.16) : l.hasPrefix("-") ? .red.opacity(0.16) : .clear
                            )
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
    }

    private var lines: [String] {
        diff.split(separator: "\n", omittingEmptySubsequences: false).prefix(600).map(String.init)
    }
}

private struct ThoughtRow: View {
    let text: String
    let streaming: Bool
    @State private var open = false

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.22)) { open.toggle() }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                WorkGlyph(kind: .memory, live: streaming)
                Text("\(Text("Thought").fontWeight(.semibold).foregroundStyle(.primary))  \(Text(verbatim: open ? text : line).italic())")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(open ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 5)
                    .padding(.bottom, 12)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Thought: \(text.prefix(300))")
        .accessibilityHint(open ? "Shows less" : "Shows all of it")
    }

    /// While it streams, what is being thought now; afterwards, where it began.
    private var line: String {
        if streaming { return String(text.suffix(140)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A picture on the person's own computer, fetched through Hermes.
struct RemoteImage: View {
    let path: String
    @Environment(AppModel.self) private var app
    @State private var image: UIImage?
    @State private var failed = false
    @State private var full = false

    var body: some View {
        Group {
            if let image {
                Button {
                    full = true
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 280)
                        .clipShape(.rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Picture")
                .sheet(isPresented: $full) { PictureView(image: image) }
            } else if failed {
                Label("The picture couldn’t be loaded", systemImage: "photo.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.tertiarySystemFill))
                    .frame(height: 140)
                    .overlay { ProgressView() }
            }
        }
        .task(id: path) {
            if image != nil { return }
            if let d = try? await app.api?.media(path), let i = await Images.display(d) {
                image = i
            } else {
                failed = true
            }
        }
    }
}

private struct PictureView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .containerRelativeFrame([.horizontal, .vertical])
                    .scaleEffect(max(1, zoom * pinch))
                    .gesture(
                        MagnifyGesture()
                            .updating($pinch) { v, s, _ in s = v.magnification }
                            .onEnded { zoom = min(5, max(1, zoom * $0.magnification)) }
                    )
                    .onTapGesture(count: 2) { withAnimation(.snappy) { zoom = zoom > 1 ? 1 : 2.5 } }
            }
            .scrollIndicators(.hidden)
            .background(.black)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Picture"))
                }
            }
        }
    }
}

/// Pinned above the message box while Hermes works: what it's doing, for how long, and a way to stop it.
struct NowBar: View {
    let store: ChatStore
    let details: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if store.transcript.isRunning, let l = store.transcript.live {
            HStack(spacing: 10) {
                Button(action: details) {
                    HStack(spacing: 10) {
                        WorkGlyph(kind: l.kind ?? .memory, live: true)
                            .id(l.kind)
                            .transition(still ? .opacity : .scale.combined(with: .opacity))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.text)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .contentTransition(.opacity)
                            HStack(spacing: 6) {
                                if let s = l.startedAt {
                                    Text(timerInterval: s...Date.distantFuture, countsDown: false)
                                        .monospacedDigit()
                                        .fixedSize()
                                }
                                if !size.isAccessibilitySize {
                                    if l.steps > 0 { Text("Step \(l.steps)") }
                                    if l.planTotal > 0 { Text("\(l.planDone) of \(l.planTotal) done") }
                                    if l.helpers > 0 {
                                        Label("\(l.helpers)", systemImage: "person.2.fill").labelIconToTitleSpacing(3)
                                    }
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Shows everything Hermes is doing")
                Button("Stop", systemImage: "stop.fill") {
                    Haptics.tap()
                    Task { await store.stop() }
                }
                .font(.subheadline)
                .buttonStyle(IconTap(style: AnyShapeStyle(.red)))
                .background(.red.opacity(0.14), in: .circle)
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .padding(.horizontal, 10)
            .readable()
            .animation(still ? nil : .snappy(duration: 0.25), value: l.text)
            .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }
}
