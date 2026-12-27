import Foundation

/// One tap that answers a question.
public struct QuickAnswer: Hashable, Sendable, Identifiable {
    /// What the button says, and what is sent back.
    public var label: String, value: String
    /// The one Hermes suggests.
    public var isMain: Bool
    public var id: String { value }
}

extension PendingPrompt.Question {
    /// Two or three short choices, such as Call and Don't Call, are buttons that answer at once. Longer ones, and any
    /// question with more to it, are picked first and sent after, because they take reading.
    public var quickAnswers: [QuickAnswer] {
        guard !multiSelect, (2...3).contains(choices.count) else { return [] }
        let mark = " (Recommended)"
        let out = choices.map { c in
            QuickAnswer(
                label: c.hasSuffix(mark) ? String(c.dropLast(mark.count)) : c, value: c, isMain: c.hasSuffix(mark))
        }
        return out.allSatisfy { !$0.label.isEmpty && $0.label.count <= 18 } ? out : []
    }

    /// The question itself, and what comes with it on the lines below.
    public var headline: String { String(text.split(whereSeparator: \.isNewline).first ?? "") }
    public var details: String {
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).dropFirst().joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
