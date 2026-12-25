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

/// What Hermes did between two messages, one quiet line each: a thought, a file it read, a command it ran. Everything
/// shows while it works and for the turn just watched. Older turns fold to a single line.
struct WorkRow: View {
    let items: [ChatItem]
    let live: Bool
    /// Part of the turn being watched or just watched.
    var recent = false
    let store: ChatStore
    @State private var open: Bool?
    @State private var showAll = false
    @AppStorage(Prefs.toolDetails) private var alwaysOpen = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var foldable: Bool { !live && !recent && !alwaysOpen }

    var body: some View {
        let lines = WorkLine.lines(items)
        let isOpen = open ?? !foldable
        // Every line shows. Only a very long run keeps its beginning a tap away, so the list stays quick.
        let hidden = showAll ? 0 : max(0, lines.count - 80)
        VStack(alignment: .leading, spacing: 0) {
            if foldable || open != nil {
                Button {
                    withAnimation(still ? nil : .snappy(duration: 0.25)) { open = !isOpen }
                    Haptics.tap()
                } label: {
                    summary(isOpen)
                }
                .buttonStyle(.plain)
                .accessibilityHint(isOpen ? "Hides the steps" : "Shows the steps")
            }
            if isOpen {
                if hidden > 0 {
                    Button(hidden == 1 ? "Show 1 earlier step" : "Show \(hidden) earlier steps") {
                        withAnimation { showAll = true }
                    }
                    .font(.footnote.weight(.medium))
                    .frame(minHeight: 44)
                }
                ForEach(lines.suffix(lines.count - hidden)) { line in
                    switch line {
                    case .thought(_, let text, let streaming):
                        ThoughtLine(
                            text: text, streaming: streaming && live,
                            since: streaming && live ? store.transcript.phaseAt : nil)
                    case .step(_, let run, let started): StepLine(run: run, started: started)
                    case .commands(_, let runs, let started): CommandsLine(runs: runs, started: started)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? nil : .snappy(duration: 0.25), value: items.count)
    }

    private var runs: [ToolRun] {
        items.compactMap {
            if case .tool(let r) = $0.content { return r }
            return nil
        }
    }

    /// The single line an older turn folds to: how much was done, and how it went.
    private func summary(_ isOpen: Bool) -> some View {
        let r = runs
        var parts: [String] = []
        if !r.isEmpty { parts.append(r.count == 1 ? "1 step" : "\(r.count) steps") }
        let thoughts = items.count - r.count
        if thoughts > 0 { parts.append(thoughts == 1 ? "1 thought" : "\(thoughts) thoughts") }
        let seconds = r.compactMap(\.seconds).reduce(0, +)
        if seconds >= 1 { parts.append(Elapsed.text(seconds)) }
        let files = Set(r.filter { $0.kind == .edit && $0.state == .done }.map(\.detail)).count
        if files > 0 { parts.append(files == 1 ? "1 file changed" : "\(files) files changed") }
        let failed = r.filter { $0.state == .failed }.count
        if failed > 0 { parts.append(failed == 1 ? "1 didn’t work" : "\(failed) didn’t work") }
        return WorkLineLabel(symbol: "list.bullet", text: parts.joined(separator: " · ")) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The shape every line shares: a small sign, what happened in a few words, and anything that belongs at the end.
struct WorkLineLabel<Trailing: View>: View {
    let symbol: String
    let text: String
    var state: ToolRun.State = .done
    var mono = false
    @ViewBuilder var trailing: Trailing
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: state == .failed ? "exclamationmark.triangle.fill" : symbol)
                .font(.footnote)
                .foregroundStyle(
                    state == .failed
                        ? AnyShapeStyle(.red) : state == .running ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
                )
                .symbolEffect(.pulse, options: .repeating, isActive: state == .running && !still)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .font(mono ? .footnote.monospaced() : .subheadline)
                .foregroundStyle(state == .running ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 34)
        .contentShape(.rect)
    }
}

/// How long a line took, or a clock while it is still going.
private struct LineTime: View {
    let seconds: Double?
    let started: Date?
    let running: Bool

    var body: some View {
        if running, let started {
            Text(timerInterval: started...Date.distantFuture, countsDown: false)
                .font(.caption).monospacedDigit().foregroundStyle(.tint).fixedSize()
        } else if !running, let seconds {
            Text(Timing.short(seconds))
                .font(.caption).monospacedDigit().foregroundStyle(.tertiary).fixedSize()
                .accessibilityLabel(Elapsed.spoken(seconds))
        }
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

/// One thing Hermes did. Tapping it shows the whole of it.
private struct StepLine: View {
    let run: ToolRun
    let started: Date?
    var command = false
    @State private var showing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                showing = true
            } label: {
                WorkLineLabel(
                    symbol: run.kind.symbol, text: command ? run.detail : run.headline, state: run.state, mono: command
                ) {
                    let c = run.changed
                    if c.added + c.removed > 0 {
                        HStack(spacing: 6) {
                            if c.added > 0 { Text("+\(c.added)").foregroundStyle(.green) }
                            if c.removed > 0 { Text("−\(c.removed)").foregroundStyle(.red) }
                        }
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .accessibilityLabel("\(c.added) lines added, \(c.removed) removed")
                    }
                    LineTime(seconds: run.seconds, started: started, running: run.state == .running)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows what happened")
            .sheet(isPresented: $showing) { StepDetail(run: run) }
            if run.state == .running {
                if let p = run.progress { ProgressView(value: p).padding(.leading, 30) }
                if !run.note.isEmpty {
                    Text(run.note).font(.caption).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 30)
                }
            }
            if let r = run.risk {
                Label("Looks unsafe: \(r)", systemImage: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.leading, 30)
            }
            if let p = run.imagePath { RemoteImage(path: p).padding(.leading, 30).padding(.vertical, 6) }
        }
    }
}

/// Commands run one after another, as one line. Tapping it lists each of them.
private struct CommandsLine: View {
    let runs: [ToolRun]
    let started: Date?
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let state = WorkLine.state(runs)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(still ? nil : .snappy(duration: 0.22)) { open.toggle() }
            } label: {
                WorkLineLabel(symbol: "terminal", text: WorkLine.title(runs), state: state) {
                    LineTime(seconds: WorkLine.seconds(runs), started: started, running: state == .running)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(open ? "Hides the commands" : "Shows each command")
            if open {
                ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                    StepLine(run: r, started: started, command: true).padding(.leading, 30)
                }
            }
        }
    }
}

/// What Hermes is doing this moment, at the end of the list, with a clock that keeps running.
struct LiveLine: View {
    let status: LiveStatus
    let details: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Button(action: details) {
            HStack(spacing: 10) {
                Image(systemName: "ellipsis")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !still)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(status.text)
                    .font(.subheadline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .contentTransition(.opacity)
                Spacer(minLength: 8)
                // How long this step has taken, as Hermes's own window counts it, not the whole turn.
                if let s = status.stepStartedAt ?? status.startedAt {
                    Text(timerInterval: s...Date.distantFuture, countsDown: false)
                        .font(.caption).monospacedDigit().foregroundStyle(.tint).fixedSize()
                }
            }
            .frame(minHeight: 34)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows everything Hermes is doing")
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

/// Something the model thought. One line until it's tapped.
private struct ThoughtLine: View {
    let text: String
    let streaming: Bool
    /// When this thought began, while it is still going.
    var since: Date?
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Button {
            withAnimation(still ? nil : .snappy(duration: 0.22)) { open.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 10) {
                    Text(streaming ? "Thinking" : "Thought")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(streaming ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    if !open {
                        Text(verbatim: line)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(streaming ? .head : .tail)
                    }
                    Spacer(minLength: 8)
                    if let since {
                        Text(timerInterval: since...Date.distantFuture, countsDown: false)
                            .font(.caption).monospacedDigit().foregroundStyle(.tint).fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 34)
                if open {
                    Text(verbatim: text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 8)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Thought: \(text.prefix(300))")
        .accessibilityHint(open ? "Shows less" : "Shows all of it")
    }

    /// While it streams, what is being thought now; afterwards, where it began.
    private var line: String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return streaming ? String(flat.suffix(160)) : String(flat.prefix(240))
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
            if let d = try? await app.api?.picture(path), let i = await Images.display(d) {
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
