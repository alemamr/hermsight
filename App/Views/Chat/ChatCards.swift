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

struct TodoCard: View {
    let todos: [TodoItem]

    var body: some View {
        let done = todos.filter { $0.status == "completed" }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Plan", systemImage: "checklist").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(done) of \(todos.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            ProgressView(value: Double(done), total: Double(max(todos.count, 1))).tint(.green).accessibilityHidden(true)
            ForEach(todos) { t in
                let finished = t.status == "completed"
                let active = t.status == "in_progress"
                Label {
                    Text(t.text)
                        .strikethrough(finished)
                        .foregroundStyle(finished ? .secondary : .primary)
                        .fontWeight(active ? .semibold : .regular)
                } icon: {
                    Image(systemName: finished ? "checkmark.circle.fill" : active ? "circle.dotted" : "circle")
                        .foregroundStyle(
                            finished ? AnyShapeStyle(.green) : active ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)
                        )
                        .symbolEffect(.rotate, options: .repeating, isActive: active)
                }
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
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
