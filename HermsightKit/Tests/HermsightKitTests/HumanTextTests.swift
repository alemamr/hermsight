import Foundation
import Testing

@testable import HermsightKit

/// The shapes a real set of scheduled jobs produced on 2026-12-19, with the words changed: jobs named for programs,
/// reports laid out for a chat app, and a script that died with a traceback. The app showed all of it as it came.
/// Every test here fails if a main line of text goes back to that.
@Suite struct HumanTextTests {
    static let names = [
        "manager-status-relay", "proactive-brief", "ats-recovery", "manager-job-report", "job_search_daily",
        "weeklyBackupCheck", "heartbeat", "ai-inbox-triage.py", "ios-build-watch",
    ]

    static let sectioned = """
        📋 Job search — daily brief · Dec 19, 9:00 AM

        ✅ Jobs I've prepared (not yet applied):
        • Biomedical technician at Northwind  · Cleveland OH — I've filled the form and need your go-ahead
        • Service engineer (field) at Contoso · Akron/Cleveland OH — I've filled the form and need your go-ahead
        • Equipment specialist at Fabrikam · Columbus OH — I've filled the form and need your go-ahead
        • Totals: this week (12), all time (48)

        🔴 Needs you (2):
        • Reply with the newest 6-digit code that was texted to you at 8:09 AM
        • Choose a location for the second role: Columbus (about 2h) or wait

        📡 Watching:
        • Three company pages for new openings
        """

    static let labelled = """
        Manager summary, Sat Dec 19 9:05 AM
        Status: everything scheduled ran, and one report failed on a change in a log file (already fixed).
        Money: $412.80 spent this month across two services, under the limit you set.
        Next: the weekly review runs Sunday at 6 PM.
        """

    static let traceback = """
        Script exited with code 1
        stderr: Traceback (most recent call last):
          File "/home/sam/.hermes/scripts/manager_job_report.py", line 42, in <module>
            main()
          File "/home/sam/.hermes/scripts/manager_job_report.py", line 31, in main
            for entry in data.get("log", []):
        AttributeError: 'list' object has no attribute 'get'
        """

    @Test(arguments: names) func aJobIsCalledSomethingAPersonCanRead(_ name: String) {
        let title = PlainName.title(name)
        #expect(HumanText.problems(in: title).isEmpty, "\(title)")
        #expect(title.first?.isUppercase == true || title.hasPrefix("iOS"))
        #expect(!title.contains("-") && !title.contains("_"))
    }

    @Test func namesKeepWhatAPersonWrote() {
        #expect(PlainName.title("manager-status-relay") == "Manager status relay")
        #expect(PlainName.title("ats-recovery") == "ATS recovery")
        #expect(PlainName.title("ai-inbox-triage.py") == "AI inbox triage")
        #expect(PlainName.title("ios-build-watch") == "iOS build watch")
        #expect(PlainName.title("weeklyBackupCheck") == "Weekly backup check")
        // Already a name: left exactly as it is.
        #expect(PlainName.title("Board: Job search") == "Board: Job search")
        #expect(PlainName.title("Morning brief") == "Morning brief")
    }

    @Test func aReportLaidOutForChatBecomesHeadingsAndLists() {
        let r = ResultText(Self.sectioned)
        let blocks = Markdown.parse(r.markdown)
        let headings = blocks.compactMap { b -> String? in
            if case .heading(_, let t) = b { return t }
            return nil
        }
        #expect(headings.count == 4)
        #expect(headings[1].contains("Jobs I've prepared"))
        let lists = blocks.filter {
            if case .list = $0 { true } else { false }
        }
        #expect(lists.count == 3)
        #expect(r.sections.map(\.items.count) == [0, 4, 2, 1])
    }

