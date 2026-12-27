import Foundation

public struct ToolRun: Hashable, Sendable {
    public enum State: Hashable, Sendable { case running, done, failed }
    public var name: String, detail: String, output: String, state: State, seconds: Double?, diff: String?,
        imagePath: String?
    /// 0 to 1, when the tool says how far it is.
    public var progress: Double?
    public var note = ""
    /// What Hermes found suspicious in the output, if anything.
    public var risk: String?
    /// When this phone first heard of the step, so a running one can say how long it has taken.
    public var startedAt: Date?
    /// What a DevTools step does to the page, said plainly, while it runs and once it is done.
    public var says: [String]?
    /// A step Hermes was steered away from before it ran, by a rule on the computer or by the person holding the
    /// browser: what it does instead, said plainly. Not a failure, so never shown as one.
    public var turnedAway: String?

    public init(
        name: String, detail: String, output: String = "", state: State = .running, seconds: Double? = nil,
        diff: String? = nil, imagePath: String? = nil
    ) {
        self.name = name
        self.detail = detail
        self.output = output
        self.state = state
        self.seconds = seconds
        self.diff = diff
        self.imagePath = imagePath
    }

    public var kind: WorkKind { WorkKind(tool: name) }

    /// "Read README.md", "Searching for “flights”": what it did, in words.
    public var headline: String {
        if let turnedAway { return turnedAway }
        if let says, says.count == 2 { return state == .running ? says[0] : says[1] }
        let k = kind
        let live = state == .running
        if detail.isEmpty {
            return k == .other
                ? (live ? "Using " : "Used ") + name.replacingOccurrences(of: "_", with: " ") : live ? k.now : k.past
        }
        switch k {
        case .terminal:
            // What the command does, never the command: that is in the step's details.
            let s = CommandExplainer.summary(detail)
            return s.isEmpty ? (live ? k.now : k.past) : s
        case .computer:
            if let w = WorkKind.screen[detail] { return live ? w.0 : w.1 }
            return live ? "Using the screen" : "Used the screen"
        case .search: return (live ? "Searching for " : "Searched for ") + "“\(detail)”"
        case .browser: return (live ? "Visiting " : "Visited ") + detail
        case .page, .read: return (live ? "Reading " : "Read ") + detail
        case .edit: return (live ? "Editing " : "Edited ") + detail
        case .code: return live ? "Running code" : "Ran code"
        case .helper: return (live ? "Starting: " : "Helper: ") + detail
        case .skill: return (live ? "Using skill " : "Used skill ") + detail
        case .other:
            return (live ? "Using " : "Used ") + name.replacingOccurrences(of: "_", with: " ") + ": " + detail
        default: return (live ? k.now : k.past) + ": " + detail
        }
    }

    /// Lines added and removed, read from the change itself.
    public var changed: (added: Int, removed: Int) {
        var added = 0
        var removed = 0
        for l in (diff ?? "").split(separator: "\n") {
            if l.hasPrefix("+"), !l.hasPrefix("+++") { added += 1 }
            if l.hasPrefix("-"), !l.hasPrefix("---") { removed += 1 }
        }
        return (added, removed)
    }
}

public struct ChatItem: Identifiable, Hashable, Sendable {
    public enum Delivery: Hashable, Sendable { case sending, queued, sent, failed(String) }
    public enum Content: Hashable, Sendable {
        case user(text: String, attachments: [String], delivery: Delivery)
        case assistant(text: String, streaming: Bool)
        case tool(ToolRun)
        case notice(String, isError: Bool)
        /// The model's reasoning, when it shares it.
        case thought(String, streaming: Bool)
        /// One of Hermes's commands and its answer. Nothing while it runs.
        case command(String, output: String?)
        /// Something that came from beside the conversation: a side question, a background task, a lesson learned.
        case aside(title: String, text: String, symbol: String)
        /// An approval that was answered, or ran out. Never in a transcript itself; the chat weaves these in.
        case decision(Decision)
    }
    public var id: String
    public var content: Content
    public var date: Date?
    public init(id: String, content: Content, date: Date? = nil) {
        self.id = id
        self.content = content
        self.date = date
    }
}

public struct PendingPrompt: Identifiable, Hashable, Sendable {
    public struct Question: Identifiable, Hashable, Sendable {
        public var id: String, text: String, choices: [String], multiSelect: Bool
    }

    public enum Kind: Hashable, Sendable {
        case approval(command: String, reason: String, choices: [String])
        case questions([Question])
        case secret(prompt: String, isSudo: Bool)
    }

    public enum Route: Hashable, Sendable { case prompt(generation: Int), request }
    public var id: String, kind: Kind, route: Route
    public init(id: String, kind: Kind, route: Route) {
        self.id = id
        self.kind = kind
        self.route = route
    }

    /// `approval.request` / `clarify.request` events and the `prompts` list of a snapshot share this shape.
    public init?(prompt v: JSONValue) {
        guard let id = v["prompt_id"].string else { return nil }
        let route = Route.prompt(generation: v["execution_generation"].int ?? 0)
        switch v["kind"].string {
        case "clarify":
            self.init(
                id: id,
                kind: .questions([
                    Question(
                        id: "answer", text: v["question"].string ?? "Hermes has a question.",
                        choices: v["choices"].array?.compactMap(\.string) ?? [],
                        multiSelect: v["multi_select"].bool ?? false)
                ]), route: route)
        default:
            self.init(
                id: id,
                kind: .approval(
                    command: v["command"].string ?? "", reason: v["description"].string ?? "",
                    choices: v["choices"].array?.compactMap(\.string) ?? ["once", "deny"]), route: route)
        }
    }

    public init?(request q: ServerQuestion) {
        switch q.method {
        case "approval":
            let cmd = q.params["command"].string ?? q.params["path"].string ?? q.params["host"].string ?? ""
            self.init(
                id: q.id,
                kind: .approval(
                    command: cmd, reason: q.params["description"].string ?? q.params["label"].string ?? "",
                    choices: q.params["choices"].array?.compactMap(\.string) ?? ["once", "deny"]), route: .request)
        case "clarify":
            let qs = (q.params["questions"].array ?? []).map {
                Question(
                    id: $0["qid"].string ?? "", text: $0["question"].string ?? "",
                    choices: $0["choices"].array?.compactMap(\.string) ?? [],
                    multiSelect: $0["multi_select"].bool ?? false)
            }
            guard !qs.isEmpty else { return nil }
            self.init(id: q.id, kind: .questions(qs), route: .request)
        case "sudo", "secret":
            self.init(
                id: q.id,
                kind: .secret(
                    prompt: q.params["prompt"].string ?? q.params["command"].string ?? q.params["env_var"].string ?? "",
                    isSudo: q.method == "sudo"), route: .request)
        default: return nil
        }
    }
}

public struct TodoItem: Identifiable, Hashable, Sendable {
    public var id: String, text: String, status: String
    public var isDone: Bool { status == "completed" }
    public var isCurrent: Bool { status == "in_progress" }
    /// Dropped or given up on: Hermes says "cancelled".
    public var isSkipped: Bool { ["cancelled", "canceled", "skipped", "failed"].contains(status) }

    /// A plan Hermes wrote again. With `merge`, what it sent changes the items it names and adds the rest; without,
    /// it is the whole new plan. Either way a step already checked stays checked: a rewritten list that forgets
    /// a step was done must not undo it on screen.
    public static func update(_ old: [TodoItem], with v: JSONValue, merge: Bool) -> [TodoItem] {
        let new = parse(v)
        var out: [TodoItem]
        if merge {
            out = old
            for n in new {
                if let i = out.firstIndex(where: { $0.id == n.id }) { out[i] = n } else { out.append(n) }
            }
        } else {
            out = new
        }
        let checked = Set(old.filter(\.isDone).map { key($0.text) })
        for i in out.indices where !out[i].isDone && !out[i].isSkipped && checked.contains(key(out[i].text)) {
            out[i].status = "completed"
        }
        return out
    }

