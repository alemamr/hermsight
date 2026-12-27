import HermsightKit
import SwiftUI

struct PromptCards: View {
    let store: ChatStore
    var body: some View {
        if let p = store.transcript.prompts.first {
            PromptCard(prompt: p, store: store).id(p.id)
                .padding(16)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .padding(.horizontal, 10)
        }
    }
}

private struct PromptCard: View {
    let prompt: PendingPrompt
    let store: ChatStore
    @State private var picks: [String: Set<String>] = [:]
    @State private var typed: [String: String] = [:]
    @State private var secret = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch prompt.kind {
            case .approval(let cmd, let reason, let choices):
                ApprovalWords(
                    command: cmd, reason: reason,
                    why: store.transcript.why(cmd))
                HStack {
                    Button("Deny", role: .destructive) { go { await store.answer(prompt, choice: "deny") } }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    Spacer()
                    if choices.contains("session") || choices.contains("always") {
                        Menu("More") {
                            // Both remember the kind of command Hermes flagged, not this one command, so each
                            // says what it lets through.
                            if choices.contains("session") {
                                Button {
                                    go { await store.answer(prompt, choice: "session") }
                                } label: {
                                    Text("Allow for this chat")
                                    Text(prompt.chatWords)
                                }
                            }
                            if choices.contains("always") {
                                Button {
                                    go { await store.answer(prompt, choice: "always") }
                                } label: {
                                    Text("Always allow this kind")
                                    Text(prompt.alwaysWords)
                                }
                            }
                        }
                    }
                    Button("Allow once") { go { await store.answer(prompt, choice: "once") } }
                        .buttonStyle(.borderedProminent)
                }
            case .questions(let qs):
                if qs.count == 1, let q = qs.first, !q.quickAnswers.isEmpty {
                    QuickQuestion(q: q, typed: $typed[q.id].or("")) { said in
                        go { await store.answer(prompt, answers: [q.id: .string(said)]) }
                    }
                } else {
                    QuestionsForm(qs: qs, picks: $picks, typed: $typed) {
                        go { await store.answer(prompt, answers: answers(qs)) }
                    }
                }
                if qs.contains(where: { BrowserHint.fits($0.text) }) { OpenBrowserButton() }
            case .secret(let text, let sudo):
                Label(sudo ? "Hermes needs your computer’s password" : "Hermes needs a secret", systemImage: "key.fill")
                    .font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                SecureField("Enter it here", text: $secret).textFieldStyle(.roundedBorder).textContentType(.password)
                HStack {
                    Button("Skip") { go { await store.answer(prompt, choice: "") } }.buttonStyle(.bordered)
                    Spacer()
                    Button("Send to your computer") {
                        let s = secret
                        secret = ""
                        go { await store.answer(prompt, choice: s) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(secret.isEmpty)
                }
                if !sudo, BrowserHint.fits(text) { OpenBrowserButton() }
            }
        }
        .disabled(busy)
    }

    private func answers(_ qs: [PendingPrompt.Question]) -> [String: JSONValue] {
        let given = qs.map { q in
            let t = (typed[q.id] ?? "").trimmingCharacters(in: .whitespaces)
            return (q.id, JSONValue.string(t.isEmpty ? (picks[q.id] ?? []).sorted().joined(separator: ", ") : t))
        }
        // Nothing stops a server from sending two questions with one id.
        return Dictionary(given) { first, _ in first }
    }

    private func go(_ work: @escaping () async -> Void) {
        busy = true
        Haptics.tap()
        Task {
            await work()
            busy = false
        }
    }
}

/// A question with a few short answers, such as whether to place a call: one tap answers it. Typing something else is
/// still possible, and then the buttons make way for one that sends it.
private struct QuickQuestion: View {
    let q: PendingPrompt.Question
    @Binding var typed: String
    let send: (String) -> Void
    @ScaledMetric private var tallest = 220

    private var words: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(q.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
            if !q.details.isEmpty {
                ScrollView {
                    Text(q.details).font(.subheadline).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(maxHeight: tallest)
                .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Or type something else", text: $typed, axis: .vertical).textFieldStyle(.roundedBorder)
            if words.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons(q.quickAnswers.reversed()) }
                    VStack(spacing: 10) { buttons(q.quickAnswers) }
                }
            } else {
                Button("Send") { send(words) }.buttonStyle(StepButton(ready: true))
            }
        }
    }

    /// Side by side, the suggested one is at the right, where Allow is.
    private func buttons(_ all: [QuickAnswer]) -> some View {
        ForEach(all) { a in
            Button {
                send(a.value)
            } label: {
                Text(a.label).font(.body.weight(.semibold)).lineLimit(1).fixedSize()
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(a.isMain ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .background(
                        a.isMain ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.systemGray5)), in: .capsule
                    )
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
        }
    }
}

/// One question at a time, so six of them still fit above the keyboard and the last button is always in reach.
private struct QuestionsForm: View {
    let qs: [PendingPrompt.Question]
    @Binding var picks: [String: Set<String>]
    @Binding var typed: [String: String]
    let submit: () -> Void
    @State private var at = 0
    @State private var more = false
    @ScaledMetric private var tallest = 340
    @Environment(\.accessibilityReduceMotion) private var still