    @Test func aPreviewSaysWhatIsInTheReport() {
        let s = ResultText(Self.sectioned).summary
        #expect(s == "Jobs I've prepared (not yet applied): 4 · Needs you (2) · Watching: 1")
        #expect(HumanText.problems(in: s).isEmpty)
        // Labelled lines: the first thing it says, without the line that only names the job and the time.
        let l = ResultText(Self.labelled).summary
        #expect(l.hasPrefix("Status: everything scheduled ran"))
        #expect(!l.contains("9:05"))
        #expect(!HumanText.isCutMidWord(l, from: Self.labelled))
    }

    @Test func labelledLinesStandApart() {
        let md = ResultText(Self.labelled).markdown
        #expect(md.contains("**Status:** everything scheduled ran"))
        #expect(md.contains("\n\n**Money:**"))
    }

    /// An alert carries the report with its lines run together. The preview and the page still find the structure.
    @Test func aReportRunTogetherIsPulledApartAgain() {
        let flat = Self.sectioned.split(whereSeparator: \.isNewline).joined(separator: " ")
        let r = ResultText(flat)
        #expect(r.sections.filter { !$0.items.isEmpty }.count == 3)
        #expect(r.summary.contains("Needs you (2)"))
    }

    /// Labelled lines run together have no bullets to split on. The labels themselves say where the lines were.
    @Test func labelledLinesRunTogetherArePulledApartToo() {
        let flat = Self.labelled.split(whereSeparator: \.isNewline).joined(separator: " ")
        let r = ResultText(flat)
        #expect(r.summary.hasPrefix("Status: everything scheduled ran"))
        #expect(r.markdown.contains("**Money:** $412.80"))
        // A sentence that merely contains a colon is not a label.
        let prose =
            "The plan is simple: wait. Nothing else changed today and the totals match what the bank says they are."
        #expect(ResultText(prose).markdown == prose)
    }

    /// "12:30 PM: 14 new emails" lost its time and read "PM: 14 new emails". AM and PM belong to the time.
    @Test func theTimeKeepsItsPM() {
        let flat =
            "Inbox triage, 12:30 PM: 14 new emails. 11 filed (receipts, newsletters, Amazon seller notices). 2 need you personally: Dana Ortega asks to move Thursday's call to Friday."
        let r = ResultText(flat)
        #expect(!r.summary.hasPrefix("PM"), "\(r.summary)")
        #expect(r.summary.contains("12:30 PM: 14 new emails"), "\(r.summary)")
        #expect(!r.markdown.contains("**PM:**"))
        #expect(!ResultText("Checked at 9:05\nAM: all quiet").markdown.contains("**AM:**"))
    }

    /// The shape a job should write: a sentence that says it all, then sections in markdown. Nothing to repair.
    static let wellWritten = """
        Two things need you today, and everything scheduled ran.

        ## Needs you
        - Reply with the code for the technician application
        - Pick a location for the second role

        ## Done for you
        - Applied to three roles
        - Updated the job search board
        - Checked the two company pages

        ## Still moving
        - The weekly review, due Sunday
        """

    @Test func aReportsOwnHeadlineLeadsTheRow() {
        let good = ResultText(Self.wellWritten)
        #expect(good.headline == "Two things need you today, and everything scheduled ran.")
        #expect(good.summary == "Needs you: 2 · Done for you: 3 · Still moving: 1")
        // It is laid out exactly as it was written.
        #expect(Markdown.parse(good.markdown) == Markdown.parse(Self.wellWritten))
        // A report that opens with a heading is called by it, without the time the job stamped on it.
        #expect(ResultText(Self.sectioned).headline == "Job search — daily brief")
        // One that opens with the job's name and the time has no headline of its own.
        #expect(ResultText(Self.labelled).headline.isEmpty)
        let e = Self.result("h1", "manager-status-relay", Self.wellWritten)
        #expect(e.headline == "Two things need you today, and everything scheduled ran.")
        #expect(e.displaySummary == "Needs you: 2 · Done for you: 3 · Still moving: 1")
        // A chat's result is named for the chat.
        #expect(InboxEvent(id: "c", kind: .done, title: "Trip", body: Self.wellWritten, date: Self.now).headline == nil)
    }

