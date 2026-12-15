import HermsightKit
import SwiftUI

/// Everything Hermes is doing in this chat, and everything it has left running.
struct ActivitySheet: View {
    let store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var helper: AgentRun?

    private var t: Transcript { store.transcript }

    var body: some View {
        NavigationStack {
            List {
                now
                if !t.todos.isEmpty {
                    Section { TodoCard(todos: t.todos).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                helpers
                processes
                files
                sites
                room
                if !t.standing.isEmpty {
                    Section("Standing orders") {
                        ForEach(t.standing, id: \.self) { Label($0, systemImage: "target").font(.subheadline) }
                    }
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await store.readActivity() }
            .task {
                while !Task.isCancelled {
                    await store.readActivity()
                    try? await Task.sleep(for: .seconds(4))
                }
            }
            .sheet(item: $helper) { HelperSheet(agent: $0, store: store) }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
    }

    private var now: some View {
        Section {
            if let l = t.live {
                HStack(spacing: 14) {
                    WorkGlyph(kind: l.kind ?? .memory, live: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.text).font(.headline).lineLimit(3)
                        HStack(spacing: 8) {
                            if let s = l.startedAt {
                                Text(timerInterval: s...Date.distantFuture, countsDown: false).monospacedDigit()
                                    .fixedSize()
                            }
                            if l.steps > 0 { Text("Step \(l.steps)") }
                            if let n = t.tokensPerSecond { Text("\(n.rounded().clampedInt) tokens/s") }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Button("Stop", systemImage: "stop.fill", role: .destructive) {
                    Haptics.tap()
                    Task { await store.stop() }
                }
            } else {
                Label("Hermes is idle in this chat", systemImage: "moon.zzz").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var helpers: some View {
        if !t.agents.isEmpty {
            Section("Helpers") {
                ForEach(t.agents) { a in
                    Button {
                        helper = a
                    } label: {
                        HelperRow(agent: a)
                    }
                    .tint(.primary)
                    .swipeActions {
                        if a.isActive {
                            Button("Stop", systemImage: "stop.fill", role: .destructive) {
                                Task { await store.stopHelper(a) }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var processes: some View {
        let p = store.processes
        if !p.isEmpty {
            Section("Left running on your computer") {
                ForEach(p) { x in
                    HStack(alignment: .top, spacing: 12) {
                        WorkGlyph(kind: .terminal, live: x.running, failed: !x.running && (x.exitCode ?? 0) != 0)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(x.command).font(.footnote.monospaced()).lineLimit(2)
                            if let l = x.output.split(whereSeparator: \.isNewline).last {
                                Text(l).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(x.running ? "Running" : "Finished")
                                .font(.caption)
                                .foregroundStyle(x.running ? .green : .secondary)
                        }
                        Spacer(minLength: 4)
                        if x.running {
                            Button("Stop", systemImage: "stop.circle") { Task { await store.stopProcess(x) } }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.red)
                                .frame(width: 44, height: 44)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var files: some View {
        let edits = t.items.compactMap { i -> ToolRun? in
            if case .tool(let r) = i.content, r.kind == .edit, r.state == .done, !r.detail.isEmpty { return r }
            return nil
        }
        if !edits.isEmpty {
            Section("Files changed") {
                ForEach(Array(edits.suffix(30).reversed().enumerated()), id: \.offset) { _, r in FileChange(run: r) }
            }
        }
    }

    @ViewBuilder private var sites: some View {
        let all = t.items.compactMap { i -> String? in
            if case .tool(let r) = i.content, r.kind == .browser || r.kind == .page, r.detail.contains(".") {
                return r.detail
            }
            return nil
        }
        let unique = Array(Set(all)).sorted()
        if !unique.isEmpty {
            Section("Sites visited") {
                ForEach(unique, id: \.self) { Label($0, systemImage: "globe").font(.subheadline).lineLimit(1) }
            }
        }
    }

    @ViewBuilder private var room: some View {
        if let c = store.context {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Room used in this chat") {
                        Text(c.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    ProgressView(value: c.fraction).tint(c.fraction > 0.85 ? .red : c.fraction > 0.6 ? .orange : .green)
                }
                ForEach(c.parts.sorted { $0.tokens > $1.tokens }.prefix(5)) { p in
                    LabeledContent(p.label, value: p.tokens.formatted(.number.notation(.compactName)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button("Make room", systemImage: "rectangle.compress.vertical") {
                    Task { await store.compress("") }
                }
                .disabled(t.isRunning)
            } footer: {
                Text("Summarizes earlier messages so the chat can go on for longer.")
            }
        }
    }
}

private struct FileChange: View {
    let run: ToolRun
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            HStack {
                Label(run.detail, systemImage: "doc.text").lineLimit(1)
                Spacer()
                let c = run.changed
                if c.added > 0 { Text("+\(c.added)").foregroundStyle(.green) }
                if c.removed > 0 { Text("−\(c.removed)").foregroundStyle(.red) }
            }
            .font(.subheadline.monospacedDigit())
        }
        .tint(.primary)
        .sheet(isPresented: $showing) { StepDetail(run: run) }
    }
}

/// What one helper is saying, live.
private struct HelperSheet: View {
    let agent: AgentRun
    let store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private var current: AgentRun { store.transcript.agents.first { $0.id == agent.id } ?? agent }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HelperRow(agent: current)
                    if !current.summary.isEmpty { MarkdownView(blocks: Markdown.parse(current.summary)) }
                    if !current.files.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Files written").font(.subheadline.weight(.semibold))
                            ForEach(current.files, id: \.self) { Label($0, systemImage: "doc.text").font(.footnote) }
                        }
                    }
                    if !text.isEmpty { CodeBlock(language: "What it’s doing", code: String(text.suffix(8000))) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .navigationTitle("Helper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if current.isActive {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Stop", role: .destructive) { Task { await store.stopHelper(agent) } }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                while !Task.isCancelled {
                    if let t = await store.tail(agent) { text = t }
                    if !current.isActive { return }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemBackground))
    }
}
