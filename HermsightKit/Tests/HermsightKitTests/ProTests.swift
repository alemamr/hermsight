import Foundation
import Testing
import UserNotifications

@testable import HermsightKit

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = .current
    c.firstWeekday = 2
    return c
}()
private func at(_ d: Int, _ h: Int = 12, month: Int = 12) -> Date {
    cal.date(from: DateComponents(year: 2026, month: month, day: d, hour: h))!
}

private func board(_ json: String, id: String = "b") -> Board { Board(id: id, json: json)! }
private func pipeline(_ rows: [(String, String, String)], updated: Date = at(2)) -> Board {
    let r = rows.map { "{\"id\":\"\($0.0)\",\"company\":\"\($0.0)\",\"status\":\"\($0.1)\",\"next\":\"\($0.2)\"}" }
        .joined(separator: ",")
    return board(
        "{\"title\":\"Jobs\",\"updated_at\":\(Int(updated.timeIntervalSince1970)),\"widgets\":[{\"id\":\"p\",\"type\":\"kanban\",\"title\":\"Pipeline\",\"group_by\":\"status\",\"columns\":[{\"key\":\"company\",\"label\":\"Company\"},{\"key\":\"status\",\"label\":\"Status\",\"kind\":\"status\"},{\"key\":\"next\",\"label\":\"Next step\",\"kind\":\"date\"}],\"rows\":[\(r)]}]}"
    )
}

@Suite struct WatchTests {
    /// The same cases the plugin runs.
    @Test func vectors() throws {
        let u = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "../../../bridge/tests/watch_vectors.json")
        let all = try #require(JSONValue.parse(Data(contentsOf: u)).array)
        #expect(all.count >= 15)
        for v in all {
            let r = v["rule"]
            var rule = WatchRule(
                id: "r", board: "b", boardTitle: "", kind: WatchRule.Kind(rawValue: r["kind"].string!)!,
                widget: r["widget"].string ?? "", item: r["item"].string ?? "", field: r["field"].string ?? "",
                value: r["value"].string ?? "", number: r["number"].number ?? 0, enabled: r["enabled"].bool ?? true)
            rule.deleted = r["deleted"].bool ?? false
            let old = v["old"].isNull ? nil : Board(id: "b", json: String(decoding: v["old"].data(), as: UTF8.self))
            let new = try #require(Board(id: "b", json: String(decoding: v["new"].data(), as: UTF8.self)))
            let edits = v["edits"].isNull ? nil : BoardEdits.decode(String(decoding: v["edits"].data(), as: UTF8.self))
            let got = rule.hits(
                from: old, to: new, edits: edits, now: v["now"].number.map { Date(timeIntervalSince1970: $0) } ?? .now
            )
            .map(\.body)
            #expect(got == (v["want"].array ?? []).compactMap(\.string), "\(v["name"].display)")
        }
    }

    @Test func sameIdOnBothSides() {
        let r = WatchRule(id: "r", board: "b", boardTitle: "", kind: .newItem)
        let a = board("{\"widgets\":[{\"id\":\"l\",\"type\":\"list\",\"items\":[]}]}")
        let b = board(
            "{\"updated_at\":1800000000,\"widgets\":[{\"id\":\"l\",\"type\":\"list\",\"items\":[{\"id\":\"x\",\"title\":\"X\"}]}]}"
        )
        // python3 -c "import hashlib;print('w'+hashlib.sha256(b'r|l/x|1800000000').hexdigest()[:24])"
        #expect(r.hits(from: a, to: b).first?.id == r.hits(from: a, to: b).first?.id)
        #expect(r.hits(from: a, to: b).first?.id.count == 25)
    }
}

@Suite struct HistoryTests {
    @Test func recordsChangesAndTrends() {
        var h = BoardHistory()
        let a = pipeline([("N", "Applied", "")], updated: at(1))
        let b = pipeline([("N", "Interview", "2026-12-10"), ("C", "Applied", "")], updated: at(2))
        h.record(from: nil, to: a, now: at(1))
        h.record(from: a, to: b, now: at(2))
        h.record(from: b, to: b, now: at(2))
        #expect(h.digests.count == 2)
        #expect(h.trend("rows/p").map(\.value) == [1, 2])
        #expect(h.trend("status/p/status/Interview").map(\.value) == [1])
        let c = h.changes(widget: "p", item: "N")
        #expect(c.map(\.change.field) == ["Next step", "Status"])
        #expect(c.last?.change.from == "Applied")
        #expect(c.last?.change.to == "Interview")
        #expect(h.changes(widget: "p", item: "C").first?.change.to == "added")
        #expect(h.firstSeen["p/C"] == at(2))
        #expect(h.lastChanged["p/N"] == at(2))
        let gone = pipeline([("C", "Applied", "")], updated: at(3))
        h.record(from: b, to: gone, now: at(3))
        #expect(h.firstSeen["p/N"] == nil)
        #expect(h.digests.last?.changes.first?.to == "removed")
    }