    private func answered(_ q: PendingPrompt.Question) -> Bool {
        !(picks[q.id] ?? []).isEmpty || !(typed[q.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        let i = min(at, qs.count - 1)
        let q = qs[i]
        VStack(alignment: .leading, spacing: 12) {
            if qs.count > 1 {
                HStack(spacing: 8) {
                    Text("Question \(i + 1) of \(qs.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ProgressView(value: Double(qs.filter(answered).count), total: Double(qs.count))
                        .accessibilityLabel("Answered")
                        .accessibilityValue("\(qs.filter(answered).count) of \(qs.count)")
                }
            }
            ScrollView {
                QuestionView(q: q, picks: $picks[q.id].or([]), typed: $typed[q.id].or(""))
                    .padding(.bottom, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentSize.height - g.contentOffset.y - g.containerSize.height > 6
            } action: { _, below in
                more = below
            }
            // Choices that continue below fade out, so the cut edge of the next one isn't taken for a line.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(more ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                }
            }
            .frame(maxHeight: tallest)
            .fixedSize(horizontal: false, vertical: true)
            .id(q.id)
            HStack(spacing: 10) {
                if i > 0 {
                    Button("Back") { move(to: i - 1) }
                        .buttonStyle(.bordered)
                }
                if i < qs.count - 1 {
                    Button("Next") { move(to: i + 1) }
                        .buttonStyle(StepButton(ready: answered(q)))
                        .disabled(!answered(q))
                        .accessibilityHint(answered(q) ? "" : "Choose or type an answer first")
                } else {
                    Button(qs.count > 1 ? "Send answers" : "Answer", action: submit)
                        .buttonStyle(StepButton(ready: qs.allSatisfy(answered)))
                        .disabled(!qs.allSatisfy(answered))
                        .accessibilityHint(qs.allSatisfy(answered) ? "" : "Answer every question first")
                }
            }
            .controlSize(.large)
        }
    }

    private func move(to n: Int) {
        Haptics.tap()
        withAnimation(still ? nil : .snappy(duration: 0.2)) { at = n }
    }
}

/// The button that moves a set of questions on. The system's own disabled look loses its shape on glass and reads as
/// stray gray words; this one is plainly a button that isn't ready yet.
private struct StepButton: ButtonStyle {
    let ready: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(ready ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(ready ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.systemGray5)), in: .capsule)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(.capsule)
    }
}

private struct QuestionView: View {
    let q: PendingPrompt.Question
    @Binding var picks: Set<String>
    @Binding var typed: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(q.text).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if q.multiSelect, !q.choices.isEmpty {
                Text("Choose any that apply").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(q.choices, id: \.self) { c in
                let on = picks.contains(c)
                Button {
                    if q.multiSelect {
                        if on { picks.remove(c) } else { picks.insert(c) }
                    } else {
                        picks = on ? [] : [c]
                    }
                    typed = ""
                } label: {
                    HStack {
                        Text(c)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Image(
                            systemName: q.multiSelect
                                ? (on ? "checkmark.square.fill" : "square") : (on ? "checkmark.circle.fill" : "circle")
                        )
                        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
            TextField(q.choices.isEmpty ? "Your answer" : "Or type your own", text: $typed, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .onChange(of: typed) { _, new in if !new.isEmpty { picks = [] } }
        }
    }
}

/// What Hermes is asking to do, in plain words first and as the exact command for anyone who wants to check.
private struct ApprovalWords: View {
    let command: String, reason: String
    /// What it is for, in Hermes's own words, when it said.
    let why: String?
    @State private var showing = false

    var body: some View {
        let steps = CommandExplainer.explain(command)
        let risk = steps.map(\.risk).max() ?? .changes
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(
                    risk == .removes ? "Hermes wants to do something that can’t be undone" : "Hermes wants to run this")
            } icon: {
                Image(systemName: "hand.raised.fill").foregroundStyle(risk == .removes ? .red : .orange)
            }
            .font(.headline)
            if let why {
                Text(why).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if steps.isEmpty {
                if !reason.isEmpty {
                    Text(CommandExplainer.askedBecause(reason)).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                code
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(steps.prefix(6), id: \.self) { s in
                        Label {
                            Text(s.text).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: s.risk == .removes ? "trash.fill" : s.risk == .changes ? "pencil" : "eye")
                                .foregroundStyle(s.risk == .removes ? .red : s.risk == .changes ? .orange : .secondary)
                        }
                        .font(.subheadline)
                    }
                    if steps.count > 6 {
                        Text("and \(steps.count - 6) more steps").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                // A step that can't be undone is already the headline.
                if risk != .removes {
                    Text(effect(risk)).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !reason.isEmpty {
                    Text(CommandExplainer.askedBecause(reason)).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    withAnimation(.snappy(duration: 0.2)) { showing.toggle() }
                } label: {
                    Label(
                        showing ? "Hide the command" : "Show the exact command",
                        systemImage: "chevron.left.forwardslash.chevron.right"
                    )
                    .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderless)
                if showing {
                    code
                    Text(
                        "The steps above are read from this command. A script inside it can do more than its text shows."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// What saying yes means, in one line.
    private func effect(_ r: CommandExplainer.Risk) -> String {
        switch r {
        case .reads: "It only looks. Nothing it names is changed."
        case .changes: "It changes something, or starts something that can."
        case .removes: "This can’t be undone."
        }
    }

    private var code: some View {
        ScrollView {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 140)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 10))
    }
}

extension Binding {
    func or<T>(_ fallback: T) -> Binding<T> where Value == T?, T: Sendable {
        Binding<T>(get: { wrappedValue ?? fallback }, set: { wrappedValue = $0 })
    }
}
