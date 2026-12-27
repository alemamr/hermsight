import Foundation

/// An approval that was answered, or that nobody answered in time, as the chat shows it: what was asked, what was
/// decided, and when. Hermes keeps no such record; its plugin and this phone do.
public struct Decision: Codable, Hashable, Sendable, Identifiable {
    public var prompt: String, choice: String, command: String, reason: String
    public var at: Date
    public var id: String { "decision-" + prompt }

    public init(prompt: String, choice: String, command: String, reason: String = "", at: Date) {
        self.prompt = prompt
        self.choice = choice
        self.command = command
        self.reason = reason
        self.at = at
    }

    /// One line of what the plugin keeps.
    public init?(_ v: JSONValue) {
        guard let p = v["prompt"].string, !p.isEmpty, let c = v["choice"].string, let at = HermesDate.parse(v["at"])
        else { return nil }
        self.init(prompt: p, choice: c, command: v["command"].string ?? "", at: at)
    }

    /// An answer given in the chat itself. Nil for anything that isn't an approval.
    public init?(_ p: PendingPrompt, choice: String, at: Date) {
        guard case .approval(let command, let reason, _) = p.kind else { return nil }
        self.init(prompt: p.id, choice: choice, command: command, reason: reason, at: at)
    }

    public var allowed: Bool { ["once", "session", "always"].contains(choice) }
    public var ranOut: Bool { choice == "timeout" }

    public var title: String {
        switch choice {
        case "once": "You allowed this once"
        case "session": "You allowed this for the chat"
        case "always": "You always allow this"
        case "timeout": "No answer in time, so it didn’t run"
        default: "You denied this"
        }
    }

    /// What was asked, in a sentence.
    public var words: String {
        let s = CommandExplainer.summary(command)
        if s.isEmpty, reason.isEmpty, CommandExplainer.isLabel(command) { return "Something a plugin asks about first" }
        return s.isEmpty ? (reason.isEmpty ? command : reason) : s
    }

    /// Two lists as one, by request. The later list wins, except that it never takes away words.
    public static func merged(_ old: [Decision], _ new: [Decision]) -> [Decision] {
        var all = Dictionary(old.map { ($0.prompt, $0) }) { $1 }
        for var d in new {
            if let was = all[d.prompt] {
                if d.command.isEmpty { d.command = was.command }
                if d.reason.isEmpty { d.reason = was.reason }
            }
            all[d.prompt] = d
        }
        return all.values.sorted { ($0.at, $0.prompt) < ($1.at, $1.prompt) }
    }

    /// The chat with each decision where it was made: after what came before it, and before the step it was about,
    /// which is still open while the person decides. One from before everything shown waits for that page to load.
    public static func weave(_ items: [ChatItem], _ decisions: [Decision]) -> [ChatItem] {
        guard !decisions.isEmpty else { return items }
        var at: [Int: [Decision]] = [:]
        for d in decisions {
            guard var i = items.lastIndex(where: { $0.date.map { $0 <= d.at } ?? false }) else { continue }
            if !isStep(items[i], for: d) { i += 1 }
            at[i, default: []].append(d)
        }
        var out: [ChatItem] = []
        for i in 0...items.count {
            out += (at[i] ?? []).map { ChatItem(id: $0.id, content: .decision($0), date: $0.at) }
            if i < items.count { out.append(items[i]) }
        }
        return out
    }

    private static func isStep(_ i: ChatItem, for d: Decision) -> Bool {
        guard case .tool(let r) = i.content else { return false }
        if r.state == .running { return true }
        func bare(_ s: String) -> String { String(s.filter { !$0.isWhitespace }.prefix(60)) }
        let asked = bare(d.command)
        return !asked.isEmpty && bare(r.detail) == asked
    }
}
