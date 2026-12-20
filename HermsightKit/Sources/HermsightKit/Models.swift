import Foundation

public struct SessionRow: Identifiable, Hashable, Sendable, Codable {
    public var id: String, title: String, preview: String, model: String, source: String
    public var messageCount: Int, isActive: Bool, pinned: Bool, archived: Bool, unread: Bool
    public var lastActive: Date
    public var revision: Int?, generation: Int?

    public init?(_ v: JSONValue) {
        guard let id = v["id"].string ?? v["session_id"].string, !id.isEmpty else { return nil }
        self.id = id
        let t = v["title"].string ?? ""
        let p = v["preview"].string ?? v["last_reply"].string ?? ""
        title = Self.clean(t.isEmpty ? p : t)
        preview = Self.clean(p)
        model = v["model"].string ?? ""
        source = v["source"].string ?? ""
        messageCount = v["message_count"].int ?? 0
        isActive = v["is_active"].bool ?? v["running"].bool ?? false
        pinned = v["pinned"].bool ?? false
        archived = v["archived"].bool ?? false
        unread = v["unread"].bool ?? false
        lastActive =
            HermesDate.parse(v["last_active"]) ?? HermesDate.parse(v["last_activity_at"]) ?? HermesDate.parse(
                v["last_active_at"])
            ?? HermesDate.parse(v["started_at"]) ?? .distantPast
        revision = v["runtime_revision"].int
        generation = v["runtime_generation"].int
        if title.isEmpty { title = "New chat" }
    }

    /// A chat Hermes made to run a scheduled job. It belongs with that job's results, not with the person's chats.
    public var isScheduledRun: Bool { source == "cron" || scheduledJobID != nil }

    /// Hermes names a run's chat cron_<job id>_<yyyymmdd>_<hhmmss>.
    public var scheduledJobID: String? { Self.scheduledJobID(of: id) }

    public static func scheduledJobID(of id: String) -> String? {
        guard id.hasPrefix("cron_") else { return nil }
        let parts = id.dropFirst(5).split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[parts.count - 2].count == 8, parts[parts.count - 1].count == 6,
            parts.suffix(2).allSatisfy({ $0.allSatisfy(\.isNumber) })
        else { return nil }
        let job = parts.dropLast(2).joined(separator: "_")
        return job.isEmpty ? nil : job
    }

    /// Auto-titles sometimes arrive as raw Markdown.
    public static func clean(_ s: String) -> String {
        let s = ScheduledPrompt.strip(s)
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.trimmingCharacters(in: CharacterSet(charactersIn: "#*_` ").union(.whitespaces))
    }
}

public struct SearchHit: Identifiable, Hashable, Sendable {
    public var id: String, sessionID: String, title: String, snippet: String
    public init?(_ v: JSONValue) {
        guard let s = v["session_id"].string ?? v["id"].string else { return nil }
        sessionID = s
        title = SessionRow.clean(v["title"].string ?? v["session_title"].string ?? "Chat")
        snippet = (v["snippet"].string ?? v["preview"].string ?? "")
            .replacingOccurrences(of: ">>>", with: "")
            .replacingOccurrences(of: "<<<", with: "")
        id = s + "#" + (v["message_id"].display.isEmpty ? snippet : v["message_id"].display)
    }
}

public struct FileEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var name: String, path: String, isDirectory: Bool, size: Int, modified: Date?

    public init(name: String, path: String) {
        self.name = name
        self.path = path
        isDirectory = false
        size = 0
    }

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string, let p = v["path"].string else { return nil }
        name = n
        path = p
        isDirectory = v["is_directory"].bool ?? v["isDirectory"].bool ?? false
        size = v["size"].int ?? 0
        modified = HermesDate.parse(v["mtime"])
    }
}

public struct CronJob: Identifiable, Hashable, Sendable {
    public var id: String, name: String, prompt: String, schedule: String, state: String
    public var enabled: Bool, nextRun: Date?, lastRun: Date?, lastStatus: String, lastError: String, failureStreak: Int
    public var isPaused: Bool { !enabled || state == "paused" }
    public var isRunning: Bool { state == "running" }
    public var failing: Bool {
        !lastError.isEmpty || failureStreak > 0 || lastStatus == "error" || lastStatus == "failed"
    }

