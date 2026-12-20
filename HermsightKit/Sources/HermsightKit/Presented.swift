import Foundation

/// How a result is named and summed up wherever it is listed: Today, the results list, the brief, loose ends.
/// One place, so no screen shows the form it arrived in.
extension InboxEvent {
    /// A job's result is named for the job, readably. Hermes's own notes to itself get a name of their own.
    /// What Hermes's helpers sent back to the chat that started them. Listed under that chat's name where known.
    public var isHelperReport: Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("A background fan-out unit") || t.hasPrefix("[ASYNC DELEGATION")
    }

    /// The turn ended by handing the work to a helper: what it said is about work still going on, not an outcome.
    public var handsOff: Bool {
        guard kind == .done else { return false }
        let b = body.lowercased()
        let pattern =
            #"\bhelpers?\b[^.!?]{0,40}\b(is|are|will|still|now)\b[^.!?]{0,30}\b(check|look|work|run|search|report|go)"#
            + #"|\b(started|sent|launched|spun up)\b[^.!?]{0,20}\bhelpers?\b|\b(i'll|i will) (let you know|report back)"#
        return b.range(of: pattern, options: .regularExpression) != nil
    }

    public var displayTitle: String {
        let t = CommandExplainer.readableTitle(title.trimmingCharacters(in: .whitespacesAndNewlines))
        if isHelperReport { return "Helpers reported back" }
        if t.hasPrefix("[CONTEXT COMPACTION") { return "Hermes summarized the chat" }
        // A failed run comes titled "<job name> failed". The name part is the job's and is read like one.
        if kind == .failed, jobID != nil, t.hasSuffix(" failed") {
            return PlainName.title(String(t.dropLast(7))) + " failed"
        }
        if jobID != nil || kind == .cron || PlainName.isMachine(t) && t.contains(where: { "-_".contains($0) }) {
            return PlainName.title(t)
        }
        // A chat is named for how it began, cut to a length. Finish on a whole word.
        if t.count >= 58, let last = t.last, !".!?…".contains(last), let space = t.lastIndex(where: \.isWhitespace) {
            return t[..<space].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:—–-")) + "…"
        }
        return t
    }

    /// What a job's report calls itself, when it says. It leads the row, with the job's name small beneath it.
    public var headline: String? {
        guard kind == .cron || (jobID != nil && kind == .done) else { return nil }
        let h = ResultText(body).headline
        // Longer than a row's title has room for, it is better as the first words of the summary.
        return h.isEmpty || h.count > 80 ? nil : h
    }

    /// One or two lines that say what it is, never the first stretch of whatever came.
    public var displaySummary: String {
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return "" }
        switch kind {
        case .approval:
            let s = CommandExplainer.summary(b)
            return s.isEmpty ? "Hermes wants to run a command." : s
        case .failed:
            let f = Failure(b)
            if f.cause != nil || !f.why.isEmpty { return f.line }
            return HumanText.problems(in: b).isEmpty ? HumanText.shorten(ResultText(b).summary, to: 120) : f.what
        case .done where handsOff:
            return "Handed to a helper. Its report comes as its own result."
        default:
            // A length that fits the rows it is shown in, so the screen never has to cut it a second time.
            let s = HumanText.shorten(ResultText(b).summary, to: 120)
            return HumanText.problems(in: s).isEmpty ? s : "Open it to read the whole result."
        }
    }

    /// What an alert says under its title. A message from Hermes is given whole, since an alert can be pulled
    /// open; a job's report and a failure are summed up, as in the lists.
    public var alertBody: String {
        switch kind {
        case .note, .question, .done, .stopped, .test, .board:
            let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty, HumanText.problems(in: b).isEmpty, ResultText(b).sections.allSatisfy(\.items.isEmpty) {
                return HumanText.shorten(b, to: 300)
            }
            return displaySummary
        default: return displaySummary
        }
    }

    /// A note that is really a request: Hermes, or one of its helpers, is waiting for something only the person has.
    /// A helper cannot put a question on the screen the way the main chat can, so it sends a note and hopes.
    public var asksForReply: Bool {
        if asks == true { return true }
        if kind == .cron {
            // A report often ends with a question of its own. Only a plain request counts.
            let t = (title + " " + body).lowercased()
            // Only a plain question to the person. Reports often list what needs them, and each of those is not a
            // question of its own.
            let cues = ["let me know", "please confirm", "which times", "should i ", "do you want", "want me to"]
            return cues.contains { t.contains($0) }
        }
        guard kind == .note else { return false }
        let t = (title + " " + body).lowercased()
        let cues = [
            "reply", "respond", "answer me", "tell me", "send me", "let me know", "what is it", "which one",
            "need your", "needs your", "need you", "needs you", "waiting for you", "waiting on you", "your go-ahead",
            "confirm", "choose", "pick one", "?",
        ]
        return cues.contains { t.contains($0) }
    }

    /// What is sent to Hermes when the person answers. A scheduled job can't take a reply, so the answer goes to a new
    /// chat and carries the job's name and what it found.
    public func answer(_ text: String) -> String {
        if kind == .cron {
            let found = body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800)
                .replacingOccurrences(of: "\n", with: "\n> ")
            return "My scheduled job “\(displayTitle)” reported this:\n> \(found)\n\nMy answer: \(text)"
        }
        return "You asked: “\(displayTitle)”. My answer: \(text)"
    }

    /// True when the answer is a short code, so the number pad is the right keyboard.
    public var wantsACode: Bool {
        let t = (title + " " + body).lowercased()
        return t.contains("-digit") || t.contains("verification code") || t.contains("passcode")
            || t.firstMatch(of: #/\bcode\b/#) != nil
    }
}

