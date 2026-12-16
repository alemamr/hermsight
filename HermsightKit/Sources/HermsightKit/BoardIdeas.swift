import Foundation

/// A scheduled job that reports the same kind of thing again and again is a board waiting to be made. This picks the
/// jobs worth offering one for, and writes what Hermes is asked to do when the offer is taken.
public enum BoardIdeas {
    /// Where Hermes keeps what each run of a job reported.
    public static let results = "~/.hermes/cron/output"

    public struct Idea: Identifiable, Hashable, Sendable {
        public var id: String { job.id }
        public var job: CronJob
        public var icon: String, accent: String
        /// How often the board is brought up to date. See `pace`.
        public var schedule: String
    }

    /// Jobs that are running, have no board yet and were not turned down. Those that have already reported something
    /// come first, since a board can be built from them straight away.
    public static func ideas(jobs: [CronJob], dismissed: Set<String>) -> [Idea] {
        jobs.filter { j in
            !j.isPaused && !dismissed.contains(j.id) && !keepsABoard(j)
                && !jobs.contains { $0.id != j.id && keepsABoard($0) && $0.prompt.contains("/\(j.id)/") }
        }
        .sorted {
            let a = $0.lastRun == nil ? 1 : 0
            let b = $1.lastRun == nil ? 1 : 0
            return a != b ? a < b : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        .map { j in
            let l = look(j.name)
            return Idea(job: j, icon: l.icon, accent: l.accent, schedule: pace(j.schedule))
        }
    }

    /// A job whose own work is to keep a board current.
    public static func keepsABoard(_ j: CronJob) -> Bool {
        j.name.hasPrefix("Board: ") || (j.prompt.contains("/boards/") && j.prompt.contains(".json"))
    }

    /// The job's own pace, but never more than once an hour: each update is a full Hermes run, and a job that checks
    /// something every minute doesn't need its page redrawn that often.
    public static func pace(_ schedule: String) -> String {
        let t = schedule.lowercased().trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("every "), let unit = t.last, let n = Int(t.dropFirst(6).dropLast()), n > 0 {
            let m = unit == "m" ? n : unit == "h" ? n * 60 : unit == "d" ? n * 1440 : 0
            if m > 0 {
                let kept = max(m, 60)
                return kept % 60 == 0 ? "every \(kept / 60)h" : "every \(kept)m"
            }
        }
        let p = t.split(separator: " ")
        if p.count == 5, let m = Int(p[0]), (0..<60).contains(m), p[1] != "*", !p[1].hasPrefix("*/") { return t }
        if p.count == 5 { return "every 1h" }
        return "0 8 * * *"
    }

    /// A picture and colour that suit the job's name.
    public static func look(_ name: String) -> (icon: String, accent: String) {
        let n = name.lowercased()
        let kinds: [([String], String, String)] = [
            (["job", "apply", "application", "career", "resume", "hiring"], "briefcase.fill", "blue"),
            (
                ["price", "deal", "stock", "inventory", "order", "sale", "profit", "revenue", "amazon", "fba"],
                "tag.fill", "green"
            ),
            (["mail", "inbox", "message"], "envelope.fill", "blue"),
            (["money", "budget", "spend", "bank", "invoice", "bill", "expense"], "dollarsign.circle.fill", "mint"),
            (["news", "brief", "digest", "summary", "report"], "newspaper.fill", "red"),
            (["health", "sleep", "workout", "habit", "water"], "heart.fill", "pink"),
            (["growth", "analytic", "visit", "player", "traffic", "stat"], "chart.line.uptrend.xyaxis", "purple"),
            (["watch", "monitor", "check", "status", "uptime", "server", "backup"], "waveform.path.ecg", "teal"),
        ]
        for (words, icon, accent) in kinds where words.contains(where: n.contains) { return (icon, accent) }
        return ("clock.arrow.circlepath", "indigo")
    }

    private static func about(_ job: CronJob) -> String {
        let p = job.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? "" : "\nWhat the job is asked to do: \(p.prefix(600))\n"
    }

    /// Builds the board the first time, from what the job has already reported.
    public static func create(id: String, title: String, job: CronJob) -> String {
        """
        Create a dashboard called “\(title)” for my phone from what my scheduled job “\(job.name)” reports.

        Each run of that job leaves its result as a file in \(results)/\(job.id)/, named by date and time. Read the most recent ones, up to 20, and build the dashboard from what they say: the latest figures as stats, anything listed as a table, and anything that changes from run to run as a chart over time. Use only what those files say. If there are none yet, make a board with a short note that the job hasn't reported so far.
        \(about(job))
        Save the dashboard to \(BoardPrompts.directory)/\(id).json. Reply with one or two sentences on what's on it.

        \(BoardPrompts.format)
        """
    }

    /// Keeps it current. The path of the job's results is how the app knows this board belongs to that job.
    public static func refresh(id: String, title: String, job: CronJob) -> String {
        """
        Update my “\(title)” dashboard at \(BoardPrompts.directory)/\(id).json from the newest results of my scheduled job “\(job.name)”, which are the files in \(results)/\(job.id)/. Read the current board first, plus \(id).edits.json if it exists.
        Add what is new since the board's updated_at, keep history that is still useful, and update updated_at and summary. Use only what the result files say. Your reply should be one short sentence saying what changed, or "No changes."

        \(BoardPrompts.format)
        """
    }
}