    public init?(_ v: JSONValue) {
        guard let id = v["id"].string else { return nil }
        self.id = id
        prompt = v["prompt"].string ?? ""
        let n = v["name"].string ?? ""
        name = n.isEmpty ? String(prompt.prefix(40)) : n
        schedule = v["schedule_display"].string ?? v["schedule"]["display"].string ?? v["schedule"].string ?? ""
        state = v["state"].string ?? ""
        enabled = v["enabled"].bool ?? true
        nextRun = HermesDate.parse(v["next_run_at"])
        lastRun = HermesDate.parse(v["last_run_at"])
        lastStatus = v["last_status"].string ?? ""
        lastError = v["last_error"].string ?? ""
        failureStreak = v["failure_streak"].int ?? 0
    }
}

extension CronJob {
    /// For the sample data: what Hermes would answer.
    public init(sample id: String, name: String, prompt: String, schedule: String, paused: Bool = false) {
        self.init([
            "id": .string(id), "name": .string(name), "prompt": .string(prompt), "schedule": .string(schedule),
            "enabled": .bool(!paused),
        ])!
    }

    /// "every 180m" and simple cron lines in plain words; anything else as Hermes wrote it.
    public var scheduleText: String { Self.describe(schedule) }
    static func describe(_ s: String) -> String {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("every "), let unit = t.last, let n = Int(t.dropFirst(6).dropLast()), (1...100_000).contains(n) {
            let m = unit == "m" ? n : unit == "h" ? n * 60 : unit == "d" ? n * 1440 : 0
            func say(_ n: Int, _ one: String) -> String { n == 1 ? "Every \(one)" : "Every \(n) \(one)s" }
            if m > 0 {
                return m % 1440 == 0 ? say(m / 1440, "day") : m % 60 == 0 ? say(m / 60, "hour") : say(m, "minute")
            }
        }
        let p = t.split(separator: " ").map(String.init)
        if p.count == 5, let min = Int(p[0]), let h = Int(p[1]),
            (0..<24).contains(h), (0..<60).contains(min), p[2] == "*", p[3] == "*"
        {
            let time =
                Calendar.current.date(from: DateComponents(hour: h, minute: min))?.formatted(
                    date: .omitted, time: .shortened) ?? "\(h):\(min)"
            if p[4] == "*" { return "Daily at \(time)" }
            if p[4] == "1-5" { return "Weekdays at \(time)" }
            if let d = Int(p[4]), (0...7).contains(d) { return "\(Calendar.current.weekdaySymbols[d % 7])s at \(time)" }
        }
        return s
    }
}

public struct CronRun: Identifiable, Hashable, Sendable {
    public var id: String, status: String, title: String, startedAt: Date?, sessionID: String?
    public init?(_ v: JSONValue) {
        guard let i = v["id"].string ?? v["session_id"].string ?? v["run_id"].string else { return nil }
        id = i
        sessionID = v["session_id"].string ?? v["id"].string
        status = v["status"].string ?? v["end_reason"].string ?? ""
        title = SessionRow.clean(v["title"].string ?? v["preview"].string ?? "Run")
        startedAt = HermesDate.parse(v["started_at"]) ?? HermesDate.parse(v["ran_at"])
    }
}

public struct SkillRow: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String, summary: String, category: String, enabled: Bool
    public init?(_ v: JSONValue) {
        guard let n = v["name"].string else { return nil }
        name = n
        summary = v["description"].string ?? ""
        category = v["category"].string ?? "other"
        enabled = v["enabled"].bool ?? true
    }
}

public struct ModelChoice: Identifiable, Hashable, Sendable {
    public var id: String { provider + "/" + model }
    public var provider: String, providerName: String, model: String
    public static func parse(_ v: JSONValue) -> [ModelChoice] {
        (v["providers"].array ?? []).filter { $0["authenticated"].bool ?? true }.flatMap { p in
            (p["models"].array ?? []).compactMap { m in
                (m.string ?? m["id"].string)
                    .map {
                        ModelChoice(provider: p["slug"].string ?? "", providerName: p["name"].string ?? "", model: $0)
                    }
            }
        }
    }
}

