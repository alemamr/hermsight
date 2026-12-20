import Foundation
import Testing

@testable import HermsightKit

/// A fixed place and clock, so times read the same on every machine.
private let york: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "America/New_York")!
    return c
}()
private let us = Locale(identifier: "en_US")
/// Sunday, December 20, 2026, 12:36 PM in New York.
private let noonish = york.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12, minute: 36))!

/// Times are written with a narrow space before AM or PM; the tests read it as a plain one.
private func plain(_ s: String) -> String {
    s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
}
private func words(_ s: String) -> String { plain(ScheduleWords.describe(s, calendar: york, locale: us)) }

@Suite struct RunHistoryTests {
    /// When Hermes noticed the slot had passed: 12:33 PM, three minutes before Jordan looked.
    let booked = york.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12, minute: 33))!
        .timeIntervalSince1970

    /// The row `/api/cron/jobs/<id>/runs` gives for a missed slot (hermes_cli/web_routers/cron.py,
    /// `_reconcile_cron_runs`): a ledger row with no session and no output.
    func missed(_ why: String, count: Int = 1) -> JSONValue {
        let error = "missed ×\(count) (\(why))"
        return [
            "id": "cron_output:flight-hotel-watch:exec:0", "title": .string("MISSED · \(error)"),
            "preview": .string(error), "source": "cron_output", "started_at": .number(booked),
            "last_active": .number(booked), "ended_at": .number(booked), "message_count": 0, "is_active": false,
        ]
    }

    @Test func aSkippedRunSaysWhyAndHasNoChat() throws {
        let r = try #require(CronRun(missed("skipped, catch-up off; next run 2026-12-20T12:38:58.922326-05:00")))
        #expect(r.outcome == .missed(count: 1, why: .skipped))
        #expect(r.sessionID == nil)
        #expect(!r.opensChat)
        #expect(r.headline == "Skipped")
        #expect(
            plain(r.sentence(now: noonish, calendar: york, locale: us))
                == "Skipped at 12:33 PM because your computer was asleep or Hermes wasn’t running.")
        #expect(!r.headline.contains("MISSED") && !r.sentence(now: noonish).contains("×"))
        #expect(plain(r.time(now: noonish, calendar: york, locale: us)) == "12:33 PM")
    }

    @Test func severalSkippedRuns() throws {
        let r = try #require(CronRun(missed("skipped, catch-up off; next run 2026-12-20T12:38:58-05:00", count: 4)))
        #expect(r.outcome == .missed(count: 4, why: .skipped))
        #expect(r.headline == "Skipped 4 runs")
        #expect(
            plain(r.sentence(now: noonish.addingTimeInterval(86400), calendar: york, locale: us))
                == "Skipped 4 runs up to yesterday at 12:33 PM because your computer was asleep or Hermes wasn’t running."
        )
    }

    @Test func aCatchUpRun() throws {
        let r = try #require(CronRun(missed("collapsed into one catch-up run", count: 3)))
        #expect(r.outcome == .missed(count: 3, why: .caughtUp))
        #expect(r.headline == "Caught up")
        #expect(
            plain(r.sentence(now: noonish, calendar: york, locale: us))
                == "4 runs came due while your computer was asleep or Hermes wasn’t running. It ran once at 12:33 PM to catch up."
        )
    }

    @Test func aOneOffThatWasTooLate() throws {
        let r = try #require(CronRun(missed("one-shot past its grace window; catch-up off")))
        #expect(r.outcome == .missed(count: 1, why: .tooLate))
        #expect(r.headline == "Didn’t run")
        #expect(
            plain(r.sentence(now: noonish, calendar: york, locale: us))
                == "Didn’t run because your computer was asleep or Hermes wasn’t running when it was due. It was set to run once, so it won’t try again."
        )
    }

    /// A run that only ran a script keeps its output in a file, not a chat.
    @Test func aScriptRunShowsWhatItSaid() throws {
        let r = try #require(
            CronRun([
                "id": "cron_output:backup:2026-12-20_12-25-00", "title": "COMPLETED · Backed up 3 folders",
                "preview": "Backed up 3 folders", "source": "cron_output", "started_at": .number(booked),
            ]))
        #expect(r.outcome == .finished)
        #expect(r.sessionID == nil)
        #expect(r.headline == "Finished")
        #expect(r.detail == "Backed up 3 folders")
        let f = try #require(
            CronRun(["id": "cron_output:backup:latest", "title": "ERROR · disk full", "preview": "disk full"]))
        #expect(f.outcome == .failed)
        #expect(f.headline == "Failed")
        #expect(f.detail == "disk full")
        #expect(f.sessionID == nil)
    }

    /// An agent run is a chat, and says how it went without its title or the instructions Hermes gave it.
    @Test func aChatRunSaysHowItWent() throws {
        let r = try #require(
            CronRun([
                "id": "20261220_122500_ab12", "title": "flight-hotel-watch · Dec 20 12:25",
                "preview": "[IMPORTANT: You are running as a scheduled cron job. DELIVER…", "source": "cron",
                "started_at": .number(booked), "ended_at": .number(booked + 40),
                "execution_outcome": ["status": "failed"],
            ]))
        #expect(r.sessionID == "20261220_122500_ab12")
        #expect(r.opensChat)
        #expect(r.outcome == .failed)
        #expect(r.headline == "Failed")
        #expect(r.detail.isEmpty)
        let old = try #require(
            CronRun([
                "id": "s2", "title": "flight-hotel-watch · Dec 20 12:20", "started_at": .number(booked),
                "ended_at": .number(booked + 9),
            ]))
        #expect(old.outcome == .ran)
        #expect(old.headline == "Ran")
        let now = try #require(CronRun(["id": "s3", "started_at": .number(booked), "is_active": true]))
        #expect(now.outcome == .running)
        #expect(now.headline == "Running")
        let stopped = try #require(
            CronRun([
                "id": "s4", "title": "CANCELLED · job removed while running",
                "execution_outcome": ["status": "cancelled"],
            ]))
        #expect(stopped.outcome == .stopped)
        #expect(stopped.headline == "Stopped")
    }

    @Test func theNewestRunTellsTheJobItWasSkipped() throws {
        let skip = try #require(CronRun(missed("skipped, catch-up off; next run x")))
        var j = CronJob(sample: "flight-hotel-watch", name: "Flight hotel watch", prompt: "p", schedule: "every 5m")
        j.lastRun = Date(timeIntervalSince1970: booked - 600)
        #expect(j.skipped(by: [skip]) == skip)
        // A run since then puts it behind.
        j.lastRun = Date(timeIntervalSince1970: booked + 60)
        #expect(j.skipped(by: [skip]) == nil)
        // A catch-up run did run.
        j.lastRun = nil
        #expect(j.skipped(by: [try #require(CronRun(missed("collapsed into one catch-up run", count: 2)))]) == nil)
    }
}
