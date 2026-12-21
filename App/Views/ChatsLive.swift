import HermsightKit
import SwiftUI

/// What Hermes is doing right now, and what it needs, at the top of the list.
struct LiveSection: View {
    @Environment(AppModel.self) private var app
    @Environment(ChatsModel.self) private var chats
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let waiting = app.waitingStores
        let working = chats.rows.filter { r in
            r.isActive && !waiting.contains { $0.sessionID == r.id || $0.id == r.id }
        }
        if !waiting.isEmpty || !working.isEmpty {
            Section {
                ForEach(waiting) { s in NeedsYouCard(store: s) }
                ForEach(working) { r in LiveCard(row: r, store: app.openStore(r.id)) }
            } header: {
                Text("Right now").font(.subheadline.weight(.semibold)).textCase(nil)
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowBackground(Color.clear)
            .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
    }
}

private struct LiveCard: View {
    let row: SessionRow
    let store: ChatStore?
    @Environment(AppModel.self) private var app
    @Environment(ChatsModel.self) private var chats

    var body: some View {
        let t = store?.transcript
        let live = t?.live
        Button {
            app.openChat(row.id)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    let state = chats.state(row)
                    if state.isWorking {
                        WorkGlyph(kind: live?.kind ?? .memory, live: true)
                    } else {
                        Image(systemName: state == .checking ? "ellipsis.circle" : "pause.circle")
                            .font(.title2).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.headline).lineLimit(1)
                        Text(state.text ?? "Checking…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 4)
                    if let s = live?.stepStartedAt ?? live?.startedAt, state.isWorking {
                        Text(timerInterval: s...Date.distantFuture, countsDown: false)
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
                if let steps = t?.steps, !steps.isEmpty { StepDots(steps: steps) }
                if let l = live, l.planTotal > 0 {
                    ProgressView(value: Double(l.planDone), total: Double(l.planTotal)) {
                        Text(l.planLine ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tint(.green)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 22)
                    .fill(Color(.secondarySystemBackground))
                    .overlay { RoundedRectangle(cornerRadius: 22).fill(.tint.opacity(0.07)) }
                    .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.tint.opacity(0.28), lineWidth: 1) }
            }
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(Pressable())
        .accessibilityElement(children: .combine)
        .swipeActions {
            if let store {
                Button("Stop", systemImage: "stop.fill", role: .destructive) { Task { await store.stop() } }
            }
        }
        .animation(.snappy(duration: 0.3), value: live)
    }
}

/// The path so far, one colored dot per step.
private struct StepDots: View {
    let steps: [ToolRun]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(steps.suffix(14).enumerated()), id: \.offset) { n, s in
                let color = s.state == .failed ? Color.red : Color(board: s.kind.tint)
                Capsule()
                    .fill(color.opacity(s.state == .running ? 1 : 0.55))
                    .frame(width: s.state == .running ? 22 : 10, height: 6)
            }
            Spacer(minLength: 0)
            Text("Step \(steps.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityHidden(true)
    }
}

/// A question or a command waiting for an answer, answerable without opening the chat.
private struct NeedsYouCard: View {
    let store: ChatStore
    @Environment(AppModel.self) private var app
    @State private var busy = false

    var body: some View {
        if let p = store.transcript.prompts.first {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    app.openChat(store.id)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "hand.raised.fill")
                            .font(.body)
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.orange, in: .circle)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.title).font(.headline).lineLimit(1)
                            Text(summary(p))
                                .font(command(p) ? .footnote.monospaced() : .subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                HStack(spacing: 10) {
                    if case .approval = p.kind {
                        Button("Deny") { answer(p, "deny") }.buttonStyle(.bordered).tint(.red)
                        Button {
                            answer(p, "once")
                        } label: {
                            Text("Allow once").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            app.openChat(store.id)
                        } label: {
                            Text("Answer").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .buttonBorderShape(.capsule)
                .disabled(busy)
            }
            .padding(16)
            .background(Color.orange.opacity(0.1), in: .rect(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.orange.opacity(0.35), lineWidth: 1) }
        }
    }

    private func answer(_ p: PendingPrompt, _ choice: String) {
        busy = true
        Haptics.tap()
        Task {
            await store.answer(p, choice: choice)
            busy = false
        }
    }

    private func command(_ p: PendingPrompt) -> Bool {
        if case .approval(let c, let reason, _) = p.kind {
            return reason.isEmpty && CommandExplainer.summary(c).isEmpty
        }
        return false
    }

    private func summary(_ p: PendingPrompt) -> String {
        switch p.kind {
        case .approval: p.plainWords ?? ""
        case .questions(let q): q.first?.text ?? "Hermes has a question"
        case .secret: "Hermes needs a password"
        }
    }
}

/// Always within reach of a thumb: say what you want, and it starts.
struct AskBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 4) {
            Button {
                app.newChat()
            } label: {
                HStack(spacing: 10) {
                    AppMark(points: 24)
                    Text("Ask Hermes to do something").foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .frame(minHeight: 52)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New chat")
            Button("Playbooks", systemImage: "bolt.fill") { app.router.playbooks = true }
                .buttonStyle(IconTap(height: 52))
        }
        .padding(.trailing, 8)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// Before the first chat: what this is for, in four taps.
struct FirstChat: View {
    @Environment(AppModel.self) private var app
    @State private var store: ChatStore?

    var body: some View {
        ScrollView {
            if let store { NewChatHero(store: store) { app.openChat(store.id) } }
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .onAppear { if store == nil { store = app.newChat(open: false) } }
    }
}