    @Test func ignoresRewritesWithNothingNew() {
        var h = BoardHistory()
        var prev: Board?
        for i in 0..<30 {
            let b = pipeline([("N", "Applied", "")], updated: at(1, 0).addingTimeInterval(Double(i) * 3600))
            h.record(from: prev, to: b, now: at(5))
            prev = b
        }
        #expect(h.digests.count == 2, "one at the start and one after most of a day, got \(h.digests.count)")
    }

    @Test func staysBounded() {
        var h = BoardHistory()
        var prev: Board?
        for i in 0..<1200 {
            let b = pipeline([("N\(i)", "Applied", "")], updated: at(1).addingTimeInterval(Double(i) * 60))
            h.record(from: prev, to: b, now: at(20))
            prev = b
        }
        #expect(h.digests.count <= BoardHistory.limit)
        #expect(h.firstSeen.count == 1)
        #expect(h.digests.allSatisfy { $0.changes.count <= 40 })
    }

    @Test func aYearOfUpdatesFits() {
        var h = BoardHistory()
        var prev: Board?
        let start = at(1)
        for i in 0..<(365 * 8) {
            let t = start.addingTimeInterval(Double(i) * 3 * 3600)
            let b = pipeline([("N\(i)", "Applied", "")], updated: t)
            h.record(from: prev, to: b, now: t)
            prev = b
        }
        let end = start.addingTimeInterval(365 * 86400)
        #expect(h.digests.count <= BoardHistory.limit)
        #expect(h.digests.first!.at < start.addingTimeInterval(2 * 86400), "the first days are still there")
        #expect(
            h.digests.filter { end.timeIntervalSince($0.at) < 40 * 86400 }.count == 40 * 8 - 1,
            "recent updates are untouched")
        #expect(h.digests.first!.changes.count <= 20)
    }

    @Test func futureDatesDontBreakOrder() {
        var h = BoardHistory()
        h.record(from: nil, to: pipeline([("N", "Applied", "")], updated: at(30)), now: at(2))
        #expect(h.digests.first?.at == at(2))
    }

    @Test func numbersFromText() {
        for (s, n) in [
            ("$1,149", 1149.0), ("18%", 18), ("1.2k", 1200), ("-$46", -46), ("3.", 3), ("+4", 4),
            ("2M users", 2_000_000),
        ] { #expect(BoardFacts.number(.string(s)) == n, "\(s)") }
        for s in ["", "n/a", "—", "..."] { #expect(BoardFacts.number(.string(s)) == nil, "\(s)") }
        #expect(BoardFacts.number(.string("1.2.3")) == nil)
    }
}

@Suite struct GoalTests {
    @Test func weeklyGrowthStartsMonday() {
        var h = BoardHistory()
        let before = pipeline([("A", "Applied", "")], updated: at(28, month: 11))
        let mon = pipeline([("A", "Applied", ""), ("B", "Applied", "")], updated: at(30, month: 11))
        let wed = pipeline([("A", "Offer", ""), ("B", "Applied", ""), ("C", "Applied", "")], updated: at(2))
        h.record(from: nil, to: before, now: at(28, month: 11))
        h.record(from: before, to: mon, now: at(30, month: 11))
        h.record(from: mon, to: wed, now: at(2))
        let week = Goal(title: "Apply", board: "b", metric: "rows/p", target: 5, period: .week)
        #expect(week.progress(wed, h, now: at(2), calendar: cal) == 2, "one on Monday, one on Wednesday")
        #expect(
            Goal(title: "T", board: "b", metric: "rows/p", target: 5, period: .total).progress(
                wed, h, now: at(2), calendar: cal) == 3)
        #expect(
            Goal(title: "T", board: "b", metric: "status/p/status/Interview", target: 1, period: .total).progress(
                wed, h, now: at(2), calendar: cal) == 0, "none yet is zero, not missing")
        #expect(
            Goal(title: "T", board: "b", metric: "stat/Gone", target: 1, period: .total).progress(
                wed, h, now: at(2), calendar: cal) == nil)
        #expect(
            week.progress(wed, BoardHistory(), now: at(2), calendar: cal) == 0,
            "no history yet is zero, never the whole board")
        #expect(week.periodKey(at(2), cal) == week.periodKey(at(6), cal))
        #expect(week.periodKey(at(2), cal) != week.periodKey(at(8), cal))
    }
}

@Suite struct LooseEndTests {
    func find(
        _ b: Board, _ h: BoardHistory = BoardHistory(), unread: [InboxEvent] = [], jobs: [CronJob] = [],
        now: Date = at(2)
    ) -> [LooseEnd] {
        LooseEnd.find(boards: [b], history: ["b": h], unread: unread, jobs: jobs, now: now, calendar: cal)
    }

