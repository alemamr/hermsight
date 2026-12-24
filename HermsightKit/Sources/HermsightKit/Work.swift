import Foundation

/// What kind of thing Hermes is doing, so a glance is enough.
public enum WorkKind: String, Sendable, Hashable, CaseIterable {
    case terminal, browser, search, page, read, edit, code, helper, memory, skill, image, look, computer, ask, schedule,
        message, plan, voice, connect, phone, other

    public init(tool name: String) {
        self =
            switch name {
            case "terminal", "shell", "process", "shell_exec": .terminal
            case "execute_code", "python", "code_execution": .code
            case "web_search", "session_search", "x_search", "search_files": .search
            case "web_extract", "web_fetch", "web": .page
            case "read_file", "list_files": .read
            case "write_file", "patch", "edit_file": .edit
            case "delegate_task", "mixture_of_agents": .helper
            case "memory", "honcho", "learning": .memory
            case "skill_view", "skill_manage", "skills_list", "tool_search", "tool_describe": .skill
            case "image_generate", "image_gen", "video_generate": .image
            case "vision_analyze", "video_analyze": .look
            case "computer_use": .computer
            case "clarify": .ask
            case "cronjob", "cron": .schedule
            case "send_message", "message", "react_to_message": .message
            case "todo", "todo_list": .plan
            case "text_to_speech", "tts", "transcribe": .voice
            case "tool_call": .connect
            case "phone_overview", "phone_save", "phone_remove", "phone_notify": .phone
            default:
                name.hasPrefix("browser")
                    ? .browser : name.hasPrefix("computer") ? .computer : name.hasPrefix("mcp") ? .connect : .other
            }
    }

    public var symbol: String {
        switch self {
        case .terminal: "terminal.fill"
        case .browser: "safari.fill"
        case .search: "magnifyingglass"
        case .page: "globe"
        case .read: "doc.text.magnifyingglass"
        case .edit: "pencil.and.outline"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .helper: "person.2.fill"
        case .memory: "brain.head.profile"
        case .skill: "wand.and.stars"
        case .image: "paintbrush.pointed.fill"
        case .look: "eye.fill"
        case .computer: "cursorarrow.rays"
        case .ask: "questionmark.bubble.fill"
        case .schedule: "calendar.badge.clock"
        case .message: "paperplane.fill"
        case .plan: "checklist"
        case .voice: "waveform"
        case .connect: "puzzlepiece.extension.fill"
        case .phone: "iphone"
        case .other: "gearshape.fill"
        }
    }

    /// A color name the app knows, the same one everywhere this kind appears.
    public var tint: String {
        switch self {
        case .terminal, .code: "green"
        case .browser, .page, .search: "blue"
        case .read, .look: "teal"
        case .edit: "orange"
        case .helper, .computer: "purple"
        case .memory, .skill: "indigo"
        case .image, .voice: "pink"
        case .ask, .message: "mint"
        case .schedule, .plan: "yellow"
        case .phone: "indigo"
        case .connect, .other: "gray"
        }
    }

    public var now: String {
        switch self {
        case .terminal: "Running a command"
        case .browser: "Using the browser"
        case .search: "Searching"
        case .page: "Reading a page"
        case .read: "Reading files"
        case .edit: "Editing a file"
        case .code: "Running code"
        case .helper: "Starting a helper"
        case .memory: "Checking memory"
        case .skill: "Using a skill"
        case .image: "Making an image"
        case .look: "Looking at an image"
        case .computer: "Using the screen"
        case .ask: "Asking you"
        case .schedule: "Updating automations"
        case .message: "Sending a message"
        case .plan: "Updating the plan"
        case .voice: "Preparing audio"
        case .connect: "Using a connected app"
        case .phone: "Using your phone’s app"
        case .other: "Working"
        }
    }

    /// What Hermes does on the Mac's own screen, by computer_use action: (now, done). The same words as the
    /// plugin's live.SCREEN, which the Lock Screen card gets while the phone is locked.
    public static let screen: [String: (String, String)] = [
        "capture": ("Looking at the screen", "Looked at the screen"),
        "click": ("Clicking on the screen", "Clicked on the screen"),
        "double_click": ("Clicking on the screen", "Clicked on the screen"),
        "right_click": ("Clicking on the screen", "Clicked on the screen"),
        "middle_click": ("Clicking on the screen", "Clicked on the screen"),
        "drag": ("Dragging on the screen", "Dragged on the screen"), "scroll": ("Scrolling", "Scrolled"),
        "type": ("Typing on the screen", "Typed on the screen"), "key": ("Pressing keys", "Pressed keys"),
        "set_value": ("Choosing an option", "Chose an option"), "wait": ("Waiting for the page", "Waited for the page"),
        "list_apps": ("Checking open apps", "Checked open apps"),
        "list_windows": ("Checking open apps", "Checked open apps"),
        "focus_app": ("Switching apps", "Switched apps"),
    ]

