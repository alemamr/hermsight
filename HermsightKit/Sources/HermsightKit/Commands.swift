import Foundation

/// One of Hermes's own commands, as its catalog describes it.
public struct SlashCommand: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, summary: String, usage: String, category: String, options: [String], isSkill: Bool
    /// Whether it does something sensible without anything after it.
    public var needsText: Bool { !usage.isEmpty && usage.contains("<") && !usage.contains("[") }

    public var symbol: String {
        switch name {
        case "/new", "/reset": "square.and.pencil"
        case "/stop": "stop.circle"
        case "/retry": "arrow.clockwise"
        case "/undo": "arrow.uturn.backward"
        case "/title": "textformat"
        case "/branch", "/fork": "arrow.triangle.branch"
        case "/compress", "/compact": "rectangle.compress.vertical"
        case "/rollback": "clock.arrow.circlepath"
        case "/bg": "moon.stars"
        case "/btw": "bubble.left.and.bubble.right"
        case "/agents", "/tasks": "person.2"
        case "/queue": "text.line.last.and.arrowtriangle.forward"
        case "/steer": "arrow.turn.down.right"
        case "/goal", "/subgoal": "target"
        case "/heartbeat": "waveform.path.ecg"
        case "/loop": "repeat"
        case "/plan": "list.bullet.clipboard"
        case "/review", "/refine": "checkmark.seal"
        case "/moa": "square.stack.3d.up"
        case "/status", "/context", "/usage", "/insights": "chart.bar"
        case "/model": "cpu"
        case "/reasoning": "brain.head.profile"
        case "/personality": "theatermasks"
        case "/memory", "/journey": "brain"
        case "/skills", "/learn", "/curator": "wand.and.stars"
        case "/tools", "/toolsets", "/mcp": "wrench.and.screwdriver"
        case "/cron", "/suggestions": "calendar.badge.clock"
        case "/browser": "safari"
        case "/approvals", "/yolo": "hand.raised"
        case "/help", "/commands": "questionmark.circle"
        case "/voice", "/wake": "waveform"
        case "/fast": "hare"
        default: isSkill ? "wand.and.stars" : "chevron.left.forwardslash.chevron.right"
        }
    }

    /// Commands that only change how Hermes draws itself in a terminal, or that a phone can't do.
    static let elsewhere: Set<String> = [
        "/clear", "/redraw", "/prompt", "/compose", "/quit", "/exit", "/statusbar", "/sb", "/copy", "/paste", "/image",
        "/mouse", "/density", "/logs", "/indicator", "/footer", "/focus", "/battery", "/timestamps", "/ts", "/skin",
        "/pet", "/hatch", "/generate-pet", "/palette", "/verbose", "/start", "/topic", "/sethome", "/set-home",
        "/update",
        "/restart", "/gateway", "/platform", "/platforms", "/rewind", "/worktree", "/history", "/sessions", "/resume",
        "/login", "/subscription", "/topup", "/upgrade", "/debug", "/approve", "/deny", "/discard", "/config",
        "/export",
        "/import", "/save", "/handoff", "/pause", "/wake", "/voice", "/display", "/busy", "/yolo", "/egress",
        "/codex-runtime", "/codex_runtime", "/init", "/autoprune", "/snapshot", "/snap", "/version", "/v",
    ]

    /// Everything the app can do, grouped as Hermes groups it.
    public static func parse(_ v: JSONValue) -> [SlashCommand] {
        var out: [SlashCommand] = []
        var seen = Set<String>()
        func add(_ name: String, _ help: String, _ category: String, skill: Bool) {
            guard name.hasPrefix("/"), !elsewhere.contains(name), seen.insert(name).inserted else { return }
            let d = v["commands"][name]["desktop"].string
            guard d != "terminal", d != "settings" else { return }
            let (summary, usage) = split(help)
            out.append(
                SlashCommand(
                    name: name, summary: summary, usage: usage, category: category,
                    options: (v["sub"][name].array ?? []).compactMap(\.string), isSkill: skill))
        }
        let skills = Set((v["skills"].object ?? [:]).keys)
        for c in v["categories"].array ?? [] {
            let title = c["name"].string ?? ""
            guard title != "Exit", title != "TUI" else { continue }
            for p in c["pairs"].array ?? [] where !skills.contains(p[0].string ?? "") {
                add(p[0].string ?? "", p[1].string ?? "", title, skill: false)
            }
        }
        for p in v["pairs"].array ?? [] {
            let n = p[0].string ?? ""
            add(n, p[1].string ?? "", skills.contains(n) ? "Skills" : "More", skill: skills.contains(n))
        }
        for s in skills.sorted() { add(s, "", "Skills", skill: true) }
        return out
    }

    static func split(_ help: String) -> (String, String) {
        guard let r = help.range(of: "(usage: "), help.hasSuffix(")") else {
            return (help.trimmingCharacters(in: .whitespaces), "")
        }
        let usage = help[r.upperBound...].dropLast()
        return (
            help[..<r.lowerBound].trimmingCharacters(in: .whitespaces), usage.trimmingCharacters(in: .whitespaces)
        )
    }

    /// Matches what has been typed so far: the beginning first, then anywhere in the name or description.
    public static func matches(_ all: [SlashCommand], _ typed: String) -> [SlashCommand] {
        let q = typed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if q.isEmpty { return all }
        let starts = all.filter { $0.name.dropFirst().lowercased().hasPrefix(q) }
        let names = all.filter { $0.name.lowercased().contains(q) && !starts.contains($0) }
        let rest = all.filter {
            $0.summary.localizedCaseInsensitiveContains(q) && !starts.contains($0) && !names.contains($0)
        }
        return starts + names + rest
    }
}

