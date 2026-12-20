import Foundation

/// Something that is quietly being forgotten, found from what is already on the boards, in the inbox and in the schedule.
public struct LooseEnd: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable { case soon, overdue, noReply, failing, stale, unread }
    public var id: String, kind: Kind, title: String, detail: String, date: Date? = nil
    /// The date is a whole day with no time, so it is shown without one.
    public var allDay = false
    public var boardID: String?, sessionID: String?, jobID: String?, eventID: String?
    /// What to ask Hermes for. Always drafts first: nothing is sent to anyone without the person seeing it.
    public var prompt: String
    /// The computer's own words for what went wrong, for the details and never for the main line.
    public var technical: String = ""

    public static func find(
        boards: [Board], history: [String: BoardHistory], unread: [InboxEvent], jobs: [CronJob], now: Date = .now,
        calendar: Calendar = .current
    ) -> [LooseEnd] {
        var out: [LooseEnd] = []
        let day = 86400.0
        let today = calendar.startOfDay(for: now)
        for b in boards {
            let file = "\(BoardPrompts.directory)/\(b.id).json"
            for w in b.widgets {
                switch w.content {
                case .table(let t), .kanban(let t, _):
                    guard let first = t.columns.first else { continue }
                    let statusCols = t.columns.filter { $0.kind == .status }
                    let dateCols = t.columns.filter { $0.kind == .date }
                    for r in t.rows {
                        let title = r.text(first.key)
                        let states = statusCols.map { r.text($0.key) }
                        if title.isEmpty || states.contains(where: Status.isFinished) { continue }
                        let key = w.id + "/" + r.id
                        lazy var about = t.columns.filter { !r.text($0.key).isEmpty }
                            .map { "\($0.label): \(BoardExport.readable($0, r))" }
                            .joined(separator: ", ")
                        var flagged = false
                        for c in dateCols {
                            guard let d = HermesDate.parse(r.cells[c.key] ?? .null) else { continue }
                            let allDay = HermesDate.isDateOnly(r.cells[c.key] ?? .null)
                            let name = (c.key + " " + c.label).lowercased()
                            let deadline = [
                                "due", "deadline", "renew", "expire", "expiry", "follow", "next", "interview", "by",
                            ].contains { name.contains($0) }
                            let end = allDay ? calendar.startOfDay(for: d).addingTimeInterval(day) : d
                            if end > now, d < now.addingTimeInterval(2 * day) {
                                out.append(
                                    .init(
                                        id: "soon|\(b.id)|\(key)|\(r.text(c.key))", kind: .soon, title: title,
                                        detail: "\(c.label): \(when(d, allDay, now, calendar))", date: d,
                                        allDay: allDay, boardID: b.id,
                                        prompt:
                                            "Help me get ready for this item on my \(b.title) dashboard (\(about)). Tell me what to prepare and what to bring. Don’t contact anyone."
                                    ))
                                flagged = true
                            } else if end <= now, deadline, end > now.addingTimeInterval(-60 * day) {
                                out.append(
                                    .init(
                                        id: "overdue|\(b.id)|\(key)|\(r.text(c.key))", kind: .overdue, title: title,
                                        detail: "\(c.label) was \(d.formatted(date: .abbreviated, time: .omitted))",
                                        date: d, allDay: allDay, boardID: b.id,
                                        prompt:
                                            "This item on my \(b.title) dashboard is past its date (\(about)). Check where it stands, update \(file), and tell me what to do next. Don’t contact anyone without showing me first."
                                    ))
                                flagged = true
                            }
                        }
                        if !flagged, let s = states.first(where: Status.isWaiting) {
                            let h = history[b.id]
                            let dated = dateCols.compactMap { HermesDate.parse(r.cells[$0.key] ?? .null) }
                                .filter { $0 <= now }
                                .max()
                            guard
                                let since = [h?.lastChanged[key], dated].compactMap({ $0 })
                                    .max() ?? h?.firstSeen[key]
                            else { continue }
                            let days = Int(now.timeIntervalSince(since) / day)
                            if days >= 7, days <= 90 {
                                out.append(
                                    .init(
                                        id: "noreply|\(b.id)|\(key)|\(s)|\(days / 14)", kind: .noReply, title: title,
                                        detail: "\(s), quiet for \(days) days", date: since, boardID: b.id,
                                        prompt:
                                            "Nothing has happened for \(days) days on this item from my \(b.title) dashboard (\(about)). Check for a reply. If there is none, write a short, polite follow-up and show it to me. Don’t send it. Then update \(file)."
                                    ))
                            }
                        }
                    }
                case .timeline(let l), .checklist(let l), .list(let l):
                    for e in l where e.done != true {
                        guard let d = e.date else { continue }
                        let end = e.allDay ? calendar.startOfDay(for: d).addingTimeInterval(day) : d
                        if end > now, d < now.addingTimeInterval(2 * day) {
                            out.append(
                                .init(
                                    id: "soon|\(b.id)|\(w.id)/\(e.id)|\(Int(d.timeIntervalSince1970))", kind: .soon,
                                    title: e.title, detail: when(d, e.allDay, now, calendar), date: d,
                                    allDay: e.allDay, boardID: b.id,
                                    prompt:
                                        "Help me get ready for “\(e.title)” on my \(b.title) dashboard. Don’t contact anyone."
                                ))
                        } else if e.done == false, d < today, d > now.addingTimeInterval(-60 * day) {
                            out.append(
                                .init(
                                    id: "overdue|\(b.id)|\(w.id)/\(e.id)|\(Int(d.timeIntervalSince1970))",
                                    kind: .overdue, title: e.title,
                                    detail: "Was due \(d.formatted(date: .abbreviated, time: .omitted))", date: d,
                                    allDay: e.allDay, boardID: b.id,
                                    prompt:
                                        "“\(e.title)” on my \(b.title) dashboard is overdue. Help me finish it or suggest a new date. Don’t contact anyone."
                                ))
                        }
                    }
                default: break
                }
            }
            let mine = jobs.filter { $0.prompt.contains(file) && !$0.isPaused }
            if !mine.isEmpty, b.isStale(now: now), !mine.contains(where: \.failing) {
                out.append(
                    .init(
                        id: "stale|\(b.id)|\(Int(b.updatedAt?.timeIntervalSince1970 ?? 0))", kind: .stale,
                        title: b.title,
                        detail:
                            "Last updated \(b.updatedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "a while ago")",
                        date: b.updatedAt, boardID: b.id,
                        prompt: BoardPrompts.refresh(id: b.id, title: b.title, about: b.summary)))
            }
        }
        for j in jobs where j.failing && !j.isPaused {
            let f = Failure(j.lastError)
            let name = PlainName.title(j.name)
            var end = LooseEnd(
                id: "failing|\(j.id)|\(Int(j.lastRun?.timeIntervalSince1970 ?? 0))", kind: .failing, title: name,
                detail: f.line, date: j.lastRun, jobID: j.id, prompt: f.prompt(job: name))
            end.technical = [f.place, f.raw].filter { !$0.isEmpty }.joined(separator: "\n\n")
            if j.failureStreak > 1 { end.detail += " It has failed \(j.failureStreak) times in a row." }
            out.append(end)
        }
        for e in unread where now.timeIntervalSince(e.date) > 2 * day && now.timeIntervalSince(e.date) < 30 * day {
            let days = Int(now.timeIntervalSince(e.date) / day)
            let summary = e.displaySummary
            out.append(
                .init(
                    id: "unread|\(e.id)", kind: .unread, title: e.displayTitle,
                    detail: "Unread for \(days) days." + (summary.isEmpty ? "" : " " + summary),
                    date: e.date, boardID: e.boardID, sessionID: e.sessionID, eventID: e.id, prompt: ""))
        }
        let rank: [Kind: Int] = [.soon: 0, .overdue: 1, .failing: 2, .noReply: 3, .stale: 4, .unread: 5]
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
            .sorted { (rank[$0.kind]!, $0.date ?? .distantFuture) < (rank[$1.kind]!, $1.date ?? .distantFuture) }
    }

    static func when(_ d: Date, _ allDay: Bool, _ now: Date, _ cal: Calendar) -> String {
        let t = allDay ? "" : " at " + d.formatted(date: .omitted, time: .shortened)
        if cal.isDate(d, inSameDayAs: now) { return "today" + t }
        if let n = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: n) { return "tomorrow" + t }
        return d.formatted(.dateTime.weekday(.wide)) + t
    }
}