    private static func key(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    static func parse(_ v: JSONValue) -> [TodoItem] {
        (v.array ?? []).enumerated().compactMap { i, t in
            guard let text = t["content"].string ?? t["text"].string ?? t.string else { return nil }
            return TodoItem(
                id: t["id"].display.isEmpty ? "\(i)" : t["id"].display, text: text,
                status: t["status"].string ?? "pending")
        }
    }
}

/// Everything one chat screen shows, built from a snapshot and then kept current by events.
/// A value type with no I/O, so every rule here is unit tested.
public struct Transcript: Sendable, Equatable {
    public private(set) var items: [ChatItem] = [] { didSet { version &+= 1 } }
    /// Changes whenever `items` does, so views can react without comparing a whole conversation.
    public private(set) var version = 0
    public private(set) var isRunning = false
    /// When the computer last said anything about this chat. Hermes can report a turn as running that does nothing.
    public private(set) var lastActivity: Date?
    public private(set) var generation = 0
    public private(set) var lastSeq = 0
    public private(set) var epoch = ""
    public private(set) var prompts: [PendingPrompt] = []
    public private(set) var todos: [TodoItem] = []
    public private(set) var activity = ""
    /// What Hermes itself last said it is doing between steps (a wait line, a printed status, a compaction), until
    /// the next step or the answer begins. Shown as said.
    public private(set) var said: String? { didSet { if said != oldValue { saidAt = .now } } }
    private var saidAt: Date?
    /// When what is happening now began: this step, this think, this wait. The live line times this, as Hermes's
    /// own window does, not the whole turn.
    public private(set) var phaseAt: Date?
    /// The phone was away or cut off while this turn ran, and hasn't learned yet what is happening now. Nothing about
    /// how long or whether it works is said until the computer has been asked.
    public private(set) var unsure = false
    /// The computer said the model is being refused for want of memory.
    private var lowMemory = false
    /// Hermes reported thinking without showing the thought.
    private var hiddenThinking = false
    /// A step has started since running steps were last closed.
    private var mayBeRunning = false
    public private(set) var model = ""
    public private(set) var title = ""
    public private(set) var contextPercent: Int?
    /// Set when events were missed; the owner replays or reloads, then clears it.
    public private(set) var needsReplay = false
    public private(set) var agents: [AgentRun] = []
    /// When the turn that is running began, and how often the model has been asked in it.
    public private(set) var turnStartedAt: Date?
    public private(set) var round = 0
    public private(set) var tokensPerSecond: Double?
    /// How hard the model thinks, whether this chat runs commands without asking, and whether it uses the fast lane.
    public private(set) var effort = ""
    public private(set) var allowsAll = false
    public private(set) var fast = false
    /// "manual", "smart" or "off", as Hermes last said it. The same setting every other Hermes app shows.
    public private(set) var approvalMode = ""
    /// A standing goal, loop or heartbeat, in a few words each.
    public private(set) var standing: [String] = []

    private var thoughtID: String?
    /// The message and call ids of the stored rows already read, so a row written twice shows once.
    private var stored = Set<String>()
    private var hasThought = false
    private var finished: [String] = []
    private var streamID: String?
    private var streamScalars = 0

    public init() {}

    // MARK: Snapshot

    /// Hermes writes rows again when it summarizes: the same message under a new row number. A step has one call
    /// id however many times it was written.
    private mutating func isStoredAgain(_ row: JSONValue) -> Bool {
        if let uid = row["message_uid"].string, !uid.isEmpty, !stored.insert(uid).inserted { return true }
        if row["role"].string == "tool", let call = row["tool_call_id"].string, !call.isEmpty,
            !stored.insert("call " + call).inserted
        {
            return true
        }
        return false
    }

    /// A stored step holds its result and nothing of what was asked for; that is on the reply that asked. This puts
    /// the two together, so the step can say "Ran pytest" and not "Ran a command".
    private static func withRequest(_ row: JSONValue, _ asked: [String: (name: String?, args: JSONValue)]) -> JSONValue
    {
        guard row["role"].string == "tool", row["args"].isNull, row["context"].isNull,
            let id = row["tool_call_id"].string, let was = asked[id], case .object(var o) = row
        else { return row }
        o["args"] = was.args
        if row["name"].string == nil, row["tool_name"].string == nil, let n = was.name { o["name"] = .string(n) }
        return .object(o)
    }

    /// The latest stored page with what Hermes holds that isn't stored yet. A row Hermes holds from before the
    /// page is left out: it is older, not new, and arrives with the earlier page when that is asked for.
    public static func merged(stored: [JSONValue], live: [JSONValue], hasEarlier: Bool) -> [JSONValue] {
        let ids = stored.compactMap { $0["id"].int ?? $0["row_id"].int }
        let have = Set(ids)
        let calls = Set(stored.compactMap { $0["tool_call_id"].string })
        let oldest = ids.min()
        var inPage = false
        var sawOlder = false
        var unsaved: [JSONValue] = []
        for r in live {
            if let n = r["row_id"].int ?? r["id"].int {
                if have.contains(n) {
                    inPage = true
                } else if let oldest, n < oldest {
                    sawOlder = true
                } else {
                    inPage = true
                    unsaved.append(r)
                }
            } else if let c = r["tool_call_id"].string, calls.contains(c) {
                inPage = true
            } else if !inPage, sawOlder || hasEarlier {
                // A step has no row number. One that comes before anything of the page is as old as its neighbors.
                continue
            } else {
                unsaved.append(r)
            }
        }
        return stored + unsaved
    }

    /// An earlier page of the stored chat, put in front of what is already here.
    public mutating func prepend(_ rows: [JSONValue]) {
        let fresh = rows.filter { !isStoredAgain($0) }
        guard !fresh.isEmpty else { return }
        var page = Transcript()
        page.load(["display_messages": .array(fresh)])
        var have = Set(items.map(\.id))
        var front: [ChatItem] = []
        for var i in page.items {
            // Two pages can number their rows alike when a row has no id of its own.
            if !have.insert(i.id).inserted {
                var n = 2
                while !have.insert("\(i.id)<\(n)").inserted { n += 1 }
                i.id = "\(i.id)<\(n)"
            }
            front.append(i)
        }
        items.insert(contentsOf: front, at: 0)
    }