    /// The plugin titles a failure "<job name> failed". The name in it is the job's, and reads like one.
    @Test func aFailedRunIsNamedForItsJobInPlainWords() {
        let failed = InboxEvent(
            id: "f1", kind: .failed, title: "manager-job-report failed", body: "Script exited with code 1", jobID: "j1",
            date: .now)
        #expect(failed.displayTitle == "Manager job report failed")
        #expect(HumanText.problems(in: failed.displayTitle).isEmpty)
        // A name the person chose is used here too.
        PlainName.setChosen(["nightly-ledger-sweep": "Money check"])
        defer { PlainName.setChosen([:]) }
        let chosen = InboxEvent(
            id: "f2", kind: .failed, title: "nightly-ledger-sweep failed", body: "", jobID: "j2", date: .now)
        #expect(chosen.displayTitle == "Money check failed")
        // A chat that failed keeps its own words.
        let chat = InboxEvent(id: "f3", kind: .failed, title: "The upload failed", body: "", date: .now)
        #expect(chat.displayTitle == "The upload failed")
    }

    @Test func aNameThePersonChoseComesFirst() {
        // Names no other test uses: the list is shared, and tests run side by side.
        PlainName.setChosen(["cc-jobwatch": "Clinic job watch", "Nightly-Relay-Check ": "Session manager"])
        defer { PlainName.setChosen([:]) }
        #expect(PlainName.title("cc-jobwatch") == "Clinic job watch")
        #expect(PlainName.title("nightly-relay-check") == "Session manager")
        #expect(Self.job("nightly-relay-check").displayName == "Session manager")
        #expect(Self.result("n1", "nightly-relay-check", Self.labelled).displayTitle == "Session manager")
        // Nothing chosen: the last resort.
        #expect(PlainName.title("ats-recovery") == "ATS recovery")
        // Names travel with the rest of what the app keeps on the computer, and the newest wins.
        var mine = ProState()
        mine.names = [JobName(job: "cc-jobwatch", title: "Old", updatedAt: Date(timeIntervalSince1970: 1))]
        var theirs = ProState()
        theirs.names = [
            JobName(job: "CC-Jobwatch", title: "Clinic job watch", updatedAt: Date(timeIntervalSince1970: 2))
        ]
        let both = mine.merged(with: theirs, now: Date(timeIntervalSince1970: 3))
        #expect(both.chosenNames == ["cc-jobwatch": "Clinic job watch"])
        #expect(ProState.decode(both.encoded())?.chosenNames == both.chosenNames)
    }

    @Test func markdownIsLeftAsItIs() {
        let md = "## Saturday\n\n1. Breakfast\n2. Tram 28\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```python\nx: 1\n```"
        #expect(ResultText(md).markdown == md)
    }

    @Test func aFailureIsExplainedNotQuoted() {
        let f = Failure(Self.traceback)
        #expect(f.what == "The script behind it stopped partway.")
        #expect(f.why == "The data it reads has changed shape, and the script wasn’t written for the new one.")
        #expect(f.place == "manager_job_report.py, line 31")
        #expect(HumanText.problems(in: f.what).isEmpty)
        #expect(HumanText.problems(in: f.why).isEmpty)
        #expect(HumanText.problems(in: f.line).isEmpty)
        // The computer's words are kept, for the details and for Hermes.
        #expect(f.raw.contains("AttributeError"))
        #expect(f.prompt(job: "Manager job report").contains("AttributeError"))
    }