/// A thing that happened on the computer while the phone may not have been listening.
public struct InboxEvent: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable {
        case done, failed, stopped, approval, question, cron, board, note, test
    }
    public var id: String, kind: Kind, title: String, body: String, sessionID: String?, boardID: String?, date: Date
    /// The scheduled job this came from, and whether the computer kept more of the result than the alert holds.
    public var jobID: String?, more: Bool?
    /// Set by the computer when Hermes is waiting for an answer to this.
    public var asks: Bool?
    /// Set by the computer: the run said what the last one said, or it only keeps a board current.
    public var same: Bool?, silent: Bool?
    public init(
        id: String, kind: Kind, title: String, body: String, sessionID: String? = nil, boardID: String? = nil,
        jobID: String? = nil, more: Bool? = nil, asks: Bool? = nil, date: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.sessionID = sessionID
        self.boardID = boardID
        self.jobID = jobID
        self.more = more
        self.asks = asks
        self.date = date
    }

    /// Where the computer keeps the whole of a result. Nothing for an id that isn't plainly one: it becomes part of
    /// a path there.
    public var wholePath: String? {
        guard more == true, !id.isEmpty, id.count <= 64, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        return "~/.hermes/hermsight/results/\(id).md"
    }

    /// Leads somewhere of its own: a chat or a board. Anything else is read where it is.
    public var opensElsewhere: Bool { sessionID != nil || boardID != nil }

    public init?(_ v: JSONValue) {
        guard let id = v["id"].string, let k = v["kind"].string.flatMap(Kind.init(rawValue:)),
            let d = HermesDate.parse(v["ts"])
        else { return nil }
        self.init(
            id: id, kind: k, title: v["title"].string ?? "Hermes", body: v["body"].string ?? "",
            sessionID: v["session_id"].string, boardID: v["board_id"].string, jobID: v["job_id"].string,
            more: v["more"].bool, asks: v["ask"].bool, date: d)
        same = v["same"].bool
        silent = v["silent"].bool
    }

    /// A scheduled check that found nothing new. Shown folded into one line, never one row each.
    public var isRoutine: Bool { kind == .cron && (same == true || silent == true) && !asksForReply }

    /// What the Today badge counts: something only the person can act on.
    public var needsYou: Bool {
        switch kind {
        case .failed, .question: true
        case .approval: !isExpired()
        default: asksForReply
        }
    }

    /// The log is JSON Lines; a torn last line is skipped, not fatal.
    public static func parseLog(_ text: String) -> [InboxEvent] {
        text.split(whereSeparator: \.isNewline)
            .compactMap { (try? JSONValue.parse(String($0))).flatMap(InboxEvent.init) }
    }
}

/// What Hermes tells itself before a scheduled job's own words: how to deliver, when to stay silent, the time.
/// None of it is for the person.
public enum ScheduledPrompt {
    public static func isInstructions(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("[IMPORTANT: You are running as a scheduled cron job") || t.hasPrefix("[CURRENT RUN TIME:")
    }

    /// The job's own words, with the bracketed notes Hermes puts first taken away. A note cut short, as in a preview,
    /// leaves nothing.
    public static func strip(_ text: String) -> String {
        var rest = Substring(text)
        while true {
            rest = rest.drop { $0.isWhitespace }
            guard rest.first == "[", let colon = rest.firstIndex(of: ":"),
                rest[rest.index(after: rest.startIndex)..<colon].allSatisfy({ $0.isUppercase || $0 == " " || $0 == "_" }
                ),
                rest.distance(from: rest.startIndex, to: colon) > 2
            else { break }
            var depth = 0
            var end: Substring.Index?
            for i in rest.indices {
                if rest[i] == "[" { depth += 1 }
                if rest[i] == "]" {
                    depth -= 1
                    if depth == 0 {
                        end = i
                        break
                    }
                }
            }
            guard let end else { return "" }
            rest = rest[rest.index(after: end)...]
        }
        return String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