/// Dates on the boards worth a reminder. Timed ones an hour before, whole days at nine that morning.
public struct BoardReminder: Sendable, Hashable, Identifiable {
    public var id: String, title: String, body: String, fire: Date, boardID: String
    public static func upcoming(
        _ boards: [Board], now: Date = .now, calendar: Calendar = .current, limit: Int = 20
    ) -> [BoardReminder] {
        var out: [BoardReminder] = []
        func add(_ b: Board, _ key: String, _ title: String, _ label: String, _ d: Date, _ allDay: Bool) {
            let fire =
                allDay ? calendar.date(bySettingHour: 9, minute: 0, second: 0, of: d) ?? d : d.addingTimeInterval(-3600)
            guard fire > now, fire < now.addingTimeInterval(30 * 86400) else { return }
            let t = allDay ? "today" : "at " + d.formatted(date: .omitted, time: .shortened)
            out.append(
                .init(
                    id: "rem-\(b.id)-\(key)-\(Int(d.timeIntervalSince1970))", title: title,
                    body: label.isEmpty ? "\(b.title), \(t)" : "\(label) \(t)", fire: fire, boardID: b.id))
        }
        for b in boards {
            for w in b.widgets {
                switch w.content {
                case .table(let t), .kanban(let t, _):
                    for r in t.rows
                    where !t.columns.contains(where: { $0.kind == .status && Status.isFinished(r.text($0.key)) }) {
                        for c in t.columns where c.kind == .date {
                            if let d = HermesDate.parse(r.cells[c.key] ?? .null) {
                                add(
                                    b, "\(w.id)/\(r.id)/\(c.key)", r.text(t.columns[0].key), c.label, d,
                                    HermesDate.isDateOnly(r.cells[c.key] ?? .null))
                            }
                        }
                    }
                case .timeline(let l), .checklist(let l):
                    for e in l where e.done != true {
                        if let d = e.date {
                            add(b, "\(w.id)/\(e.id)", e.title, "", d, e.allDay || d == calendar.startOfDay(for: d))
                        }
                    }
                default: break
                }
            }
        }
        return Array(out.sorted { $0.fire < $1.fire }.prefix(limit))
    }
}
