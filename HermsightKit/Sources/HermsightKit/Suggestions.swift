import Foundation

/// Something the app can do for the person in one tap, offered because of what has been happening and not because
/// the feature exists. Each says what it is, why now, and what the tap does. Turned down, it stays turned down.
public struct Suggestion: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case fixFailing, catchUp, nameJobs, board, morningBrief, loudAlerts }
    public var id: String, kind: Kind
    public var title: String, why: String, action: String
    public var icon: String, accent: String
    /// What Hermes is asked, when the tap starts a chat.
    public var prompt: String = ""
    public var jobID: String?
    public var eventIDs: [String] = []

    public static func find(
        jobs: [CronJob], unread: [InboxEvent], ideas: [BoardIdeas.Idea], briefOn: Bool, alertsAreQuiet: Bool,
        missedAsks: Int, canNameJobs: Bool = false, dismissed: Set<String>, now: Date = .now, limit: Int = 3
    ) -> [Suggestion] {
        var out: [Suggestion] = []
        for j in jobs where j.failing && !j.isPaused {
            let f = Failure(j.lastError)
            let name = PlainName.title(j.name)
            var why = f.line
            if let next = j.nextRun, next > now {
                why += " It runs again \(when(next, now)), and will likely fail the same way."
            }
            out.append(
                Suggestion(
                    id: "fix|\(j.id)|\(Int(j.lastRun?.timeIntervalSince1970 ?? 0))", kind: .fixFailing,
                    title: "Fix “\(name)”", why: why, action: "Ask Hermes to fix it",
                    icon: "wrench.and.screwdriver.fill", accent: "red", prompt: f.prompt(job: name), jobID: j.id))
        }
        // A pile of results from one job that nobody has opened: one summary is worth more than five alerts.
        let byJob = Dictionary(grouping: unread.filter { $0.jobID != nil && $0.kind == .cron }, by: { $0.jobID! })
        for (job, events) in byJob.sorted(by: { $0.value.count > $1.value.count }) where events.count >= 3 {
            let name = PlainName.title(jobs.first { $0.id == job }?.name ?? events[0].title)
            out.append(
                Suggestion(
                    id: "catchup|\(job)|\(events.count / 3)", kind: .catchUp, title: "Catch up on “\(name)”",
                    why:
                        "\(events.count) results you haven’t opened. Hermes can tell you what changed across them in one message.",
                    action: "Sum them up", icon: "tray.full.fill", accent: "purple",
                    prompt:
                        "Read the last \(events.count) results of my automation “\(name)” in \(BoardIdeas.results)/\(job)/ and tell me briefly what changed across them, what is still open, and whether anything needs me. Don’t run the automation again.",
                    jobID: job, eventIDs: events.map(\.id)))
        }
        // Jobs still called what a program called them. Hermes can read what each one does and name it; the
        // phone can only guess from the name.
        let unnamed = jobs.filter {
            !$0.isPaused && PlainName.isMachine($0.name) && PlainName.chosenName(for: $0.name) == nil
        }
        if canNameJobs, unnamed.count >= 2 {
            let list = unnamed.prefix(30).map(\.name).joined(separator: ", ")
            out.append(
                Suggestion(
                    id: "names|\(unnamed.count / 3)", kind: .nameJobs, title: "Give your automations real names",
                    why:
                        "\(unnamed.count) of them are still called what a program called them. Hermes can look at what each one does and name it in a few plain words.",
                    action: "Have Hermes name them", icon: "character.cursor.ibeam", accent: "teal",
                    prompt:
                        "Some of my scheduled automations have names made for programs: \(list). For each one, look at what it does (its script or its prompt) and choose a plain name of two to four words that I would recognise at a glance, with no hyphens, ids or jargon. Save each with phone_save, kind \"name\", job set to the automation’s current name and title set to the new one. Don’t rename the automations themselves or change anything else. Then show me the list."
                ))
        }
        // A job that is failing has nothing to put on a board yet.
        if let idea = ideas.first(where: { $0.job.lastRun != nil && !$0.job.failing }) {
            let name = PlainName.title(idea.job.name)
            out.append(
                Suggestion(
                    id: "board|\(idea.job.id)", kind: .board, title: "Make a board for “\(name)”",
                    why:
                        "It reports the same kind of thing every run. A board keeps the latest in one place, with what changed.",
                    action: "Make the board", icon: idea.icon, accent: idea.accent, jobID: idea.job.id))
        }
        let recent = unread.filter { now.timeIntervalSince($0.date) < 7 * 86400 }.count
        if !briefOn, recent >= 3 {
            out.append(
                Suggestion(
                    id: "brief", kind: .morningBrief, title: "Get a morning brief",
                    why: "One alert at 8 with what finished overnight, what is slipping and what needs you.",
                    action: "Turn it on", icon: "sun.horizon.fill", accent: "orange"))
        }
        if alertsAreQuiet, missedAsks > 0 {
            out.append(
                Suggestion(
                    id: "loud|\(missedAsks / 3)", kind: .loudAlerts, title: "Let Hermes get your attention",
                    why:
                        "Hermes waited for you \(missedAsks) time\(missedAsks == 1 ? "" : "s") this week while alerts stayed silent. With sound on, a question reaches you when it is asked.",
                    action: "Turn on alerts", icon: "bell.badge.fill", accent: "blue"))
        }
        return Array(out.filter { !dismissed.contains($0.id) }.prefix(limit))
    }

    static func when(_ d: Date, _ now: Date, calendar: Calendar = .current) -> String {
        let t = d.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(d, inSameDayAs: now) { return "today at \(t)" }
        if let n = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(d, inSameDayAs: n) {
            return "tomorrow at \(t)"
        }
        return "on \(d.formatted(.dateTime.weekday(.wide))) at \(t)"
    }
}