    /// A step in a few words anyone may read over the person's shoulder: what the Lock Screen card says. Nothing
    /// from its arguments but the kind of thing done on the screen.
    public static func glance(tool: String, action: String?) -> String {
        let k = WorkKind(tool: tool)
        if k == .computer { return screen[action ?? ""]?.0 ?? "Using the screen" }
        return k.now
    }

    public var past: String {
        switch self {
        case .terminal: "Ran a command"
        case .browser: "Used the browser"
        case .search: "Searched"
        case .page: "Read a page"
        case .read: "Read files"
        case .edit: "Edited a file"
        case .code: "Ran code"
        case .helper: "Started a helper"
        case .memory: "Checked memory"
        case .skill: "Used a skill"
        case .image: "Made an image"
        case .look: "Looked at an image"
        case .computer: "Used the screen"
        case .ask: "Asked you"
        case .schedule: "Updated automations"
        case .message: "Sent a message"
        case .plan: "Updated the plan"
        case .voice: "Prepared audio"
        case .connect: "Used a connected app"
        case .phone: "Used your phone’s app"
        case .other: "Worked"
        }
    }
}

/// Reads what a tool call is about from its arguments.
enum WorkSubject {
    static func of(_ tool: String, _ v: JSONValue) -> String {
        let a = v["args"]
        func first(_ keys: String...) -> String? {
            for k in keys {
                if let s = a[k].string, !s.isEmpty { return s }
                if let s = a[k][0].string, !s.isEmpty { return s }
            }
            return nil
        }
        var s: String?
        switch WorkKind(tool: tool) {
        case .terminal: s = first("command", "action")
        case .browser: s = first("url").map(host) ?? first("code", "script").flatMap(site) ?? first("action", "text")
        case .search: s = first("query", "q", "pattern")
        case .page: s = first("url", "urls").map(host)
        case .read: s = first("path", "file_path").map(file) ?? first("pattern", "query")
        case .edit: s = first("path", "file_path").map(file)
        case .code: s = first("code").map(line)
        case .helper: s = first("goal") ?? a["tasks"][0]["goal"].string
        case .memory: s = first("content", "query", "key", "action")
        case .skill: s = first("name", "skill", "query")
        case .image: s = first("prompt")
        case .look: s = first("question", "prompt")
        case .computer: s = first("action", "text")
        case .ask: s = first("question") ?? a["questions"][0]["question"].string
        case .schedule: s = first("name", "action", "schedule")
        case .message: s = first("to", "target", "text")
        case .voice: s = first("text")
        case .connect: s = first("name", "tool", "tool_name")
        case .phone: s = first("title", "kind")
        case .plan, .other: s = first("query", "path", "url", "command", "prompt", "goal", "name")
        }
        if s == nil, WorkKind(tool: tool) == .browser {
            // A browser step is a piece of code. With no site in it to name, saying nothing beats showing a line of it.
            return [v["context"].string, v["preview"].string, v["args_text"].string].lazy.compactMap { $0 }
                .compactMap { site($0) }.first ?? ""
        }
        let t = s ?? v["context"].string ?? v["preview"].string ?? v["args_text"].string ?? ""
        return String(line(t).prefix(300))
    }

    static func line(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("import ") } ?? ""
    }

    static func file(_ s: String) -> String { s.split(separator: "/").last.map(String.init) ?? s }

    static func host(_ s: String) -> String {
        guard let h = URL(string: s)?.host(), !h.isEmpty else { return s }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// The first web address in a piece of browser code.
    static func site(_ code: String) -> String? {
        guard let r = code.range(of: "https?://[^\\s\"'`)\\\\]+", options: .regularExpression) else { return nil }
        return host(String(code[r]))
    }

    /// Terminal colors mean nothing here, and show as rubbish.
    public static func plain(_ s: String) -> String {
        guard s.contains("\u{1B}") else { return s }
        return s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{1B}", with: "")
    }

    static func diff(_ s: String) -> String {
        plain(s).split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("review diff") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }
}