    @Test func soonOverdueAndQuiet() {
        var h = BoardHistory()
        h.record(
            from: nil, to: pipeline([("Quiet", "Applied", "")], updated: at(10, month: 11)), now: at(10, month: 11))
        let l = find(
            pipeline([
                ("Soon", "Interview", "2026-12-03"), ("Late", "Saved", "2026-11-20"), ("Quiet", "Applied", ""),
                ("Over", "Rejected", "2026-11-20"), ("Far", "Interview", "2026-12-20"),
            ]), h)
        #expect(l.map(\.title) == ["Soon", "Late", "Quiet"])
        #expect(l.map(\.kind) == [.soon, .overdue, .noReply])
        #expect(l[0].detail == "Next step: tomorrow")
        #expect(l[2].detail.contains("22 days"))
        #expect(l[2].prompt.contains("Don’t send it"))
    }

    @Test func todayIsNotOverdue() {
        #expect(find(pipeline([("T", "Interview", "2026-12-02")]), now: at(2, 18)).first?.kind == .soon)
    }

    @Test func recentChangeIsNotQuiet() {
        var h = BoardHistory()
        let a = pipeline([("Q", "Saved", "")], updated: at(1, month: 11))
        let b = pipeline([("Q", "Applied", "")], updated: at(29, month: 11))
        h.record(from: nil, to: a, now: at(1, month: 11))
        h.record(from: a, to: b, now: at(29, month: 11))
        #expect(find(b, h).isEmpty)
    }

    @Test func nothingKnownMeansNothingClaimed() {
        #expect(find(pipeline([("Q", "Applied", "")])).isEmpty, "without a date or history it must not guess")
    }

    @Test func failingStaleAndUnread() {
        let j = CronJob([
            "id": "j", "name": "Refresh", "prompt": "Update ~/.hermes/hermsight/boards/b.json", "last_status": "ok",
            "enabled": true,
        ])!
        let bad = CronJob([
            "id": "k", "name": "Backup", "prompt": "x", "last_status": "error", "last_error": "no disk",
            "enabled": true,
        ])!
        let old = InboxEvent(
            id: "e", kind: .done, title: "Trip plan", body: "", sessionID: "s", date: at(28, month: 11))
        let l = find(pipeline([], updated: at(29, month: 11)), unread: [old], jobs: [j, bad])
        #expect(l.map(\.kind) == [.failing, .stale, .unread])
        #expect(find(pipeline([], updated: at(29, month: 11))).isEmpty, "a board nobody scheduled isn't stale")
    }

    /// A flight on a date with no time was shown as "tomorrow at 12:00 AM".
    @Test func dateWithoutTimeHasNoTime() {
        let trip = board(
            """
            {"title":"Trip","widgets":[{"type":"timeline","items":[
            {"id":"f","title":"Flight","detail":"7:40 AM","date":"2026-12-03"},
            {"id":"h","title":"Hotel","date":"2026-12-02"},
            {"id":"m","title":"Meeting","date":"2026-12-03T09:30:00"}]}]}
            """)
        let l = find(trip, now: at(2, 15))
        let flight = l.first { $0.title == "Flight" }
        #expect(flight?.detail == "tomorrow")
        #expect(flight?.allDay == true)
        #expect(l.first { $0.title == "Hotel" }?.detail == "today", "a whole day isn't over at midnight")
        let meeting = l.first { $0.title == "Meeting" }
        #expect(meeting?.allDay == false)
        #expect(meeting?.detail.hasPrefix("tomorrow at ") == true)
        guard case .timeline(let e) = trip.widgets[0].content else {
            Issue.record("not a timeline")
            return
        }
        #expect(e.map(\.allDay) == [true, true, false])
        #expect(HermesDate.label(e[0].date!, allDay: true) == e[0].date!.formatted(date: .abbreviated, time: .omitted))
        #expect(!HermesDate.label(e[2].date!, allDay: false).contains("12:00"))
        let r = BoardReminder.upcoming([trip], now: at(2, 6), calendar: cal)
        #expect(r.first { $0.title == "Flight" }?.body == "Trip, today", "a whole day is reminded at nine")
    }

    @Test func dateOnlyIsRecognised() {
        #expect(HermesDate.isDateOnly("2026-12-21"))
        #expect(HermesDate.isDateOnly(" 2026-12-21 "))
        for v: JSONValue in ["2026-12-21T07:40", "2026-12-21 07:40:00Z", "21 Dec", 1_766_000_000, nil, "2026-13-01"] {
            #expect(!HermesDate.isDateOnly(v), "\(v)")
        }
    }

    @Test func remindersSkipFinishedAndPast() {
        let r = BoardReminder.upcoming(
            [
                pipeline([
                    ("A", "Interview", "2026-12-05"), ("B", "Rejected", "2026-12-05"), ("C", "Saved", "2026-11-01"),
                    ("D", "Saved", "2027-06-01"),
                ])
            ], now: at(2), calendar: cal)
        #expect(r.map(\.title) == ["A"])
        #expect(cal.component(.hour, from: r[0].fire) == 9)
    }
}