    @Test(arguments: [
        ("ModuleNotFoundError: No module named 'requests'", "A Python package it needs isn’t installed: requests."),
        (
            "FileNotFoundError: [Errno 2] No such file or directory: '/home/sam/.hermes/agent_log.json'",
            "A file it needs is missing."
        ),
        ("HTTP 409: the model is busy", "The model was busy with something else."),
        (
            "Error code: 429 - rate limit exceeded",
            "A service said it was asked too often. That usually clears by itself."
        ),
        (
            "requests.exceptions.ReadTimeout: HTTPSConnectionPool(host='api.example.com', port=443): Read timed out.",
            "It ran out of time waiting for an answer."
        ),
        (
            "Script exited with code 127\nstderr: sh: jq: command not found",
            "A command it uses isn’t installed on this computer."
        ),
        ("KeyError: 'jobs'", "The data it reads has changed: “jobs” wasn’t there."),
        ("HTTP Error 401: Unauthorized", "A service refused it. A sign-in or a key may have run out."),
    ]) func commonFailuresHaveAReason(_ error: String, _ why: String) {
        let f = Failure(error)
        #expect(f.why == why)
        #expect(HumanText.problems(in: f.line).isEmpty, "\(f.line)")
    }

    /// A file's name is for the details. In the main line it is one more word nobody chose to read.
    @Test func aMissingFileIsNamedInTheDetailsOnly() {
        let f = Failure("FileNotFoundError: [Errno 2] No such file or directory: '/home/sam/.hermes/agent_log.json'")
        #expect(f.why == "A file it needs is missing.")
        #expect(f.place == "the file is agent_log.json")
        #expect(
            Failure("KeyError: 'job_id'").why == "The data it reads has changed: something it looks for wasn’t there.")
    }

    @Test func anErrorNobodyCouldUseSaysOnlyWhatHappened() {
        let f = Failure("Script exited with code 1\nstderr: zsh: segmentation fault  ./tool")
        #expect(f.why.isEmpty)
        #expect(f.line == "The script behind it stopped partway.")
        #expect(HumanText.problems(in: f.line).isEmpty)
    }

    @Test func theCheckerCatchesWhatItIsFor() {
        for bad in [
            "manager-status-relay", "Script exited with code 1", "stderr: Traceback (most recent call last):",
            "AttributeError: 'list' object has no attribute 'get'", "Reads ~/.hermes/scripts/report.py",
            "{\"output\": \"ok\", \"exit_code\": 0}", "job_search_daily finished", "Session 4bc0e8ccb23223039b5e8beaf",
        ] {
            #expect(!HumanText.problems(in: bad).isEmpty, "should be caught: \(bad)")
        }
        for fine in [
            "Manager status relay", "Follow-ups and new openings nearby", "A 6-digit code was texted to you",
            "Read-only commands run without asking", "Jobs I've prepared (not yet applied): 4 · Needs you (2)",
            "It ran out of time waiting for an answer.", "$412.80 spent this month, under the limit you set.",
        ] {
            #expect(HumanText.problems(in: fine).isEmpty, "should pass: \(fine): \(HumanText.problems(in: fine))")
        }
    }

    @Test func shorteningStopsAtAWordOrASentence() {
        let long =
            "Everything scheduled ran overnight and one report failed. The cause was a change in a log file, which has been fixed already, and the next run is tomorrow."
        let s = HumanText.shorten(long, to: 70)
        #expect(s == "Everything scheduled ran overnight and one report failed.")
        let w = HumanText.shorten(
            "Supercalifragilistic words keep going without any full stop for a long while yet", to: 40)
        #expect(w.hasSuffix("…"))
        #expect(
            !HumanText.isCutMidWord(
                w, from: "Supercalifragilistic words keep going without any full stop for a long while yet"))
        #expect(HumanText.isCutMidWord("Supercalifragil…", from: "Supercalifragilistic words"))
    }

    // MARK: What each screen shows

    static let day = 86400.0
    static let now = Date(timeIntervalSince1970: 1_797_700_000)

    static func job(_ name: String, error: String = "", streak: Int = 0, id: String? = nil) -> CronJob {
        CronJob([
            "id": .string(id ?? name), "name": .string(name), "prompt": "Report on the week.", "schedule": "every 180m",
            "last_error": .string(error), "failure_streak": .number(Double(streak)),
            "last_run_at": .number(now.timeIntervalSince1970 - 3600),
            "next_run_at": .number(now.timeIntervalSince1970 + 7200),
        ])!
    }

    static func result(
        _ id: String, _ title: String, _ body: String, kind: InboxEvent.Kind = .cron, ago: Double = 1
    )
        -> InboxEvent
    {
        InboxEvent(
            id: id, kind: kind, title: title, body: body, jobID: kind == .cron ? title : nil, more: true,
            date: now.addingTimeInterval(-ago * day))
    }

    static var results: [InboxEvent] {
        let flat = sectioned.split(whereSeparator: \.isNewline).joined(separator: " ")
        return [
            result("a1", "proactive-brief", String(flat.prefix(600))),
            result("a2", "manager-status-relay", labelled.split(whereSeparator: \.isNewline).joined(separator: " ")),
            result("a3", "manager-job-report", traceback, kind: .failed),
            result("a4", "manager-status-relay", labelled, ago: 4),
            result("a5", "manager-status-relay", labelled, ago: 4.5),
            InboxEvent(
                id: "a6", kind: .done,
                title: "A background fan-out unit you dispatched earlier — 1 subagen",
                body: "All three are reconciled.",
                sessionID: "s1", date: now.addingTimeInterval(-3600)),
            InboxEvent(
                id: "a7", kind: .done, title: "Ibew how much do the apprenticeships pay? Agiliti brecksvill",
                body: "Everything’s in. Here is the full picture.", sessionID: "s2", date: now.addingTimeInterval(-7200)
            ),
        ]
    }

    /// Every main line on every list, in one place. The check each of them has to pass.
    static func clean(_ text: String, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let wrong = HumanText.problems(in: text)
        #expect(wrong.isEmpty, "\(what) “\(text)”: \(wrong.joined(separator: ", "))", sourceLocation: sourceLocation)
        #expect(text.count <= 230, "\(what) runs on: \(text.count) characters", sourceLocation: sourceLocation)
    }

    @Test func resultsAreNamedAndSummedUpForAPerson() {
        for e in Self.results {
            Self.clean(e.displayTitle, "a result’s title")
            Self.clean(e.displaySummary, "a result’s summary")
            #expect(!HumanText.isCutMidWord(e.displayTitle, from: e.title))
        }
        #expect(Self.results[0].displayTitle == "Proactive brief")
        #expect(Self.results[0].displaySummary.contains("Needs you (2)"))
        #expect(Self.results[2].displayTitle == "Manager job report")
        #expect(Self.results[2].displaySummary.hasPrefix("The data it reads has changed shape"))
        #expect(Self.results[5].displayTitle == "Helpers reported back")
        #expect(Self.results[6].displayTitle == "Ibew how much do the apprenticeships pay? Agiliti…")
    }

    @Test func looseEndsSayWhatIsWrongAndWhy() {
        let failing = Self.job("manager-job-report", error: Self.traceback, streak: 3)
        let ends = LooseEnd.find(boards: [], history: [:], unread: Self.results, jobs: [failing], now: Self.now)
        #expect(ends.count == 3)
        for e in ends {
            Self.clean(e.title, "a loose end’s title")
            Self.clean(e.detail, "a loose end’s detail")
            Self.clean(e.reason, "why it is listed")
            Self.clean(e.action, "its main action")
        }
        let f = ends.first { $0.kind == .failing }!
        #expect(f.title == "Manager job report")
        #expect(f.detail.hasSuffix("It has failed 3 times in a row."))
        // Hermes gets the error; the person gets it only when they ask for the details.
        #expect(f.prompt.contains("AttributeError") && f.technical.contains("Traceback"))
        let u = ends.first { $0.kind == .unread }!
        #expect(u.title == "Manager status relay")
        #expect(u.detail.hasPrefix("Unread for 4 days. Status: everything scheduled ran"))
    }

    @Test func everyLineOfTheBriefIsReadableAndLeadsSomewhere() {
        let failing = Self.job("manager-job-report", error: Self.traceback)
        let ends = LooseEnd.find(boards: [], history: [:], unread: Self.results, jobs: [failing], now: Self.now)
        let b = Brief(
            waiting: [
                .init(
                    id: "w1", title: "Tidy up the Downloads folder", detail: "Move the PDFs to Receipts",
                    link: .chat("s9"))
            ],
            loose: ends, results: Array(Self.results.prefix(3)),
            boards: [("jobs", "Job search", 2, "Two new openings.")], goals: [("Apply to five roles", 2, 5)],
            next: [("j1", "ats-recovery", Self.now.addingTimeInterval(3600))], now: Self.now)
        let items = b.sections.flatMap(\.items)
        #expect(items.count >= 7)
        for i in items {
            Self.clean(i.title, "a brief line’s title")
            Self.clean(i.detail, "a brief line’s detail")
            #expect(i.link != nil, "“\(i.title)” leads nowhere")
        }
        #expect(Set(items.map(\.id)).count == items.count)
        Self.clean(b.headline, "the brief’s headline")
        #expect(HumanText.problems(in: b.spoken).isEmpty)
    }

    @Test func aRequestSentAsANoteIsRecognised() {
        func note(_ title: String, _ body: String) -> InboxEvent {
            InboxEvent(id: title, kind: .note, title: title, body: body, sessionID: "child", date: Self.now)
        }
        // The four a helper really sent while it waited for a code nobody knew it was waiting for.
        let asked = [
            note(
                "Dexi needs a 6-digit code",
                "A code was texted to you. Reply here with the code and I’ll finish the application."),
            note("Need your 6-digit code", "The job bot texted your phone a code at 5:18 AM. What is it?"),
            note("Code: use the fresh one", "Use the newest one. Reply with it and I’ll finish right away."),
            note("Job search: 2 things need you", "(1) reply with the newest code (2) Columbus or wait?"),
        ]
        for n in asked {
            #expect(n.asksForReply, "\(n.title)")
            #expect(n.wantsACode || n.title.contains("2 things"))
        }
        #expect(!note("Backup finished", "Three files changed since yesterday.").asksForReply)
        #expect(!InboxEvent(id: "d", kind: .done, title: "Done?", body: "Yes?", date: Self.now).asksForReply)
        var flagged = note("Heads up", "Nothing to do.")
        flagged.asks = true
        #expect(flagged.asksForReply)
    }

    @Test func suggestionsComeFromWhatHappenedAndStayTurnedDown() {
        let failing = Self.job("manager-job-report", error: Self.traceback)
        let relay = Self.job("manager-status-relay")
        let unread = [
            Self.result("u1", "manager-status-relay", Self.labelled),
            Self.result("u2", "manager-status-relay", Self.labelled),
            Self.result("u3", "manager-status-relay", Self.labelled),
        ]
        let ideas = BoardIdeas.ideas(jobs: [relay], dismissed: [])
        let all = Suggestion.find(
            jobs: [failing, relay], unread: unread, ideas: ideas, briefOn: false, alertsAreQuiet: true, missedAsks: 4,
            dismissed: [], now: Self.now, limit: 9)
        #expect(all.map(\.kind) == [.fixFailing, .catchUp, .board, .morningBrief, .loudAlerts])
        for s in all {
            Self.clean(s.title, "a suggestion’s title")
            Self.clean(s.why, "why it is offered")
            Self.clean(s.action, "its button")
            #expect(s.action.split(separator: " ").count <= 5)
        }
        #expect(all[0].title == "Fix “Manager job report”")
        #expect(all[0].prompt.contains("AttributeError"))
        #expect(all[1].why.hasPrefix("3 results you haven’t opened."))
        // Three by default, and one turned down is gone.
        let few = Suggestion.find(
            jobs: [failing, relay], unread: unread, ideas: ideas, briefOn: false, alertsAreQuiet: true, missedAsks: 4,
            dismissed: [all[0].id], now: Self.now)
        #expect(few.map(\.kind) == [.catchUp, .board, .morningBrief])
        // Nothing happening, nothing offered.
        #expect(
            Suggestion.find(
                jobs: [relay], unread: [], ideas: [], briefOn: true, alertsAreQuiet: false, missedAsks: 0, dismissed: []
            ).isEmpty)
    }
}