extension LooseEnd {
    /// Why this is on the list, for someone who has never seen it before.
    public var reason: String {
        switch kind {
        case .soon: "It has a date within the next two days."
        case .overdue: "Its date has passed and it isn’t marked as done."
        case .noReply: "It has been waiting on someone else, and nothing has moved."
        case .failing: "Its last run failed, so the thing it normally does for you didn’t happen."
        case .stale: "Its automation should have brought it up to date by now, and hasn’t."
        case .unread: "It came in days ago and hasn’t been opened."
        }
    }

    /// The one thing most worth doing about it.
    public var action: String {
        switch kind {
        case .noReply: "Check for a reply and draft a follow-up"
        case .soon: "Help me get ready"
        case .failing: "Ask Hermes to fix it"
        case .stale: "Update it now"
        case .unread: "Read it"
        case .overdue: "Ask Hermes to help"
        }
    }
}

extension CronJob {
    /// The job's name as a person would write it. The name it has on the computer is `name`.
    public var displayName: String { PlainName.title(name) }
    /// What went wrong on the last run, when something did.
    public var failure: Failure? { failing ? Failure(lastError) : nil }

    /// What a failure means for what comes next.
    public func outlook(now: Date = .now) -> String {
        var parts: [String] = []
        if failureStreak > 1 { parts.append("It has failed \(failureStreak) times in a row.") }
        if isPaused {
            parts.append("It is paused, so it won’t run again until you resume it.")
        } else if let next = nextRun, next > now {
            parts.append(
                "It runs again \(Suggestion.when(next, now)), and will likely fail the same way until this is fixed.")
        }
        return parts.joined(separator: " ")
    }
}

extension InboxEvent {
    /// How long Hermes waits on an approval before going on without it. Its default; it then says no.
    public static let approvalWait: TimeInterval = 300

    public func isExpired(now: Date = .now) -> Bool {
        kind == .approval && now.timeIntervalSince(date) > Self.approvalWait
    }

    /// Seconds left before Hermes stops waiting. Zero once it has.
    public func waitsFor(now: Date = .now) -> Int {
        guard kind == .approval else { return 0 }
        return max(0, Int((Self.approvalWait - now.timeIntervalSince(date)).rounded()))
    }

    public var expiredTitle: String { "Approval ran out" }
    public var expiredDetail: String {
        "Hermes stopped waiting after 5 minutes. Open the chat to see what it did, or ask again to decide now."
    }
}
