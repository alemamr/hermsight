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
                Label {
                    Text("Hermes wants to run this")
                } icon: {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                }
                .font(.headline)
                if !reason.isEmpty { Text(reason).font(.subheadline).foregroundStyle(.secondary) }
                ScrollView {
                    Text(cmd)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 10))
                HStack {
                    Button("Deny", role: .destructive) { go { await store.answer(prompt, choice: "deny") } }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    Spacer()
                    if choices.contains("session") || choices.contains("always") {
                        Menu("More") {
                            if choices.contains("session") {
                                Button("Allow for this chat") { go { await store.answer(prompt, choice: "session") } }
                            }
                            if choices.contains("always") {
                                Button("Always allow this") { go { await store.answer(prompt, choice: "always") } }
                            }
                        }
                    }
                    Button("Allow once") { go { await store.answer(prompt, choice: "once") } }
                        .buttonStyle(.borderedProminent)
                }
            case .questions(let qs):
                ForEach(qs) { q in QuestionView(q: q, picks: $picks[q.id].or([]), typed: $typed[q.id].or("")) }
                Button {
                    go { await store.answer(prompt, answers: answers(qs)) }
                } label: {
                    Text("Answer").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    qs.contains {
                        (picks[$0.id] ?? []).isEmpty
                            && (typed[$0.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                    })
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

private struct QuestionView: View {
    let q: PendingPrompt.Question
    @Binding var picks: Set<String>
    @Binding var typed: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(q.text).font(.headline)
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
                        Spacer()
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
            TextField(q.choices.isEmpty ? "Your answer" : "Or type your own", text: $typed, axis: .vertical)
                .textFieldStyle(.roundedBorder)
        }
    }
}

extension Binding {
    func or<T>(_ fallback: T) -> Binding<T> where Value == T?, T: Sendable {
        Binding<T>(get: { wrappedValue ?? fallback }, set: { wrappedValue = $0 })
    }
}
