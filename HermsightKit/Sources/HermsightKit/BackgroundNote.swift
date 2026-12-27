import Foundation

/// A note Hermes gets when a command it left running ends. It arrives in the person's place, and none of it is
/// meant for them: Hermes says what came of it next.
enum BackgroundNote {
    static func item(_ text: String, id: String, date: Date?) -> ChatItem? {
        guard let m = text.prefixMatch(of: /\[IMPORTANT: Background process \S+ ([^\n(]+)(?:\(exit code ([^)\s,]+))?/)
        else { return nil }
        let how = m.1.trimmingCharacters(in: .whitespaces)
        if how.hasPrefix("matched") { return nil }
        let title =
            m.2 == "0"
            ? "Background task finished"
            : how.hasPrefix("terminated") ? "Background task stopped" : "Background task failed"
        var what = ""
        if let c = text.firstMatch(of: /\nCommand: ([\s\S]*?)(?:\nOutput:|\]?$)/) {
            what = CommandExplainer.summary(String(c.1))
        }
        return ChatItem(
            id: id,
            content: .aside(
                title: title, text: what.isEmpty ? "A command Hermes had left running." : what, symbol: "moon.stars"),
            date: date)
    }
}