@Suite struct PlaybookTests {
    @Test func blanks() {
        let p = Playbook(title: "x", steps: ["Read {{ Link }} and {{who}}", "Again {{link}}", "  "])
        #expect(p.blanks == ["Link", "who"])
        #expect(p.filled(["link": "https://a.b", "WHO": "Sam"]) == ["Read https://a.b and Sam", "Again https://a.b"])
        #expect(p.sharedBlank == "Link")
        #expect(Playbook(title: "y", steps: ["no blanks {{}} {x}"]).blanks.isEmpty)
        #expect(
            p.filled(["link": "{{who}}", "who": "Z"])[0] == "Read {{who}} and Z", "a value is never expanded again")
    }

    @Test func mergeKeepsNewestAndDeletions() {
        var a = ProState()
        var b = ProState()
        a.playbooks = [
            Playbook(id: "1", title: "old", steps: [], updatedAt: at(1)),
            Playbook(id: "2", title: "mine", steps: [], updatedAt: at(1)),
        ]
        b.playbooks = [
            Playbook(id: "1", title: "new", steps: [], updatedAt: at(2)),
            Playbook(id: "3", title: "theirs", steps: [], updatedAt: at(1)),
        ]
        var gone = Playbook(id: "2", title: "mine", steps: [], updatedAt: at(3))
        gone.deleted = true
        b.playbooks.append(gone)
        let m = a.merged(with: b, now: at(4))
        #expect(m.playbooks.map(\.id) == ["1", "2", "3"])
        #expect(m.playbooks[0].title == "new")
        #expect(m.playbooks[1].deleted)
        a.ledger = [.init(id: "x", kind: .closed, at: at(1))]
        b.ledger = [.init(id: "x", kind: .closed, at: at(1)), .init(id: "y", kind: .closed, at: at(2))]
        #expect(a.merged(with: b).ledger.map(\.id) == ["x", "y"])
        #expect(
            a.merged(with: b)
                .encoded()
                == a.merged(with: b)
                .merged(with: b)
                .encoded(), "merging twice changes nothing")
        #expect(ProState.decode(m.encoded())?.playbooks == m.playbooks)
        #expect(ProState.decode("{\"rules\":\"broken\",\"goals\":[]}")?.rules == [])
    }
}

@Suite struct MomentumTests {
    @Test func cannotBeEarnedTwiceOrFarmed() {
        var l: [Momentum.Entry] = []
        for _ in 0..<3 { if let e = Momentum.award(.checked, "a", to: l, now: at(2), calendar: cal) { l.append(e) } }
        #expect(l.count == 1)
        for i in 0..<40 {
            if let e = Momentum.award(.checked, "k\(i)", to: l, now: at(2), calendar: cal) { l.append(e) }
        }
        #expect(l.count == Momentum.Kind.checked.dailyLimit)
        #expect(Momentum.award(.checked, "tomorrow", to: l, now: at(3), calendar: cal) != nil)
    }

    @Test func levels() {
        #expect(Momentum.level([]).number == 1)
        #expect(Momentum.level([]).title == "Level 1", "a plain name, not a word a newcomer has to decode")
        #expect(Momentum.level([]).fraction == 0)
        let l = (0..<13).map { Momentum.Entry(id: "\($0)", kind: .checked, at: at(1)) }  // 52 points
        #expect(Momentum.level(l).number == 2)
        #expect(Momentum.level(l).floor == 50)
        #expect(Momentum.level(l).next == 150)
        #expect(Momentum.level(l).title == "Level 2")
    }

    @Test func celebrationsSayWhatHappened() {
        let first = [Momentum.Entry(id: "a", kind: .handedOff, at: at(1))]
        let badge = Momentum.celebration(from: [], to: first)
        #expect(badge?.title == "New badge: First flight")
        #expect(badge?.body == "You handed your first task to Hermes.")
        let before = (0..<12).map { Momentum.Entry(id: "\($0)", kind: .checked, at: at(1)) }  // 48 points
        let up = Momentum.celebration(from: before, to: before + [.init(id: "x", kind: .checked, at: at(1))])
        #expect(up?.title == "You reached level 2")
        #expect(up?.body.contains("Points") == true)
        #expect(Momentum.celebration(from: first, to: first) == nil)
    }

    @Test func restDaysCostNothing() {
        // Three productive days in each of three weeks, then nothing yet this week.
        var l: [Momentum.Entry] = []
        for (m, d) in [(11, 9), (11, 11), (11, 13), (11, 16), (11, 20), (11, 22), (11, 23), (11, 24), (11, 25)] {
            l.append(.init(id: "\(m)-\(d)", kind: .closed, at: at(d, month: m)))
        }
        #expect(Momentum.steadyWeeks(l, now: at(1), calendar: cal).run == 3)
        l.append(.init(id: "chat", kind: .handedOff, at: at(1)))
        #expect(Momentum.activeDays(l, inWeekOf: at(1), calendar: cal).isEmpty, "only sending messages is not progress")
        #expect(Momentum.steadyWeeks(l, now: at(20), calendar: cal).run == 0)
        #expect(Momentum.steadyWeeks(l, now: at(20), calendar: cal).total == 3)
    }