    public mutating func load(_ v: JSONValue) {
        let local = items.filter {
            if case .user(_, _, let d) = $0.content { return d != .sent }
            return false
        }
        items = []
        let rows = v["display_messages"].array ?? v["messages"].array ?? []
        var taken = Set<String>()
        var said = Set<String>()
        stored = []
        var asked: [String: (name: String?, args: JSONValue)] = [:]
        for (i, row) in rows.enumerated() {
            if isStoredAgain(row) { continue }
            // After Hermes summarizes, it stores the person's last message again with its first time. Once is enough.
            if row["role"].string == "user", row["display_kind"].string == nil,
                let stamp = row["timestamp"].number, let words = row["content"].string ?? row["text"].string,
                !said.insert("\(stamp)|\(words.prefix(200))").inserted
            {
                continue
            }
            if row["role"].string == "assistant",
                let r = row["reasoning"].string?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty
            {
                let id = "th" + (row["row_id"].int.map(String.init) ?? "i\(i)")
                if taken.insert(id).inserted {
                    items.append(
                        ChatItem(
                            id: id, content: .thought(r, streaming: false), date: HermesDate.parse(row["timestamp"])))
                }
            }
            for call in row["tool_calls"].array ?? [] {
                guard let id = call["id"].string ?? call["call_id"].string else { continue }
                let a = call["function"]["arguments"]
                asked[id] = (call["function"]["name"].string, a.string.flatMap { try? JSONValue.parse($0) } ?? a)
            }
            guard var it = Self.item(from: Self.withRequest(row, asked), index: i) else { continue }
            if !taken.insert(it.id).inserted {
                it.id += "~\(i)"
                taken.insert(it.id)
            }
            items.append(it)
        }
        isRunning = v["running"].bool ?? false
        // Opened while Hermes says it is running: nothing is known about the turn but its last message.
        lastActivity = items.compactMap(\.date).max() ?? (isRunning ? .now : nil)
        generation = v["execution_generation"].int ?? generation
        lastSeq = v["last_sequence"].int ?? 0
        epoch = v["replay_epoch"].string ?? ""
        prompts = (v["prompts"].array ?? []).compactMap(PendingPrompt.init(prompt:))
        for r in v["open_requests"].array ?? [] {
            if let id = r["id"].string, let m = r["method"].string {
                add(PendingPrompt(request: .init(id: id, method: m, params: r["params"])))
            }
        }
        todos = TodoItem.parse(v["todo_state"]["todos"])
        model = v["info"]["model"].string ?? model
        title = v["info"]["title"].string ?? title
        takeSettings(v["info"])
        streamID = nil
        streamScalars = 0
        thoughtID = nil
        finished = []
        needsReplay = false
        standing = Self.standing(v["control"])
        if isRunning {
            turnStartedAt = turnStartedAt ?? items.last { if case .user = $0.content { true } else { false } }?.date
        } else {
            activity = ""
            turnStartedAt = nil
            agents.removeAll { !$0.isActive }
        }
        notePending(v["pending"])
        // Messages still on their way to the computer must survive a reload.
        for it in local where position(it.id) == nil { append(it) }
    }

    /// Notes Hermes writes to itself in the person's place, as they load or as they arrive. None of them is something
    /// the person said.
    static func selfNote(_ text: String, id: String, date: Date?) -> ChatItem? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("[CONTEXT COMPACTION") {
            return ChatItem(
                id: id,
                content: .aside(
                    title: "Earlier messages were summarized",
                    text: "Hermes shortened its own notes to make room. What it did before is still listed above.",
                    symbol: "rectangle.compress.vertical"), date: date)
        }
        if t.hasPrefix("[ASYNC DELEGATION") || t.hasPrefix("A background fan-out unit") {
            return ChatItem(
                id: id, content: .aside(title: "Helpers finished", text: helpersReport(t), symbol: "person.2"),
                date: date)
        }
        return BackgroundNote.item(t, id: id, date: date)
    }

    static func item(from row: JSONValue, index: Int) -> ChatItem? {
        if row["display_kind"].string == "hidden" { return nil }
        let text = row["display_content"].string ?? row["text"].string ?? flatten(row["content"])
        let date = HermesDate.parse(row["timestamp"])
        let id = (row["row_id"].int ?? row["id"].int).map { "r\($0)" } ?? "i\(index)"
        switch row["display_kind"].string {
        case "failed_turn":
            return ChatItem(
                id: id, content: .notice(Self.failure(text, row["display_metadata"]), isError: true), date: date)
        case "async_delegation_complete":
            return ChatItem(
                id: id,
                content: .aside(
                    title: "Helpers finished",
                    text: row["display_metadata"]["display_text"].string ?? helpersReport(text),
                    symbol: "person.2"), date: date)
        default: break
        }
        switch row["role"].string {
        case "user":
            if let note = selfNote(text, id: id, date: date) { return note }
            if text.hasPrefix("[The user sent an image"), !text.contains("~]") { return nil }
            let (body, files) = splitAttachments(text)
            guard !body.isEmpty || !files.isEmpty else { return nil }
            return ChatItem(
                id: row["display_metadata"]["submission_id"].string ?? id,
                content: .user(text: body, attachments: files, delivery: .sent), date: date)
        case "assistant":
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if HermesStatus.isStopNote(t) {
                return ChatItem(id: id, content: .notice("Stopped", isError: false), date: date)
            }
            if let w = HermesStatus.failedTurn(t) {
                return ChatItem(id: id, content: .notice(w, isError: true), date: date)
            }
            return t.isEmpty ? nil : ChatItem(id: id, content: .assistant(text: t, streaming: false), date: date)
        case "tool":
            let out = flatten(row["content"])
            let away = turnedAway(out)
            let name = row["name"].string ?? row["tool_name"].string ?? "tool"
            var run = ToolRun(
                name: name, detail: detail(row), output: WorkSubject.plain(String(out.prefix(20_000))),
                state: away == nil && looksFailed(out) ? .failed : .done,
                diff: row["inline_diff"].string.map(WorkSubject.diff), imagePath: row["image_path"].string)
            run.turnedAway = away
            if let w = BrowserSteps.words(tool: name, args: row["args"]) { run.says = [w.now, w.done] }
            return ChatItem(id: row["tool_call_id"].string.map { "t" + $0 } ?? id, content: .tool(run), date: date)
        default: return nil
        }
    }

    static func flatten(_ v: JSONValue) -> String {
        if let s = v.string { return s }
        guard let parts = v.array else { return "" }
        return parts.compactMap { p in
            p.string ?? p["text"].string ?? (p["type"].string?.contains("image") == true ? "[image]" : nil)
        }.joined(separator: "\n")
    }

