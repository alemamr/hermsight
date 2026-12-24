import HermsightKit
import SwiftUI

/// The answer to one of Hermes's own commands.
struct CommandAnswer: View {
    let command: String
    let output: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(command).font(.subheadline.monospaced().weight(.semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if output == nil { ProgressView().controlSize(.small) }
            }
            if let output {
                Divider()
                MarkdownView(blocks: Markdown.parse(output)).font(.subheadline)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.07), in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.tint.opacity(0.25), lineWidth: 1) }
        .contextMenu {
            if let output { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = output } }
        }
    }
}

/// What was approved or denied, where it happened. A tap shows the command itself.
struct DecisionRow: View {
    let decision: Decision
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var symbol: String {
        decision.allowed ? "checkmark.circle.fill" : decision.ranOut ? "clock.badge.xmark" : "xmark.circle.fill"
    }
    private var color: Color { decision.allowed ? .green : decision.ranOut ? .orange : .red }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(still ? nil : .snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(decision.title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(decision.at, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(decision.words).font(.subheadline).foregroundStyle(.primary)
                            .lineLimit(open ? nil : 2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(open ? "Hides the command" : "Shows the command")
            if open, !decision.command.isEmpty {
                Text(decision.command)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemBackground), in: .rect(cornerRadius: 10))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
        .accessibilityIdentifier("chat.decision")
    }
}

/// Something that came from beside the conversation.
struct AsideCard: View {
    let title: String, text: String, symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            if let u = URL(string: text), ["https", "http"].contains(u.scheme?.lowercased() ?? "") {
                Link(text, destination: u).font(.subheadline).lineLimit(2)
            } else {
                MarkdownView(blocks: Markdown.parse(text))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text } }
    }
}

/// Hermes's own plan for the task, kept current as it works: each step with where it stands, and under them what
/// is happening right now. When the turn ends it folds into one line saying how it went.
struct TodoCard: View {
    let todos: [TodoItem]
    var intro: String? = nil
    var live: LiveStatus? = nil
    var running = true
    var details: () -> Void = {}
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let done = todos.filter(\.isDone).count
        if !running && !open {
            Button {
                withAnimation(.snappy) { open = true }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: done == todos.count ? "checkmark.circle.fill" : "list.bullet.circle")
                        .foregroundStyle(done == todos.count ? .green : .secondary)
                    Text(done == todos.count ? "All \(todos.count) steps done" : "\(done) of \(todos.count) steps done")
                        .font(.subheadline)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("plan.summary")
        } else {
            card(done)
        }
    }

    private func card(_ done: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let intro, !intro.isEmpty {
                Text(intro).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(todos) { t in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        mark(t).frame(width: 20)
                        Text(t.text)
                            .font(.subheadline.weight(t.isCurrent ? .semibold : .regular))
                            .foregroundStyle(t.isDone || t.isSkipped ? .secondary : .primary)
                            .strikethrough(t.isSkipped)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .opacity(t.isDone ? 0.7 : 1)
                    .transition(
                        .asymmetric(insertion: .push(from: .bottom).combined(with: .opacity), removal: .opacity)
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(
                        t.isDone ? "Done" : t.isCurrent ? "Under way" : t.isSkipped ? "Skipped" : "Not started")
                }
            }
            .animation(still ? nil : .snappy, value: todos)
            if running, let live {
                Button(action: details) {
                    HStack(spacing: 8) {
                        Text(live.text).font(.subheadline).lineLimit(1).contentTransition(.opacity)
                        Spacer(minLength: 8)
                        if let s = live.stepStartedAt ?? live.startedAt {
                            Text(timerInterval: s...Date.distantFuture, countsDown: false)
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows everything Hermes is doing")
            }
            if !running {
                Button("Fold away") { withAnimation(.snappy) { open = false } }.font(.footnote)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
        .accessibilityIdentifier("plan.card")
    }

    @ViewBuilder private func mark(_ t: TodoItem) -> some View {
        if t.isDone {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if t.isSkipped {
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        } else if t.isCurrent && running {
            ProgressView().controlSize(.small)
        } else if t.isCurrent {
            Image(systemName: "circle.circle").foregroundStyle(.orange)
        } else {
            Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        }
    }
}

/// While Hermes works through a plan, how far along, at the top of the chat.
struct PlanBar: View {
    let live: LiveStatus

    var body: some View {
        if let line = live.planLine {
            VStack(alignment: .leading, spacing: 5) {
                Text(line).font(.footnote.weight(.medium)).lineLimit(1).contentTransition(.opacity)
                ProgressView(value: Double(live.planDone), total: Double(max(live.planTotal, 1)))
                    .tint(.accentColor)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.bar)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("plan.bar")
        }
    }
}

/// A helper Hermes started, as it works.
struct HelperRow: View {
    let agent: AgentRun

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            WorkGlyph(
                kind: agent.isActive && !agent.tool.isEmpty ? WorkKind(tool: agent.tool) : .helper,
                live: agent.isActive, failed: agent.state == .failed)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.goal).font(.subheadline.weight(.medium)).lineLimit(3)
                Text(status).font(.caption).foregroundStyle(agent.state == .failed ? .red : .secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if agent.isActive {
                if let s = agent.startedAt {
                    Text(timerInterval: s...Date.distantFuture, countsDown: false)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            } else {
                Image(
                    systemName: agent.state == .done
                        ? "checkmark.circle.fill" : agent.state == .stopped ? "stop.circle.fill" : "xmark.circle.fill"
                )
                .foregroundStyle(agent.state == .done ? .green : agent.state == .stopped ? .secondary : .red)
                .accessibilityLabel(agent.state == .done ? "Done" : agent.state == .stopped ? "Stopped" : "Failed")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        switch agent.state {
        case .waiting: "Waiting to start"
        case .running:
            [
                agent.tool.isEmpty
                    ? (agent.thought.isEmpty ? "Thinking" : agent.thought) : WorkKind(tool: agent.tool).now,
                agent.steps > 0 ? "step \(agent.steps)" : "",
            ]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        case .done:
            agent.summary.isEmpty
                ? "Done" + (agent.seconds.map { " in \(Elapsed.text($0))" } ?? "") : agent.summary
        case .failed: agent.summary.isEmpty ? "Didn’t work" : agent.summary
        case .stopped: "Stopped"
        }
    }
}

/// The helpers at work, in the conversation that started them.
struct HelpersCard: View {
    let agents: [AgentRun]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                Label(
                    agents.count == 1 ? "1 helper" : "\(agents.count) helpers", systemImage: "person.2.fill"
                )
                .font(.subheadline.weight(.semibold))
                ForEach(agents.prefix(4)) { HelperRow(agent: $0) }
                if agents.count > 4 {
                    Text("and \(agents.count - 4) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(Pressable())
        .accessibilityHint("Shows what each one is doing")
    }
}

/// Hermes is clicking and typing on the Mac's own screen. There is no browser of its own to watch or take over, so
/// none is offered; it says how to stop it instead.
struct ScreenNote: View {
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hermes is using your Mac’s screen").font(.subheadline.weight(.semibold))
                Text(
                    "It clicks and types in your apps itself, so there’s nothing to take over from here. Tap Stop to end it."
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "cursorarrow.rays").foregroundStyle(.purple)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("screen.note")
    }
}