    @Test func badgesAndRecap() {
        let l = (0..<6).map { Momentum.Entry(id: "\($0)", kind: .closed, at: at(2)) }
        let b = Momentum.badges(l, now: at(2), calendar: cal).first { $0.id == "closer" }!
        #expect(b.tier == 1)
        #expect(b.tierName == "Bronze")
        #expect(b.nextTarget == 25)
        #expect(abs(b.fraction - 0.05) < 0.001)
        #expect(Set(Momentum.badges([], now: at(2)).map(\.id)).count == Momentum.badges([], now: at(2)).count)
        #expect(Momentum.recap(l, now: at(2), calendar: cal).thisWeek[.closed] == 6)
        #expect(Momentum.recap(l, now: at(9), calendar: cal).lastWeek[.closed] == 6)
    }
}

@Suite struct BriefAndExportTests {
    @Test func emptyBriefIsHonest() {
        let b = Brief(waiting: [], loose: [], results: [], boards: [], goals: [], next: [])
        #expect(b.isEmpty)
        #expect(b.headline == "All caught up")
    }

    @Test func briefReads() {
        let l = LooseEnd(id: "1", kind: .noReply, title: "Contoso", detail: "Applied, quiet for 9 days", prompt: "")
        let b = Brief(
            waiting: [.init(id: "w", title: "Approve a command", link: .chat("s1"))], loose: [l],
            results: [InboxEvent(id: "a", kind: .done, title: "Trip", body: "Booked.", date: at(1))],
            boards: [("jobs", "Jobs", 2, "One interview.")], goals: [("Apply", 2, 5)], next: [])
        #expect(b.headline == "1 waiting on you, 1 finished, 1 board changed, 1 slipping")
        #expect(b.spoken.hasPrefix("Needs you. Approve a command. Finished. Trip: Booked."))
        // Every line leads somewhere.
        #expect(b.sections.flatMap(\.items).allSatisfy { $0.link != nil })
        #expect(b.sections.map(\.title) == ["Needs you", "Finished", "Changed on your boards", "Slipping", "Goals"])
    }

    @Test func csvIsSafe() {
        let b = board(
            "{\"widgets\":[{\"type\":\"table\",\"columns\":[\"a\",\"b\"],\"rows\":[[\"=HYPERLINK(1)\",\"x, \\\"y\\\"\"],[\"-5\",\"line\\nbreak\"],[\"@cmd\",null]]}]}"
        )
        guard case .table(let t) = b.widgets[0].content else {
            Issue.record("no table")
            return
        }
        #expect(
            BoardExport.csv(t) == "\u{FEFF}A,B\r\n'=HYPERLINK(1),\"x, \"\"y\"\"\"\r\n-5,\"line\nbreak\"\r\n'@cmd,\r\n")
    }

    @Test func markdownHasEverything() {
        let m = BoardExport.markdown(pipeline([("N|x", "Applied", "")]))
        #expect(m.contains("# Jobs"))
        #expect(m.contains("| Company | Status | Next step |"))
        #expect(m.contains("N\\|x"))
    }
}

@Suite struct PairingTests {
    let code = String(repeating: "c", count: 43), key = String(repeating: "k", count: 64)
    @Test func reads() throws {
        let l = try #require(
            PairLink(
                " hermsight://pair?u=https%3A%2F%2Fmac.tail1.ts.net%3A44300&c=\(code)&k=\(key)&n=sam%20b\n"))
        #expect(l.base.absoluteString == "https://mac.tail1.ts.net:44300")
        #expect(l.username == "sam b")
        #expect(l.hostName == "mac.tail1.ts.net")
        #expect(PairLink("HERMSIGHT://PAIR?u=https://a.b&c=\(code)&k=\(key)")?.username == "hermes")
    }
    @Test(arguments: [
        "", "https://example.com", "hermsight://new?text=hi", "hermsight://pair",
        "hermsight://pair?u=https://a.b",
        "hermsight://pair?u=http://evil.example&c=CODE&k=KEY",
        "hermsight://pair?u=https://a:b@c.d&c=CODE&k=KEY",
        "hermsight://pair?u=ftp://x&c=CODE&k=KEY", "hermsight://pair?u=a.b&c=CODE&k=KEY",
        "hermsight://pair?u=https://a.b&c=x&k=KEY",
    ])
    func refuses(_ s: String) {
        #expect(
            PairLink(s.replacingOccurrences(of: "CODE", with: code).replacingOccurrences(of: "KEY", with: key)) == nil)
    }

    func d(
        _ e: URLError.Code?, host: String = "mac.tail1.ts.net", offline: Bool = false, ts: Bool = true,
        status: Int? = nil
    ) -> Diagnosis {
        Doctor.classify(host: host, offline: offline, tailscale: ts, error: e, status: status, probe: nil)
    }

    @Test func doctorNamesTheProblem() {
        #expect(d(.cannotFindHost, ts: false) == .tailscaleOff)
        #expect(d(.timedOut, ts: false) == .tailscaleOff)
        #expect(d(.timedOut, host: "100.64.0.2", ts: false) == .tailscaleOff)
        #expect(d(.cannotFindHost) == .otherAccount)
        #expect(d(.timedOut) == .asleep)
        #expect(d(.cannotConnectToHost) == .refused)
        #expect(d(.cannotFindHost, offline: true, ts: false) == .phoneOffline)
        #expect(d(.notConnectedToInternet) == .phoneOffline)
        #expect(d(.secureConnectionFailed) == .certificate)
        #expect(d(nil, status: 502) == .hermesStopped)
        #expect(d(nil, status: 200) == .notHermes)
        #expect(d(nil, status: 404) == .notHermes)
        #expect(
            d(.cannotFindHost, host: "nope.example.com", ts: false)
                == .strange("The address “nope.example.com” doesn’t exist."))
        #expect(
            d(.timedOut, host: "hermes.example.com", ts: false) == .asleep, "a public address doesn't need Tailscale")
    }

    @Test func everyProblemSaysWhatToDo() {
        for x: Diagnosis in [
            .phoneOffline, .tailscaleOff, .otherAccount, .asleep, .hermesStopped, .refused, .notHermes, .certificate,
            .strange("x"),
        ] {
            #expect(!x.steps.isEmpty)
            #expect(!x.title.isEmpty)
        }
    }
}

