import Foundation

/// One row of a job's run history, from `/api/cron/jobs/<id>/runs`.
///
/// Hermes mixes three kinds of row there (`hermes_cli/web_routers/cron.py`, `_reconcile_cron_runs`): a run that had a
/// chat (its session), a run that only left a file (`cron_output:<job>:<file>`), and a ledger row for a run that
/// never started or left nothing (`cron_output:<job>:exec:<n>`). A slot the scheduler passed over is one of the last:
/// titled `MISSED · missed ×N (skipped, catch-up off; next run …)`, with no chat to open.
public struct CronRun: Identifiable, Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        case finished, failed, stopped, running, missed(count: Int, why: Miss)
        /// Ran, and Hermes didn't record how it went.
        case ran
    }
    /// Why a slot passed without a run (`cron/missed_runs.py`).
    public enum Miss: Hashable, Sendable {
        /// Catch-up is off for the job, so it waited for the next slot.
        case skipped
        /// Several slots passed, and it ran once for all of them.
        case caughtUp
        /// A one-off whose time had passed.
        case tooLate
    }

    public var id: String, status: String, title: String, startedAt: Date?
    /// The chat the run had. Nil for a run that left only a file or never started.
    public var sessionID: String?
    public var outcome: Outcome
    /// What a run without a chat said, or why it failed. Never a chat's preview, which is Hermes's instructions.
    public var detail: String

    public init?(_ v: JSONValue) {
        guard let i = v["id"].string ?? v["session_id"].string ?? v["run_id"].string else { return nil }
        id = i
        let noChat = i.hasPrefix("cron_output:") || v["source"].string == "cron_output"
        sessionID = noChat ? nil : v["session_id"].string ?? v["id"].string
        let rawTitle = v["title"].string ?? ""
        // "MISSED · missed ×1 (…)", "FAILED · error", "COMPLETED · what it said", "ERROR · error".
        var label = ""
        var rest = rawTitle
        if let r = rawTitle.range(of: " · "), rawTitle[..<r.lowerBound].allSatisfy({ $0.isUppercase || $0 == " " }) {
            label = rawTitle[..<r.lowerBound].lowercased().replacingOccurrences(of: " ", with: "_")
            rest = String(rawTitle[r.upperBound...])
        }
        status = v["execution_outcome"]["status"].string ?? v["status"].string ?? label
        title = SessionRow.clean(rawTitle.isEmpty ? v["preview"].string ?? "Run" : rawTitle)
        startedAt = HermesDate.parse(v["started_at"]) ?? HermesDate.parse(v["ran_at"])

        switch status.lowercased() {
        case "completed", "ok", "success", "done": outcome = .finished
        case "failed", "error", "delivery_failed": outcome = .failed
        case "cancelled", "canceled": outcome = .stopped
        case "running", "claimed": outcome = .running
        case "missed": outcome = Self.missed(v["preview"].string ?? rest)
        default: outcome = v["is_active"].bool == true && v["ended_at"].number == nil ? .running : .ran
        }
        if case .missed = outcome {
            detail = ""
        } else if noChat {
            detail = (v["preview"].string ?? rest).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            detail = ""
        }
    }

    /// "missed ×3 (collapsed into one catch-up run)" → three, caught up.
    static func missed(_ reason: String) -> Outcome {
        let r = reason.lowercased()
        var count = 1
        if let x = r.firstIndex(where: { $0 == "×" || $0 == "x" }) {
            let digits = r[r.index(after: x)...].prefix(while: \.isNumber)
            count = Int(digits.prefix(6)).map { max($0, 1) } ?? 1
        }
        let why: Miss = r.contains("collapsed") ? .caughtUp : r.contains("one-shot") ? .tooLate : .skipped
        return .missed(count: count, why: why)
    }

    /// Only a run that had a chat opens one.
    public var opensChat: Bool {
        if case .missed = outcome { return false }
        return sessionID != nil
    }

    public var isMissed: Bool {
        if case .missed = outcome { return true }
        return false
    }

    /// One or two words for the row.
    public var headline: String {
        switch outcome {
        case .finished: "Finished"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .running: "Running"
        case .ran: "Ran"
        case .missed(let n, .skipped): n == 1 ? "Skipped" : "Skipped \(n) runs"
        case .missed(_, .caughtUp): "Caught up"
        case .missed(_, .tooLate): "Didn’t run"
        }
    }

    /// When it ran, as a time that doesn't go stale: "12:25 PM", "yesterday at 9:00 AM", "Dec 18 at 9:00 AM".
    public func time(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        startedAt.map { ScheduleWords.moment($0, now, calendar, locale) } ?? ""
    }

    /// For a slot that passed without a run: what happened and why, in a sentence. Hermes doesn't say whether the
    /// computer was asleep or Hermes was stopped, so this names both. Empty for anything else.
    public func sentence(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard case .missed(let n, let why) = outcome else { return "" }
        let reason = "your computer was asleep or Hermes wasn’t running"
        let at = startedAt.map { ScheduleWords.at($0, now, calendar, locale) }
        switch why {
        case .skipped:
            guard let d = startedAt else {
                return n == 1 ? "Skipped because \(reason)." : "Skipped \(n) runs because \(reason)."
            }
            return n == 1
                ? "Skipped \(at!) because \(reason)."
                : "Skipped \(n) runs up to \(ScheduleWords.moment(d, now, calendar, locale)) because \(reason)."
        case .caughtUp:
            return "\(n + 1) runs came due while \(reason). It ran once" + (at.map { " " + $0 } ?? "") + " to catch up."
        case .tooLate:
            return "Didn’t run because \(reason) when it was due. It was set to run once, so it won’t try again."
        }
    }
}

extension CronJob {
    /// The newest run, when it is a slot that passed without running and nothing has run since.
    public func skipped(by runs: [CronRun]) -> CronRun? {
        guard let newest = runs.max(by: { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }),
            case .missed(_, let why) = newest.outcome, why != .caughtUp
        else { return nil }
        if let last = lastRun, let at = newest.startedAt, last >= at { return nil }
        return newest
    }
}