    /// Hermes stores image messages with a machine description in front of what the person typed.
    static func splitAttachments(_ text: String) -> (String, [String]) {
        guard text.hasPrefix("[The user sent an image"), let end = text.range(of: "~]", options: .backwards) else {
            // The desktop app writes what was attached as "@image:/path" or "@file:/path" inside the message.
            guard text.contains("@image:") || text.contains("@file:") else { return (text, []) }
            var names: [String] = []
            let body = text.replacing(/@(?:image|file):(\S+)/) { m in
                names.append(m.1.split(separator: "/").last.map(String.init) ?? "Attachment")
                return ""
            }
            return (body.trimmingCharacters(in: .whitespacesAndNewlines), names)
        }
        let head = text[..<end.lowerBound]
        let name =
            head.split(whereSeparator: { "/ ".contains($0) })
            .last(where: { $0.contains(".") })
            .map(String.init) ?? "Image"
        return (text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines), [name])
    }

    /// What a turn that failed says, with the provider's own reason when Hermes kept one.
    static func failure(_ text: String, _ meta: JSONValue) -> String {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = meta["error"].string ?? ""
        if let w = HermesStatus.modelError(why) ?? HermesStatus.failedTurn(why) { return w }
        if let w = HermesStatus.failedTurn(said), why.isEmpty || w != HermesStatus.stopped { return w }
        guard !why.isEmpty else { return said.isEmpty ? HermesStatus.stopped : said }
        let short = why.count > 240 ? String(why.prefix(240)) + "…" : why
        return said.isEmpty ? short : said + "\n" + short
    }

    /// The part of a helpers' report a person wants: what came back, without the note addressed to the model.
    static func helpersReport(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).dropFirst()
        let kept = lines.drop { $0.hasPrefix("A background fan-out unit") || $0.hasPrefix("Any other units") }
        let body = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return body.count > 900 ? String(body.prefix(900)) + "…" : body
    }

    static func looksFailed(_ out: String) -> Bool {
        guard out.hasPrefix("{"), out.utf8.count < 60_000, let v = try? JSONValue.parse(out) else { return false }
        if let e = v["error"].string, !e.isEmpty { return true }
        if let c = v["exit_code"].int { return c != 0 }
        return false
    }

    /// A step a rule on the computer stopped before it ran, from the words of the refusal: what Hermes does
    /// instead. Nil for a step that really failed.
    static func turnedAway(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var said = t
        if t.hasPrefix("{"), let v = try? JSONValue.parse(t), let e = v["error"].string { said = e }
        let lower = said.lowercased()
        if lower.contains("the person is using the browser themselves") { return "Waiting while you use the browser" }
        guard
            lower.hasPrefix("blocked:") || lower.hasPrefix("redirected:") || lower.hasPrefix("blocked by")
                || lower.contains("blocked by a hook")
                || lower.hasPrefix("refused by")
        else { return nil }
        if lower.contains("browser tool") || lower.contains("browser_navigate") {
            return "Using Hermes’s browser instead"
        }
        let reason = said.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        let first = WorkSubject.line(reason).split(separator: ".").first.map(String.init) ?? ""
        return first.isEmpty ? "Skipped by a rule on your computer" : "Skipped: " + String(first.prefix(100))
    }

    static func detail(_ v: JSONValue) -> String {
        WorkSubject.of(v["name"].string ?? v["tool_name"].string ?? "", v)
    }

    static func standing(_ c: JSONValue) -> [String] {
        var out: [String] = []
        for (key, word) in [("goal", "Goal"), ("loop", "Loop"), ("heartbeat", "Heartbeat")] {
            let g = c[key]
            guard g.object != nil else { continue }
            let state = g["status"].string ?? g["state"].string ?? ""
            if ["done", "cleared", "achieved", "stopped", "complete"].contains(state) { continue }
            let text = g["text"].string ?? g["goal"].string ?? g["prompt"].string ?? ""
            out.append(text.isEmpty ? word : "\(word): \(WorkSubject.line(text).prefix(80))")
        }
        return out
    }

    /// Where the item with this id is. From the newest back, since that is nearly always the one wanted, and reading
    /// only the id: a closure would copy each whole item, and this runs for every step of a chat that can have
    /// thousands.
    private func position(_ id: String) -> Int? {
        var i = items.count
        while i > 0 {
            i -= 1
            if items[i].id == id { return i }
        }
        return nil
    }

    /// The screen is keyed by id, so two items must never share one, whatever the server sends.
    private mutating func append(_ item: ChatItem) {
        var i = item
        if position(i.id) != nil {
            var n = 2
            while position("\(item.id)~\(n)") != nil { n += 1 }
            i.id = "\(item.id)~\(n)"
        }
        items.append(i)
    }

    // MARK: Local sends

    public mutating func addLocal(id: String, text: String, attachments: [String], date: Date) {
        guard position(id) == nil else { return }
        append(ChatItem(id: id, content: .user(text: text, attachments: attachments, delivery: .sending), date: date))
    }

    public mutating func setDelivery(_ id: String, _ d: ChatItem.Delivery) {
        guard let i = position(id), case .user(let t, let a, _) = items[i].content else {
            return
        }
        items[i].content = .user(text: t, attachments: a, delivery: d)
    }

    public mutating func remove(_ id: String) { items.removeAll { $0.id == id } }
    public mutating func removePrompt(_ id: String) { prompts.removeAll { $0.id == id } }

    public mutating func add(_ p: PendingPrompt?) {
        guard let p else { return }
        prompts.removeAll { $0.id == p.id }
        prompts.append(p)
    }

    // MARK: Events

    /// Replayed and live events go through the same path; numbers already seen are ignored.
    public mutating func apply(_ e: GatewayEvent) { apply(e, at: .now) }

    /// Events that say how a chat stands, sent while it is running whether or not anything is happening.
    static let chatter: Set<String> = [
        "status.update", "session.info", "session.usage", "session.title", "session.control.update",
        "notification.show",
    ]

    /// An event that happened earlier, fetched to catch up. It changes what is shown, not when the chat was last heard
    /// from: a turn replayed on opening could otherwise look busy for minutes after it went silent.
    public mutating func replay(_ e: GatewayEvent) {
        let heard = lastActivity
        let doubt = unsure
        apply(e, at: .now)
        lastActivity = heard
        unsure = doubt
    }

    /// Puts the running turn's latest events on top of a chat that was just read whole. That chat already holds every
    /// message Hermes finished, so only what isn't there is added: most of all, the answer it is in the middle of.
    public mutating func replayTurn(_ events: [GatewayEvent]) {
        let edges: Set<String> = ["message.start", "message.interim", "tool.start"]
        // In a long turn its beginning can be out of reach. The first step after that is a clean place to begin.
        let begin =
            events.lastIndex { $0.type == "message.start" } ?? events.firstIndex { edges.contains($0.type) }
        guard let begin else { return }
        let have = items.reversed().prefix { if case .user = $0.content { false } else { true } }
            .compactMap { i -> String? in if case .assistant(let t, _) = i.content { t } else { nil } }
        var part: [GatewayEvent] = []
        func isNew(_ part: [GatewayEvent]) -> Bool {
            let t = part.compactMap { $0.payload["text"].string }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && !have.contains { $0.contains(t) }
        }
        for var e in events[begin...] {
            e.seq = nil
            switch e.type {
            case "message.delta": part.append(e)
            case let k where edges.contains(k) || k == "tool.complete":
                if isNew(part) { part.forEach { replay($0) } }
                part = []
                if k.hasPrefix("tool.") { replay(e) }
            default: break
            }
        }
        if isNew(part) { part.forEach { replay($0) } }
        // These happened at times nobody has said yet.
        unsure = isRunning
    }

    /// The app left the screen or lost the connection. What was true then may not be when it is back.
    public mutating func lookedAway() { if isRunning { unsure = true } }

    /// Everything missed has been read. With nobody to say when it happened, silence counts from now, and a clock that
    /// can't be right isn't shown.
    public mutating func caughtUp(at now: Date) {
        guard unsure else { return }
        unsure = false
        lastActivity = now
        phaseAt = nil
    }

    private mutating func phase(_ now: Date, said words: String? = nil) {
        phaseAt = now
        said = words
        hiddenThinking = false
    }

    /// The model is thinking or writing, so no step can still be running: Hermes runs steps between the model's
    /// turns, not during them. One that never said it ended is closed here, so it can't go on being "Reading files".
    private mutating func closeRunningSteps() {
        guard mayBeRunning else { return }
        mayBeRunning = false
        for i in items.indices.reversed() {
            if case .tool(var r) = items[i].content, r.state == .running {
                r.state = .done
                items[i].content = .tool(r)
            }
        }
    }

    public mutating func apply(_ e: GatewayEvent, at now: Date) {
        if !Self.chatter.contains(e.type) {
            lastActivity = now
            unsure = false
        }
        if let s = e.seq {
            if let ep = e.epoch, !epoch.isEmpty, ep != epoch {
                needsReplay = true
                return
            }
            if s <= lastSeq { return }
            if lastSeq > 0, s > lastSeq + 1 { needsReplay = true }
            lastSeq = s
            if epoch.isEmpty, let ep = e.epoch { epoch = ep }
        }
        if let g = e.generation, g > generation { generation = g }
        let p = e.payload
        switch e.type {
        case "message.start":
            phase(now)
            isRunning = true
            activity = "Thinking"
            turnStartedAt = .now
            round = 0
            hasThought = false
            agents.removeAll { !$0.isActive }
            endStream()
        case "message.delta": delta(p)
        case "message.interim":
            if !(p["already_streamed"].bool ?? false), let t = p["text"].string, !t.isEmpty {
                endStream()
                append(
                    ChatItem(id: "m\(e.seq ?? items.count)", content: .assistant(text: t, streaming: false), date: .now)
                )
            }
        case "message.complete": complete(p, seq: e.seq)
        case "agent.step":
            round = p["iteration"].int ?? round
            hasThought = false
        case "thinking.delta":
            // Also where Hermes says what it is waiting on: the model, a retry, a model loading. Said as Hermes says it.
            if isRunning, let s = p["text"].string, !s.isEmpty {
                if let w = HermesStatus.wait(s) {
                    if said != w { phaseAt = phaseAt ?? now }
                    activity = w
                    said = w
                } else if streamID == nil {
                    if said != nil || !hiddenThinking { phase(now) }
                    activity = "Thinking"
                    hiddenThinking = true
                    closeRunningSteps()
                }
            }
        case "reasoning.delta":
            if thoughtID == nil { phase(now) }
            closeRunningSteps()
            think(p, seq: e.seq)
        case "reasoning.available":
            // The whole thought once more, for models that don't send it bit by bit.
            if isRunning, !hasThought { think(p, seq: e.seq) }
            endThought()
        case "tool.generating":
            endStream()
            activity = Self.verb(p["name"].string ?? "")
        case "tool.start":
            phase(now)
            mayBeRunning = true
            endStream()
            hasThought = false
            let name = p["name"].string ?? "tool"
            activity = Self.verb(name)
            upsertTool(p["tool_id"].string ?? "\(e.seq ?? 0)") { run in
                run.name = name
                run.detail = Self.detail(p)
                run.state = .running
                if let w = BrowserSteps.words(tool: name, args: p["args"]) { run.says = [w.now, w.done] }
                if run.startedAt == nil {
                    run.startedAt = e.seq == nil ? .now : HermesDate.parse(p["started_at"]) ?? .now
                }
            }
            // The plan shows as soon as Hermes writes it, not when the write is confirmed.
            if ["todo", "todo_list"].contains(name), let list = p["args"]["todos"].array {
                todos = TodoItem.update(todos, with: .array(list), merge: p["args"]["merge"].bool ?? false)
            }
        case "tool.progress":
            let id = p["tool_id"].string ?? ""
            if position("t" + id) != nil {
                upsertTool(id) { run in
                    if let n = p["percent"].number { run.progress = min(1, max(0, n / 100)) }
                    if let m = p["message"].string { run.note = m }
                }
            }
            if let m = p["message"].string, !m.isEmpty { activity = m }
        case "tool.output_risk":
            let id = p["tool_id"].string ?? ""
            if let r = p["risk"].string, r != "none", r != "low", position("t" + id) != nil {
                let found = (p["findings"].array ?? []).compactMap(\.string).prefix(3).joined(separator: ", ")
                upsertTool(id) { $0.risk = found.isEmpty ? r : found }
            }
        case "browser.progress": if let m = p["message"].string, isRunning, !m.isEmpty { activity = m }
        case "subagent.spawn_requested", "subagent.start", "subagent.progress", "subagent.thinking", "subagent.tool",
            "subagent.complete":
            let id = AgentRun.key(p)
            if let i = agents.firstIndex(where: { $0.id == id }) {
                // A late frame must not bring a finished helper back to life.
                if agents[i].isActive || e.type == "subagent.complete" { agents[i].take(p, event: e.type) }
            } else if agents.count < 64 {
                var a = AgentRun(id: id, goal: p["goal"].string ?? "Helper")
                a.take(p, event: e.type)
                agents.append(a)
            }
        case "tool.complete":
            phase(now)
            let out =
                p["result_text"].string ?? p["result"].string ?? p["summary"].string
                ?? (p["result"].isNull ? "" : p["result"].display)
            let away = Self.turnedAway(p["result"]["error"].string ?? out)
            let failed = away == nil && (p["is_error"].bool ?? Self.looksFailed(out))
            upsertTool(p["tool_id"].string ?? "\(e.seq ?? 0)") { run in
                run.turnedAway = away
                run.name = p["name"].string ?? run.name
                if run.detail.isEmpty { run.detail = Self.detail(p) }
                run.output = WorkSubject.plain(String(out.prefix(20_000)))
                run.state = failed ? .failed : .done
                run.progress = nil
                run.seconds = p["duration_s"].number
                run.diff = p["inline_diff"].string.map(WorkSubject.diff)
                run.imagePath = p["image_path"].string
            }
            trimOldOutput(p["tool_id"].string ?? "\(e.seq ?? 0)")
            if let t = p["todos"].array { todos = TodoItem.update(todos, with: .array(t), merge: false) }
            activity = "Thinking"
        case "todo.updated": todos = TodoItem.update(todos, with: p["todos"], merge: false)
        case "approval.request", "clarify.request":
            add(PendingPrompt(prompt: p))
            activity = e.type == "approval.request" ? "Waiting for your approval" : "Waiting for your answer"
        case "approval.settled", "clarify.settled", "approval.cancelled":
            if let id = p["prompt_id"].string { removePrompt(id) }
        case "approval.cancelled":
            let gone = Set((p["request_ids"].array ?? []).compactMap(\.string))
            prompts.removeAll { gone.contains($0.id) }
        case "request.cancel":
            if let id = p["id"].string { removePrompt(id) }
        case "session.info":
            if let m = p["model"].string, !m.isEmpty { model = m }
            if let r = p["running"].bool {
                isRunning = r
                if !r { activity = "" }
            }
            if let t = p["title"].string, !t.isEmpty { title = t }
            takeSettings(p)
            notePending(p["pending"])
        case "session.title": if let t = p["title"].string { title = t }
        case "session.usage":
            let used = p["context_tokens"].number ?? 0
            let cap = p["context_length"].number ?? 0
            if cap > 0, used > 0 { contextPercent = min(100, (used / cap * 100).rounded().clampedInt) }
            if let s = p["tokens_per_s"].number, s > 0 { tokensPerSecond = s }
        case "status.update": status(p, seq: e.seq)
        case "moa.progress", "moa.phase", "moa.aggregating":
            let n = p["refs_done"].int
            let all = p["refs_total"].int
            if let n, let all, n < all {
                activity = "Comparing models, \(n) of \(all)"
            } else {
                activity = "Combining the answers"
            }
        case "session.control.update": standing = Self.standing(p["control"])
        case "btw.complete":
            aside(
                p["question"].string.map { "Side question: \($0)" } ?? "Side question", p,
                "bubble.left.and.bubble.right", e.seq)
        case "background.complete": aside("Background task finished", p, "moon.stars", e.seq)
        case "review.summary": aside("Learned from this", p, "brain.head.profile", e.seq)
        case "preview.open":
            if let u = p["url"].string, !u.isEmpty {
                aside(
                    p["label"].string.flatMap { $0.isEmpty ? nil : $0 } ?? "Opened", ["text": .string(u)], "safari",
                    e.seq)
            }
        case "agent.print":
            // A line Hermes printed while it works, often what it is waiting on.
            if isRunning, let s = p["text"].string, !s.isEmpty {
                activity = HermesStatus.wait(s) ?? HermesStatus.strip(s)
                if said != activity { phase(now, said: activity) }
            }
        case "notice":
            if let m = p["message"].string ?? p["text"].string, !m.isEmpty {
                append(
                    ChatItem(
                        id: "nt\(e.seq ?? items.count)", content: .notice(HermesStatus.strip(m), isError: false),
                        date: .now))
            }
        case "plugin.card":
            if let m = p["text"].string, !m.isEmpty {
                aside("Note from a plugin", ["text": .string(m)], "puzzlepiece.extension", e.seq)
            }
        case "session.resume_progress":
            if p["status"].string == "running" || p["status"].string == "started" { activity = "Opening the chat" }
        case "session.reclaimed":
            needsReplay = true
            append(
                ChatItem(
                    id: "rc\(e.seq ?? items.count)",
                    content: .notice(
                        "Hermes closed this chat on the computer while it was idle. It opens again as it was.",
                        isError: false),
                    date: .now))
        case "free_tier.challenge", "billing.step_up.verification":
            append(
                ChatItem(
                    id: "fc\(e.seq ?? items.count)",
                    content: .notice(
                        "Hermes needs you to finish a sign-in check on your computer before it can go on.",
                        isError: true),
                    date: .now))
        case "connection.request":
            append(
                ChatItem(
                    id: "cr\(e.seq ?? items.count)",
                    content: .notice(
                        HermesStatus.strip(
                            p["message"].string ?? p["text"].string
                                ?? "Hermes wants to connect an app. Finish it on your computer."), isError: false),
                    date: .now))
        case "moa.reference":
            if let n = p["index"].int, let all = p["count"].int { activity = "Comparing models, \(n) of \(all)" }
        case "notification.show":
            if let t = p["text"].string, !t.isEmpty, ["warning", "error", "critical"].contains(p["level"].string ?? "")
            {
                append(
                    ChatItem(
                        id: "n\(e.seq ?? items.count)", content: .notice(t, isError: p["level"].string != "warning"),
                        date: .now))
            }
        case "error":
            append(
                ChatItem(
                    id: "e\(e.seq ?? items.count)",
                    content: .notice(
                        p["message"].string.map { HermesStatus.modelError($0) ?? $0 } ?? "Something went wrong.",
                        isError: true), date: .now))
        default: break
        }
    }

    public mutating func replayed(upTo seq: Int, epoch e: String) {
        lastSeq = max(lastSeq, seq)
        epoch = e
        needsReplay = false
    }

    /// A task can run for hours. What its older steps printed is cut short so the phone's memory isn't filled by it;
    /// opening the chat again brings it back.
    private mutating func trimOldOutput(_ id: String) {
        guard finished.last != id else { return }
        finished.append(id)
        guard finished.count > 80 else { return }
        let old = "t" + finished.removeFirst()
        guard let i = position(old), case .tool(var run) = items[i].content,
            run.output.utf8.count > 2000
        else { return }
        run.output = String(run.output.prefix(2000)) + "…"
        items[i].content = .tool(run)
    }

    private mutating func notePending(_ v: JSONValue) {
        guard let rows = v.array else { return }
        for r in rows {
            guard let id = r["input_id"].string else { continue }
            let queued = r["status"].string == "queued"
            if position(id) != nil {
                setDelivery(id, queued ? .queued : .sent)
            } else if let t = r["text"].string, !t.isEmpty {
                if let note = Self.selfNote(t, id: id, date: .now) {
                    append(note)
                    continue
                }
                let (body, files) = Self.splitAttachments(t)
                append(
                    ChatItem(
                        id: id, content: .user(text: body, attachments: files, delivery: queued ? .queued : .sent),
                        date: .now))
            }
        }
    }

    private mutating func takeSettings(_ v: JSONValue) {
        if let e = v["reasoning_effort"].string { effort = e }
        if let y = v["yolo"].bool { allowsAll = y }
        if let m = v["approval_mode"].string, ["manual", "smart", "off"].contains(m) { approvalMode = m }
        if let f = v["fast"].bool { fast = f }
    }

    private mutating func think(_ p: JSONValue, seq: Int?) {
        guard let text = p["text"].string, !text.isEmpty else { return }
        hasThought = true
        isRunning = true
        if streamID == nil { activity = "Thinking" }
        if let id = thoughtID, let i = position(id),
            case .thought(let t, _) = items[i].content
        {
            items[i].content = .thought(String((t + text).suffix(40_000)), streaming: true)
            return
        }
        endStream()
        let id = "th" + (seq.map { "s\($0)" } ?? "\(items.count)")
        thoughtID = id
        append(ChatItem(id: id, content: .thought(text, streaming: true), date: .now))
    }

    private mutating func endThought() {
        if let id = thoughtID, let i = position(id),
            case .thought(let t, _) = items[i].content
        {
            items[i].content = .thought(t.trimmingCharacters(in: .whitespacesAndNewlines), streaming: false)
        }
        thoughtID = nil
    }

    private mutating func status(_ p: JSONValue, seq: Int?) {
        let text = WorkSubject.plain(p["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch p["kind"].string {
        case "compacting", "compressing": activity = "Making room by summarizing earlier messages"
        case "compacted", "ready":
            if !isRunning { activity = "" }
            if p["kind"].string == "compacted", !text.isEmpty {
                append(ChatItem(id: "st\(seq ?? items.count)", content: .notice(text, isError: false), date: .now))
            }
        case "fallback":
            if !text.isEmpty {
                append(ChatItem(id: "st\(seq ?? items.count)", content: .notice(text, isError: false), date: .now))
            }
        default:
            if isRunning, !text.isEmpty {
                activity = HermesStatus.wait(text) ?? HermesStatus.strip(text)
                if said != activity { phaseAt = .now }
                said = activity
            }
        }
    }

    private mutating func aside(_ title: String, _ p: JSONValue, _ symbol: String, _ seq: Int?) {
        let text = WorkSubject.plain(p["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Hermes decorates these for a terminal.
        let clean = text.drop { !$0.isLetter && !$0.isNumber && $0 != "#" && $0 != "-" && $0 != "*" && $0 != "`" }
        append(
            ChatItem(
                id: "as\(p["task_id"].string ?? "")\(seq ?? items.count)",
                content: .aside(title: title, text: String(clean.isEmpty ? Substring(text) : clean), symbol: symbol),
                date: .now))
    }

    // MARK: Commands

    public mutating func addCommand(id: String, _ text: String) {
        append(ChatItem(id: id, content: .command(text, output: nil), date: .now))
    }

    public mutating func finishCommand(_ id: String, output: String) {
        guard let i = position(id), case .command(let c, _) = items[i].content else {
            return
        }
        items[i].content = .command(c, output: output)
    }

    /// The helpers Hermes says this chat has now. Events only tell a phone about helpers that started while it
    /// was listening, so this is asked when a chat opens and again while any of them works.
    public mutating func join(_ rows: [JSONValue]) {
        let listed = Set(rows.map(AgentRun.key))
        for r in rows {
            let id = AgentRun.key(r)
            if let i = agents.firstIndex(where: { $0.id == id }) {
                if agents[i].isActive { agents[i].take(r, event: "") }
            } else if agents.count < 64 {
                var a = AgentRun(id: id, goal: r["goal"].string ?? "Helper")
                a.take(r, event: "")
                if a.isActive { agents.append(a) }
            }
        }
        // One this phone still shows as working, which Hermes no longer lists, has ended without a word reaching here.
        for i in agents.indices where agents[i].isActive && !listed.contains(agents[i].id) {
            agents[i].state = .done
            agents[i].tool = ""
        }
    }

    /// What a snapshot taken without its messages says is waiting. Returns false when what this phone holds
    /// can no longer be trusted and the whole chat should be read again.
    public mutating func refresh(from v: JSONValue, openRequests: [String]? = nil) -> Bool {
        if let e = v["replay_epoch"].string, !epoch.isEmpty, e != epoch { return false }
        if v["prompts"].array != nil {
            let waiting = (v["prompts"].array ?? []).compactMap(PendingPrompt.init(prompt:))
            prompts.removeAll { p in
                if case .prompt = p.route { return !waiting.contains { $0.id == p.id } }
                return false
            }
            for p in waiting where !prompts.contains(where: { $0.id == p.id }) { prompts.append(p) }
        }
        if let open = openRequests {
            prompts.removeAll { p in
                if case .request = p.route { return !open.contains(p.id) }
                return false
            }
        }
        if let running = v["running"].bool, running != isRunning { return false }
        return true
    }

    /// Steps since the last thing the person said.
    public var steps: [ToolRun] {
        var out: [ToolRun] = []
        for i in items.reversed() {
            if case .user = i.content { break }
            if case .tool(let r) = i.content { out.append(r) }
        }
        return out.reversed()
    }

    /// What the plugin on the computer says about this chat: whether a step or a call to the model is under way,
    /// and how long since it last saw anything. Hermes at work is activity even when it sends the phone nothing.
    public mutating func heardFromComputer(busy: Bool, quietFor: TimeInterval, at now: Date, status: String = "") {
        guard isRunning else { return }
        let began = now.addingTimeInterval(-max(0, quietFor))
        let seen = busy ? now : began
        if lastActivity.map({ seen > $0 }) ?? true { lastActivity = seen }
        lowMemory = status.contains("out of memory")
        // What is happening now began when the computer says it did, not when this phone last heard of something.
        guard unsure || phaseAt == nil else { return }
        unsure = false
        phaseAt = began
        if let i = items.lastIndex(where: {
            if case .tool(let r) = $0.content { r.state == .running } else { false }
        }), case .tool(var r) = items[i].content {
            r.startedAt = began
            items[i].content = .tool(r)
        }
    }

    /// What is happening between steps, said the way Hermes's own window says it: what Hermes said, the thought
    /// it is having, or how long the model has been at it, by the same rules and in the same words.
    public func between(now: Date) -> String {
        if streamID != nil { return "Writing the answer" }
        if let said {
            let s = HermesStatus.afterWait(said, waited: saidAt.map { now.timeIntervalSince($0) } ?? 0)
            return lowMemory ? HermesStatus.lowMemory(s) : s
        }
        if let id = thoughtID, let i = position(id),
            case .thought(let t, true) = items[i].content
        {
            let line = t.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return line.isEmpty ? "Thinking" : "Thinking · " + String(line.suffix(60))
        }
        let elapsed = now.timeIntervalSince(phaseAt ?? now)
        let name = Self.modelName(model)
        if hiddenThinking { return elapsed >= 25 ? "Still thinking" : "Thinking" }
        if elapsed >= 45 {
            return name.isEmpty ? "Taking longer than usual" : "Waiting for \(name) · taking longer than usual"
        }
        let turn = items.reversed().prefix { if case .user = $0.content { false } else { true } }
        let lastTool =
            turn.first { if case .thought = $0.content { false } else { true } }.map {
                if case .tool(let r) = $0.content { r.state != .running } else { false }
            } ?? false
        if turn.isEmpty || !turn.contains(where: { if case .thought = $0.content { false } else { true } }) {
            if elapsed >= 10, !name.isEmpty { return "Waiting for \(name) · first token" }
            return name.isEmpty ? "Waiting for response" : "Waiting for \(name)"
        }
        if lastTool, elapsed < 25 { return "Reviewing tool output" }
        return name.isEmpty ? "Continuing…" : "Continuing with \(name)"
    }

    /// A model's id as a person would say it: "Qwen4-35B-A3B-Uncensored-oQ4e-mtp" is "Qwen4 35B". What follows the size
    /// is how the file was packed, and belongs in the list of models.
    public static func modelName(_ id: String) -> String {
        let last = id.split(separator: "/").last.map(String.init) ?? id
        let all = last.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        var kept: [String] = []
        for w in all {
            if w.lowercased().wholeMatch(of: /gguf|mlx|awq|gptq|bnb|mtp|[a-z]?q\d\w*|\d+bit|fp\d+|bf\d+/) != nil {
                break
            }
            kept.append(w)
            if w.wholeMatch(of: /\d+(?:\.\d+)?[bB]/) != nil { break }
        }
        return (kept.isEmpty ? all : kept).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The words Hermes said before its plan in this turn, first sentence only: what it is about to do.
    public var planIntro: String? {
        for i in items.reversed() {
            switch i.content {
            case .user: return nil
            case .assistant(let text, _):
                let line = WorkSubject.line(text)
                guard !line.isEmpty else { continue }
                let end = line.firstIndex { ".!?:".contains($0) }.map { line.index(after: $0) } ?? line.endIndex
                return String(String(line[..<end]).prefix(160))
            default: continue
            }
        }
        return nil
    }

    /// Why Hermes wants to run something: what it wrote on the script, what it said just before, or what was asked.
    public func why(_ command: String) -> String? {
        if let s = CommandExplainer.purpose(command) ?? askedAfter { return "Why: \(s)" }
        for i in items.reversed() {
            if case .user(let text, _, _) = i.content {
                let line = WorkSubject.line(text)
                return line.isEmpty ? nil : "You asked: \(HumanText.shorten(line, to: 120))"
            }
        }
        return nil
    }

    /// Why Hermes is asking, in its own words: what it last said in this turn before it stopped to ask.
    public var askedAfter: String? {
        for i in items.reversed() {
            switch i.content {
            case .user: return nil
            case .assistant(let text, _):
                let line = WorkSubject.line(text)
                if !line.isEmpty { return HumanText.shorten(line, to: 200) }
            default: continue
            }
        }
        return nil
    }

    /// Hermes is waiting to ask the model again.
    public var isRetrying: Bool { isRunning && streamID == nil && said?.contains("retrying") == true }

    /// The thought under way is on screen, in its own row.
    private var thinksAloud: Bool {
        guard said == nil, streamID == nil, let id = thoughtID, let i = position(id),
            case .thought(let t, true) = items[i].content
        else { return false }
        return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var live: LiveStatus? {
        guard isRunning || !prompts.isEmpty else { return nil }
        let s = steps
        if unsure, prompts.isEmpty {
            return LiveStatus(
                kind: nil, text: "Catching up…", steps: s.count, startedAt: nil,
                helpers: agents.filter(\.isActive).count,
                planDone: todos.filter { $0.status == "completed" }.count, planTotal: todos.count, waiting: false)
        }
        let current = s.last { $0.state == .running }
        return LiveStatus(
            kind: current?.kind,
            text: !prompts.isEmpty
                ? "Waiting for you"
                : current?.headline ?? between(now: .now),
            steps: s.count, startedAt: turnStartedAt, helpers: agents.filter(\.isActive).count,
            planDone: todos.filter { $0.status == "completed" }.count, planTotal: todos.count,
            waiting: !prompts.isEmpty,
            planNow: (todos.first(where: \.isCurrent) ?? todos.first { !$0.isDone && !$0.isSkipped })?.text,
            stepStartedAt: current?.startedAt ?? phaseAt, thoughtShown: current == nil && thinksAloud
        )
    }

    private mutating func delta(_ p: JSONValue) {
        guard let text = p["text"].string, !text.isEmpty else { return }
        endThought()
        isRunning = true
        activity = ""
        let id = "a" + (p["turn_id"].string ?? "live") + ".\(p["segment"].int ?? 0)"
        if id != streamID {
            endStream()
            closeRunningSteps()
            phaseAt = .now
            said = nil
            hiddenThinking = false
            streamID = id
            if let i = position(id), case .assistant(let t, _) = items[i].content {
                streamScalars = t.unicodeScalars.count
            } else {
                streamScalars = 0
                append(ChatItem(id: id, content: .assistant(text: "", streaming: true), date: .now))
            }
        }
        guard let i = position(id), case .assistant(var t, _) = items[i].content else {
            return
        }
        var add = Substring(text)
        if let off = p["offset"].int {
            // Offsets count Unicode scalars. An overlap is a repeat; a hole means earlier text is still on its way.
            if off < streamScalars {
                add = Substring(String(String.UnicodeScalarView(text.unicodeScalars.dropFirst(streamScalars - off))))
            } else if off > streamScalars {
                streamScalars = off
            }
        }
        guard !add.isEmpty else { return }
        t += add
        streamScalars += add.unicodeScalars.count
        items[i].content = .assistant(text: t, streaming: true)
    }

    private mutating func endStream() {
        endThought()
        if let id = streamID, let i = position(id),
            case .assistant(let t, _) = items[i].content
        {
            if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.remove(at: i)
            } else {
                items[i].content = .assistant(text: t, streaming: false)
            }
        }
        streamID = nil
        streamScalars = 0
    }

    private mutating func complete(_ p: JSONValue, seq: Int?) {
        var final = (p["text"].string ?? Self.flatten(p["text"])).trimmingCharacters(in: .whitespacesAndNewlines)
        let status = p["status"].string ?? ""
        if status == "interrupted", HermesStatus.isStopNote(final) { final = "" }
        // A failure is said once, in plain words, and never as if it were the answer.
        var trouble: String?
        if status == "error" || status == "failed" {
            let why = p["error"].string ?? p["failure_reason"].string ?? ""
            let known = HermesStatus.failedTurn(final)
            if known != nil { final = "" }
            trouble =
                HermesStatus.modelError(why) ?? known.flatMap { $0 == HermesStatus.stopped ? nil : $0 }
                ?? HermesStatus.failedTurn(why) ?? known ?? (why.isEmpty ? HermesStatus.stopped : why)
        }
        if !final.isEmpty {
            if let id = streamID, let i = position(id) {
                items[i].content = .assistant(text: final, streaming: false)
                items[i].date = .now  // when it was finished, so the turn's length includes writing the answer
            } else if let last = answerToLastQuestion, last.trimmingCharacters(in: .whitespacesAndNewlines) == final {
                // Already shown.
            } else {
                append(
                    ChatItem(
                        id: "m\(seq ?? items.count)", content: .assistant(text: final, streaming: false), date: .now))
            }
            streamID = nil
            streamScalars = 0
        } else {
            endStream()
        }
        endThought()
        isRunning = false
        activity = ""
        turnStartedAt = nil
        round = 0
        // A finished turn can't be waiting for an answer any more.
        prompts.removeAll {
            if case .prompt(let g) = $0.route { return g <= generation }
            return false
        }
        for i in items.indices {
            if case .tool(var r) = items[i].content, r.state == .running {
                r.state = .done
                items[i].content = .tool(r)
            }
        }
        if status == "interrupted" {
            append(ChatItem(id: "s\(seq ?? items.count)", content: .notice("Stopped", isError: false), date: .now))
        } else if let trouble {
            append(ChatItem(id: "s\(seq ?? items.count)", content: .notice(trouble, isError: true), date: .now))
        }
    }

    /// Only since the last question: the same short answer can be right twice.
    private var answerToLastQuestion: String? {
        for i in items.reversed() {
            switch i.content {
            case .assistant(let t, _): return t
            case .user(_, _, .sent): return nil
            default: continue
            }
        }
        return nil
    }

    private mutating func upsertTool(_ id: String, _ change: (inout ToolRun) -> Void) {
        let key = "t" + id
        if let i = position(key), case .tool(var r) = items[i].content {
            change(&r)
            items[i].content = .tool(r)
        } else {
            var r = ToolRun(name: "tool", detail: "")
            change(&r)
            append(ChatItem(id: key, content: .tool(r), date: .now))
        }
    }

    public static func verb(_ tool: String) -> String {
        if tool.isEmpty { return "Working" }
        let k = WorkKind(tool: tool)
        return k == .other ? "Using " + tool.replacingOccurrences(of: "_", with: " ") : k.now
    }
}

extension Array where Element == ChatItem {
    /// The finished replies to the message that was just said, and nothing from before it. A spoken conversation
    /// reads these aloud, so an older answer must never be among them.
    public func replies(to said: String) -> [ChatItem] {
        let said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let asked = lastIndex(where: {
                if case .user(let t, _, _) = $0.content {
                    return t.trimmingCharacters(in: .whitespacesAndNewlines) == said
                }
                return false
            })
        else { return [] }
        return self[(asked + 1)...].filter {
            guard case .assistant(let t, let streaming) = $0.content else { return false }
            return !streaming && !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

extension Transcript {
    /// What Hermes said last, for quoting.
    public var lastAnswer: String {
        for i in items.reversed() { if case .assistant(let t, _) = i.content, !t.isEmpty { return t } }
        return ""
    }
}

extension Transcript {
    /// Quiet this long while said to be running, a turn is called what it is. Helpers think longer between steps.
    public static let quietAfter: TimeInterval = 120

    private func quiet(_ now: Date) -> TimeInterval { lastActivity.map { now.timeIntervalSince($0) } ?? 0 }
    /// How long since anything came from the computer for this chat.
    public func quietFor(now: Date = .now) -> TimeInterval { quiet(now) }

    /// Said to be running, with nothing from the computer for two minutes.
    public func isStalled(now: Date = .now) -> Bool { isRunning && !unsure && quiet(now) > Self.quietAfter }

    /// How long a chat said to be running has gone without a word from the computer, once that is past the limit.
    public func silentFor(now: Date = .now) -> TimeInterval? { isStalled(now: now) ? quiet(now) : nil }

    /// Working on the reply, or with helpers still out that were heard from lately. A chat is done when neither is.
    public var isBusy: Bool { isBusy(now: .now) }
    public func isBusy(now: Date) -> Bool {
        // A helper can be killed with no word, and then nothing ever says it ended. Silent this long, it isn't
        // counted as working; if it was only busy, its next message brings it back.
        isRunning || agents.contains(where: \.isActive) && quiet(now) < Self.quietAfter
    }

    /// What the app says a running chat is doing. Never "working" for a turn that has gone silent.
    public func workingText(now: Date = .now) -> String {
        if isStalled(now: now) { return "No activity for \(Int((quiet(now) / 60).rounded())) min" }
        return live?.text ?? "Working"
    }

    /// What the Lock Screen card says.
    public var cardStatus: String { cardStatus(now: .now) }
    public func cardStatus(now: Date) -> String {
        if isRunning {
            if !prompts.isEmpty { return "Waiting for you" }
            if isStalled(now: now) { return workingText(now: now) }
            // The same few words the computer sends while the phone is locked: what kind of step, never its details.
            if let r = steps.last(where: { $0.state == .running }) {
                return WorkKind.glance(tool: r.name, action: r.detail)
            }
            // The thought itself stays off the Lock Screen.
            let b = between(now: now)
            return b.hasPrefix("Thinking · ") ? "Thinking" : b
        }
        let n = agents.filter(\.isActive).count
        if n > 0, isBusy(now: now) { return n == 1 ? "1 helper working" : "\(n) helpers working" }
        if n > 0 { return "No activity for \(Int((quiet(now) / 60).rounded())) min" }
        return "Done"
    }
}