@Suite struct SealedAlertTests {
    private func vectors() throws -> (Data, [JSONValue]) {
        let u = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "../../../bridge/tests/sealed_vectors.json")
        let v = try JSONValue.parse(Data(contentsOf: u))
        return (Data(base64Encoded: v["key"].string!)!, v["alerts"].array!)
    }

    /// Locked by the Python plugin, opened here.
    @Test func opensWhatTheComputerLocked() throws {
        let (key, all) = try vectors()
        #expect(all.count >= 4)
        for v in all {
            let a = try #require(SealedAlert.open(v["sealed"].string!, key: key))
            #expect(a.title == v["title"].string)
            #expect(a.kind == v["kind"].string)
            #expect(a.body.hasPrefix(v["starts"].string!) || a.body.isEmpty)
            #expect(a.prompt ?? "" == v["prompt"].string)
            #expect(a.session ?? "" == v["session"].string)
            #expect(a.board ?? "" == v["board"].string)
            #expect(a.generation ?? 0 == v["generation"].int)
        }
    }

    @Test func refusesAnythingElse() throws {
        let (key, all) = try vectors()
        let good = all[1]["sealed"].string!
        #expect(SealedAlert.open(good, key: SealedAlert.newKey()) == nil, "another phone's key")
        #expect(SealedAlert.open(good, key: Data(key.prefix(31))) == nil)
        #expect(SealedAlert.open("", key: key) == nil)
        #expect(SealedAlert.open("not base64 !!", key: key) == nil)
        #expect(SealedAlert.open(String(repeating: "A", count: 5000), key: key) == nil)
        for i in stride(from: 0, to: good.count - 1, by: 41) {
            var c = Array(good)
            c[i] = c[i] == "A" ? "B" : "A"
            #expect(SealedAlert.open(String(c), key: key) == nil, "changed at \(i)")
        }
        #expect(SealedAlert.open(String(good.dropLast(8)), key: key) == nil)
    }

    @Test func unlocksWhatIsShown() throws {
        let (key, all) = try vectors()
        func content(_ e: String) -> UNMutableNotificationContent {
            let c = UNMutableNotificationContent()
            c.title = "Hermes"
            c.body = "Open Hermsight"
            c.userInfo = ["event": "x", "e": e]
            return c
        }
        let c = content(all[1]["sealed"].string!)
        #expect(SealedAlert.unlock(c, key: key))
        #expect(c.title == "Approval needed")
        // Shown as what it does. The command itself is one tap away in the app.
        #expect(c.body == "Delete the x folder in temporary files")
        #expect(c.categoryIdentifier == "approval")
        #expect(c.userInfo["prompt"] as? String == "p1")
        #expect(c.userInfo["generation"] as? Int == 7)
        #expect(c.userInfo["e"] == nil)
        for k in [nil, SealedAlert.newKey()] {
            let d = content(all[1]["sealed"].string!)
            #expect(!SealedAlert.unlock(d, key: k))
            #expect(d.title == "Hermes")
            #expect(d.categoryIdentifier == "", "no Approve button on something that can't be read")
        }
    }

    @Test func lengthSaysNothing() throws {
        let (_, all) = try vectors()
        #expect(all[0]["sealed"].string!.count == all[1]["sealed"].string!.count)
    }

    @Test func addressesAreRenewed() {
        let u = URL(string: "https://relay.example")!
        let a = RelayAddress(relay: u, address: "x", token: "t", at: .now)
        #expect(a.isFresh(relay: u, token: "t"))
        #expect(!a.isFresh(relay: u, token: "new"))
        #expect(!a.isFresh(relay: URL(string: "https://other.example")!, token: "t"))
        #expect(!a.isFresh(relay: u, token: "t", now: .now.addingTimeInterval(15 * 86400)))
    }

    @Test func relayMustBeSecure() async {
        await #expect(throws: HermesError.badAddress) {
            _ = try await RelayAddress.register(URL(string: "http://relay.example")!, token: "t", sandbox: false)
        }
    }
}