/// A helper Hermes started to work on part of the task.
public struct AgentRun: Identifiable, Sendable, Hashable {
    public enum State: String, Sendable, Hashable { case waiting, running, done, failed, stopped }
    public var id: String, goal: String, state = State.running
    public var tool = "", steps = 0, model = "", summary = "", thought = ""
    public var files: [String] = []
    public var seconds: Double?, startedAt: Date?, sessionID: String?, depth = 0
    public var isActive: Bool { state == .running || state == .waiting }

    /// From a `subagent.*` event or a row of `subagent.list`.
    mutating func take(_ v: JSONValue, event: String) {
        if let g = v["goal"].string, !g.isEmpty { goal = g }
        if let n = v["tool_count"].int { steps = max(steps, n) }
        if let m = v["model"].string { model = m }
        if let s = v["child_session_id"].string { sessionID = s }
        if let d = v["depth"].int { depth = d }
        if let t = v["tool_name"].string ?? v["last_tool"].string { tool = t }
        if startedAt == nil { startedAt = HermesDate.parse(v["started_at"]) }
        switch event {
        case "subagent.spawn_requested": state = .waiting
        case "subagent.start":
            state = .running
            if startedAt == nil { startedAt = .now }
        case "subagent.tool", "subagent.progress": if state == .waiting { state = .running }
        case "subagent.thinking":
            if let t = v["text"].string { thought = String(WorkSubject.line(t).prefix(160)) }
        case "subagent.complete":
            tool = ""
            seconds = v["duration_seconds"].number
            summary = v["summary"].string ?? summary
            files = (v["files_written"].array ?? []).compactMap(\.string)
            state =
                switch v["status"].string {
                case "completed": .done
                case "interrupted", "cancelled", "canceled": .stopped
                default: .failed
                }
        default:
            switch v["status"].string {
            case "queued": state = .waiting
            case "completed": state = .done
            case "failed", "error", "timeout": state = .failed
            case "interrupted": state = .stopped
            default: state = .running
            }
        }
    }

    static func key(_ v: JSONValue) -> String {
        if let s = v["subagent_id"].string, !s.isEmpty { return s }
        return "\(v["parent_id"].string ?? "root"):\(v["task_index"].int ?? 0):\(v["goal"].string ?? "")"
    }
}

/// Something left running on the computer.
public struct ProcessRow: Identifiable, Sendable, Hashable {
    public var id: String, command: String, running: Bool, exitCode: Int?, startedAt: Date?, output: String

    public init?(_ v: JSONValue) {
        guard let id = v["session_id"].string else { return nil }
        self.id = id
        command = v["command"].string ?? ""
        running = (v["status"].string ?? "running") == "running" && v["exited_at"].isNull
        exitCode = v["exit_code"].int
        startedAt = HermesDate.parse(v["started_epoch"])
        output = WorkSubject.plain(v["output_tail"].string ?? v["output_preview"].string ?? "")
    }
}

/// How full the model's memory of this chat is, and with what.
public struct ContextUse: Sendable, Hashable {
    public struct Part: Identifiable, Sendable, Hashable { public var id: String, label: String, tokens: Int }
    public var used: Int, limit: Int, parts: [Part], model: String

    public init?(_ v: JSONValue) {
        let limit = v["context_max"].int ?? 0
        let parts: [Part] = (v["categories"].array ?? []).compactMap {
            guard let l = $0["label"].string, let n = $0["tokens"].int, n > 0 else { return nil }
            return Part(id: $0["id"].string ?? l, label: l, tokens: n)
        }
        let used = v["context_used"].int ?? parts.reduce(0) { $0 + $1.tokens }
        guard limit > 0, used > 0 else { return nil }
        self.limit = limit
        self.parts = parts
        self.used = used
        model = v["model"].string ?? ""
    }

    public var fraction: Double { min(1, Double(used) / Double(max(limit, 1))) }
}

/// One line that says how a running chat is doing.
public struct LiveStatus: Sendable, Hashable {
    public var kind: WorkKind?, text: String, steps: Int, startedAt: Date?, helpers: Int
    public var planDone: Int, planTotal: Int, waiting: Bool
    /// The step of the plan under way, or the next one.
    public var planNow: String? = nil
    /// When the step under way began, as this phone heard it.
    public var stepStartedAt: Date? = nil
    /// What Hermes thinks is being shown already, in the row of the thought itself.
    public var thoughtShown = false
    /// "3 of 7 · Opening Monetization", when Hermes keeps a plan.
    public var planLine: String? {
        guard planTotal > 0 else { return nil }
        return "\(planDone) of \(planTotal)" + (planNow.map { " · " + $0 } ?? "")
    }
}