/// What a message that starts with "/" should do. Some commands are the app's own buttons; the rest go to Hermes.
public enum CommandRoute: Sendable, Equatable {
    case newChat(String), stop, retry, undo(Int), compress(String), rename(String), background(String), aside(String)
    case steer(String), queue(String), model, activity, help
    /// Run by Hermes, which answers at once.
    case run(String)
    /// Not a command at all.
    case message

    public static func of(_ text: String, known: [SlashCommand]) -> CommandRoute {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("/"), !t.hasPrefix("//") else { return .message }
        let head = t.prefix { !$0.isWhitespace }.lowercased()
        let rest = t.dropFirst(head.count).trimmingCharacters(in: .whitespacesAndNewlines)
        // A path such as /home/me/file is not a command.
        guard head.count > 1, !head.dropFirst().contains("/") else { return .message }
        switch head {
        case "/new", "/reset", "/clear": return .newChat(rest)
        case "/stop": return .stop
        case "/retry": return .retry
        case "/undo": return .undo(max(1, min(50, Int(rest) ?? 1)))
        case "/compress", "/compact": return .compress(rest)
        case "/title": return rest.isEmpty ? .run(t) : .rename(rest)
        case "/bg", "/background": return rest.isEmpty ? .help : .background(rest)
        case "/btw": return rest.isEmpty ? .help : .aside(rest)
        case "/steer", "/s": return rest.isEmpty ? .help : .steer(rest)
        case "/queue", "/q": return rest.isEmpty ? .help : .queue(rest)
        case "/model": return .model
        case "/agents", "/tasks": return .activity
        case "/help", "/commands": return .help
        default:
            return SlashCommand.elsewhere.contains(head) || known.contains { $0.name.lowercased() == head }
                ? .run(t) : .message
        }
    }
}

/// Hermes's answer to a command it ran.
public enum CommandResult: Sendable, Equatable {
    case output(String), submit(String, shown: String), fill(String), again(String)

    public init(_ v: JSONValue, command: String) {
        switch v["type"].string {
        case "send", "skill": self = .submit(v["message"].string ?? "", shown: command)
        case "prefill": self = .fill(v["message"].string ?? "")
        case "alias": self = .again(v["target"].string ?? "")
        default:
            let text = [v["output"], v["notice"], v["warning"], v["message"], v["status"]].compactMap(\.string)
            self = .output(WorkSubject.plain(text.first { !$0.isEmpty } ?? "Done."))
        }
    }
}