@Suite struct DateTests {
    @Test func readsEveryShapeHermesUses() {
        func utc(_ s: String) -> Double? { HermesDate.parse(.string(s))?.timeIntervalSince1970 }
        #expect(utc("2026-12-02T18:37:57+00:00") == 1_796_236_677)
        #expect(utc("2026-12-02T18:37:57Z") == 1_796_236_677)
        #expect(utc("2026-12-02T13:37:57-05:00") == 1_796_236_677)
        #expect(utc("2026-12-02T13:37:57-0500") == 1_796_236_677)
        #expect(utc("2026-12-02 18:37:57Z") == 1_796_236_677)
        #expect(abs(utc("2026-12-02T18:37:57.250000+00:00")! - 1_796_236_677.25) < 0.0001)
        #expect(utc("2024-02-29T00:00:00Z") == 1_709_164_800)
        #expect(utc("1970-01-01T00:00:00Z") == 0)
        #expect(utc("1969-12-31T23:59:59Z") == -1)
        #expect(utc("2000-03-01T00:00:00+05:30") == 951_849_000)
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        for (s, h, m) in [("2026-07-04", 0, 0), ("2026-07-04 09:30", 9, 30), ("2026-07-04T09:30:15", 9, 30)] {
            let d = HermesDate.parse(.string(s))!
            #expect(c.component(.day, from: d) == 4)
            #expect(c.component(.hour, from: d) == h)
            #expect(c.component(.minute, from: d) == m)
        }
    }
    @Test(arguments: [
        "", "soon", "2026", "2026-13-01", "2026-00-10", "2026-12-32", "Thu 10:00", "2026-12-02Tjunk",
        "2026-12-02T25:99", "12/02/2026", "2026-12-02T10:00:00+99:00", "2026-12-02T10:00:00.",
        "2026-12-02 extra words here",
    ])
    func refuses(_ s: String) { #expect(HermesDate.parse(.string(s)) == nil) }
    /// Same answer as Apple's parser on a wide spread of instants.
    @Test func agreesWithApple() throws {
        for i in stride(from: -2_000_000_000.0, to: 4_000_000_000, by: 37_777_777) {
            let d = Date(timeIntervalSince1970: i.rounded())
            #expect(HermesDate.parse(.string(d.formatted(.iso8601))) == d, "\(d)")
        }
    }
}

@Suite struct RepeatTests {
    private func ev(_ t: String, _ p: JSONValue = [:]) -> GatewayEvent {
        GatewayEvent(type: t, sessionID: "s", payload: p)
    }

    @Test func theSameAnswerTwiceIsShownTwice() {
        var t = Transcript()
        for n in 1...2 {
            t.addLocal(id: "q\(n)", text: "Is it done?", attachments: [], date: .now)
            t.setDelivery("q\(n)", .sent)
            t.apply(ev("message.start"))
            t.apply(ev("message.complete", ["text": "Yes.", "status": "complete"]))
        }
        #expect(
            t.items.filter {
                if case .assistant = $0.content { return true }
                return false
            }.count == 2)
        t.apply(ev("message.complete", ["text": "Yes.", "status": "complete"]))
        #expect(
            t.items.filter {
                if case .assistant = $0.content { return true }
                return false
            }.count == 2, "but a repeat of the same event is not")
    }

    @Test func aFinishedTurnIsNotWaiting() {
        var t = Transcript()
        t.apply(
            GatewayEvent(
                type: "approval.request", sessionID: "s",
                payload: ["prompt_id": "p", "kind": "approval", "command": "x", "execution_generation": 3],
                generation: 3))
        #expect(t.prompts.count == 1)
        t.apply(
            GatewayEvent(
                type: "message.complete", sessionID: "s", payload: ["text": "", "status": "interrupted"], generation: 3)
        )
        #expect(t.prompts.isEmpty)
    }
}

@Suite struct FinderTests {
    private let boards = [
        Board(
            id: "b",
            json:
                "{\"title\":\"Job search\",\"summary\":\"Two interviews\",\"widgets\":[{\"id\":\"p\",\"type\":\"table\",\"columns\":[{\"key\":\"c\"},{\"key\":\"role\"},{\"key\":\"u\"}],\"rows\":[{\"id\":\"1\",\"c\":\"Northwind\",\"role\":\"Senior PM\",\"u\":\"https://secret.example/PM\"},{\"id\":\"2\",\"c\":\"Café Résumé\",\"role\":\"Cook\"}]},{\"id\":\"t\",\"type\":\"checklist\",\"items\":[{\"id\":\"a\",\"title\":\"Call Northwind\"}]}]}"
        )!
    ]
    private let events = [
        InboxEvent(
            id: "e", kind: .done, title: "Trip", body: "Flights to Lisbon from Northwind Air", sessionID: "s",
            date: .now)
    ]
    private func find(_ q: String) -> [Finder.Hit] {
        Finder.search(q, boards: boards, results: events, playbooks: Playbook.starters, jobs: [])
    }

    @Test func findsAcrossEverything() {
        #expect(find("northwind").map(\.title) == ["Northwind", "Call Northwind", "Trip"], "names before mentions")
        #expect(find("senior north").map(\.title) == ["Northwind"], "every word, in any order")
        #expect(find("cafe resume").first?.title == "Café Résumé", "accents don't matter")
        #expect(find("lisbon").first?.place == .result(events[0]))
        #expect(find("interviews").first?.place == .board("b"))
        #expect(
            find("meeting").contains {
                if case .playbook = $0.place { return true }
                return false
            })
        #expect(find("").isEmpty)
        #expect(find("   ").isEmpty)
        #expect(find("zzz").isEmpty)
        #expect(find("secret").isEmpty, "addresses aren't something people look for")
    }
}

@Suite struct ForwardCompatibleTests {
    /// A newer version may add a kind this one doesn't know. Dropping the whole list would delete it everywhere.
    @Test func oneStrangeEntryCostsOnlyItself() throws {
        var s = ProState()
        s.rules = [
            WatchRule(board: "a", boardTitle: "A", kind: .changed),
            WatchRule(board: "b", boardTitle: "B", kind: .stale),
        ]
        s.ledger = [.init(id: "1", kind: .goal, at: .now), .init(id: "2", kind: .checked, at: .now)]
        var v = try #require(try JSONValue.parse(s.encoded()).object)
        var rules = try #require(v["rules"]?.array)
        rules.insert(["id": "new", "kind": "from_the_future"], at: 1)
        rules.append(.null)
        rules.append("text")
        v["rules"] = .array(rules)
        var ledger = try #require(v["ledger"]?.array)
        ledger.insert(["id": "3", "kind": "unheard_of", "at": "2026-01-01T00:00:00Z"], at: 0)
        v["ledger"] = .array(ledger)
        v["goals"] = "not a list"
        let back = try #require(ProState.decode(String(decoding: JSONValue.object(v).data(), as: UTF8.self)))
        #expect(back.rules.map(\.board) == ["a", "b"])
        #expect(back.ledger.map(\.id) == ["1", "2"])
        #expect(back.goals.isEmpty)
    }

    @Test func twoUpdatesInOneSecondStayTwo() throws {
        var h = BoardHistory()
        var last: Board?
        for n in 1...5 {
            let b = try #require(
                Board(
                    id: "b",
                    json:
                        #"{"updated_at":"2026-01-01T00:00:00Z","widgets":[{"id":"s","type":"stats","items":[{"label":"n","value":\#(n)}]}]}"#
                ))
            h.record(from: last, to: b)
            last = b
        }
        #expect(h.digests.count == 5)
        #expect(Set(h.digests.map(\.id)).count == 5)
    }
}

@Suite struct NoLimitTests {
    /// A plugin before 1.6.4 watches only the alerts named in "active". One left out would stop without a word.
    @Test func theComputerWatchesEveryAlert() throws {
        var s = ProState()
        s.rules = (1...5).map { WatchRule(board: "b\($0)", boardTitle: "B", kind: .changed) }
        s.rules[4].deleted = true
        let doc = try #require(s.forComputer()?.object)
        #expect(doc["active"]?.array?.compactMap(\.string) == s.rules.prefix(4).map(\.id))
        #expect(doc["rules"]?.array?.count == 5, "a deletion still has to reach the other devices")
    }

    @Test func keepsAsManyAsThereAre() throws {
        var s = ProState()
        s.rules = (1...5).map { WatchRule(board: "b\($0)", boardTitle: "B", kind: .changed) }
        s.goals = (1...5).map { Goal(title: "Goal \($0)", board: "b", metric: "stat/n", target: 1, period: .week) }
        s.playbooks = (1...5).map { Playbook(title: "Playbook \($0)", steps: ["Do it"]) }
        let text = String(decoding: try #require(s.forComputer()).data(), as: UTF8.self)
        let back = ProState().merged(with: try #require(ProState.decode(text)))
        #expect(back.rules.map(\.id) == s.rules.map(\.id))
        #expect(back.goals.map(\.id) == s.goals.map(\.id))
        #expect(back.playbooks.map(\.id) == s.playbooks.map(\.id))
    }
}
