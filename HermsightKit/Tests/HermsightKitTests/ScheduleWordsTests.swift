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

@Suite struct ScheduleWordsTests {
    @Test(arguments: [
        // Every N minutes and hours, as an interval or a cron line.
        ("*/15 * * * *", "Every 15 minutes"), ("every 15m", "Every 15 minutes"), ("0/5 * * * *", "Every 5 minutes"),
        ("* * * * *", "Every minute"), ("every 1m", "Every minute"), ("0,30 * * * *", "Every 30 minutes"),
        ("0 */2 * * *", "Every 2 hours"), ("every 120m", "Every 2 hours"), ("every 3h", "Every 3 hours"),
        ("every 1d", "Every day"), ("30m", "Every 30 minutes"),
        // Hourly, at a minute.
        ("0 * * * *", "Every hour"), ("15 * * * *", "Every hour at 15 minutes past"), ("@hourly", "Every hour"),
        // Several times a day, and a window in the day.
        ("0 9,13,17 * * *", "Daily at 9:00 AM, 1:00 PM and 5:00 PM"), ("0,30 9 * * *", "Daily at 9:00 AM and 9:30 AM"),
        ("0 9-17 * * *", "Every hour from 9:00 AM to 5:00 PM"),
        ("*/30 9-17 * * 1-5", "Every 30 minutes from 9:00 AM to 5:30 PM on weekdays"),
        // Weekdays, weekends and days of the week.
        ("30 8 * * 1-5", "Weekdays at 8:30 AM"), ("30 8 * * MON-FRI", "Weekdays at 8:30 AM"),
        ("0 10 * * 0,6", "Weekends at 10:00 AM"), ("0 10 * * SAT,SUN", "Weekends at 10:00 AM"),
        ("0 9 * * MON", "Mondays at 9:00 AM"), ("0 20 * * 7", "Sundays at 8:00 PM"),
        ("0 9 * * 1,3,5", "Mondays, Wednesdays and Fridays at 9:00 AM"), ("0 * * * 6", "Every hour on Saturdays"),
        // A day of the month, and of the year.
        ("0 9 1 * *", "Monthly on the 1st at 9:00 AM"), ("0 0 1 * *", "Monthly on the 1st at 12:00 AM"),
        ("0 8 1,15 * *", "Monthly on the 1st and 15th at 8:00 AM"), ("0 8 22 * *", "Monthly on the 22nd at 8:00 AM"),
        ("0 0 1 1 *", "Every year on January 1 at 12:00 AM"),
        // Daily, as before.
        ("0 8 * * *", "Daily at 8:00 AM"), ("@daily", "Daily at 12:00 AM"),
        // What a person typed, which Hermes keeps as they wrote it.
        ("every monday 9am", "Mondays at 9:00 AM"), ("weekdays at 9am", "Weekdays at 9:00 AM"),
        ("every day at 7:30pm", "Daily at 7:30 PM"),
        ("monday, wednesday at noon", "Mondays and Wednesdays at 12:00 PM"),
        // Once.
        ("once at 2026-12-24 18:00", "Once on Dec 24 at 6:00 PM"), ("once in 30m", "Once"), ("in 5m", "Once"),
        ("2026-12-24T18:00:00-05:00", "Once on Dec 24 at 6:00 PM"),
    ])
    func plainWords(_ schedule: String, _ expected: String) { #expect(words(schedule) == expected) }

    /// What can't be put plainly is never shown as written.
    @Test(arguments: [
        "0 0 L * *", "5 4 * * 1#2", "0 9 * 1 *", "0 9 1 * 1", "*/7 */5 3-9 * *", "?", "", "nonsense here",
        "0 0 1 1 * 2027", "*/7 * * * *", "0 9 * * * 30",
    ])
    func customIsNeverRaw(_ schedule: String) { #expect(words(schedule) == "On a custom schedule") }

    @Test func nothingLooksLikeCron() {
        var g = SystemRandomNumberGenerator()
        let parts = ["*", "*/15", "0", "5", "1-5", "MON", "1,2", "L", "?", "#", "every", "9am", "60", "99", "-1"]
        for _ in 0..<2000 {
            let s = (0..<Int.random(in: 1...7, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined(
                separator: " ")
            let w = words(s)
            #expect(!w.contains("*") && !w.contains("#") && !w.contains("?"), "\(s) → \(w)")
            #expect(w.first?.isUppercase == true, "\(s) → \(w)")
        }
    }

    /// A schedule in the middle of a sentence keeps its day and month names, and AM and PM.
    @Test func inASentence() {
        #expect(plain(ScheduleWords.clause("Daily at 9:00 AM")) == "daily at 9:00 AM")
        #expect(ScheduleWords.clause("Every 15 minutes") == "every 15 minutes")
        #expect(ScheduleWords.clause("Mondays at 9:00 AM") == "Mondays at 9:00 AM")
        #expect(ScheduleWords.clause("On a custom schedule") == "on a custom schedule")
    }

    @Test func theNextRunSaysNextOnce() {
        func next(_ minutes: Double) -> String {
            plain(
                ScheduleWords.next(noonish.addingTimeInterval(minutes * 60), now: noonish, calendar: york, locale: us))
        }
        #expect(next(22) == "next in 22 minutes")
        #expect(next(1) == "next in 1 minute")
        #expect(next(0.2) == "next in under a minute")
        #expect(next(4 * 60) == "next at 4:36 PM")
        #expect(next(21 * 60) == "next tomorrow at 9:36 AM")
        #expect(next(3 * 24 * 60) == "next Wednesday at 12:36 PM")
        #expect(next(12 * 24 * 60) == "next on Jan 1")
        #expect(next(400 * 24 * 60) == "next on Jan 24, 2028")
        // Hermes hasn't moved it on: the computer is likely asleep.
        #expect(next(-2) == "due now")
        #expect(next(-30) == "was due at 12:06 PM")
        #expect(next(-26 * 60) == "was due yesterday at 10:36 AM")
        for m in stride(from: -50_000.0, through: 600_000, by: 997) { #expect(!next(m).contains("next next")) }
    }

    @Test func aJobsLineHasNoDoubledWords() {
        var j = CronJob(sample: "i", name: "Interview prep", prompt: "p", schedule: "0 0 1 1 *")
        j.nextRun = york.date(from: DateComponents(year: 2027, month: 1, day: 1))
        #expect(
            plain(j.line(now: noonish, calendar: york, locale: us))
                == "Every year on January 1 at 12:00 AM · next on Jan 1")
        j.enabled = false
        #expect(plain(j.line(now: noonish, calendar: york, locale: us)) == "Every year on January 1 at 12:00 AM")
    }
}

@Suite struct SchedulePresetTests {
    @Test(arguments: [
        ("every 15m", SchedulePreset.minutes15), ("*/15 * * * *", .minutes15), ("every 30m", .minutes30),
        ("*/30 * * * *", .minutes30), ("every 1h", .hourly), ("every 60m", .hourly), ("0 * * * *", .hourly),
        ("every 180m", .hours3), ("0 */3 * * *", .hours3), ("every 6h", .hours6), ("0 8 * * *", .daily),
        ("30 9 * * 1-5", .weekdays), ("0 20 * * 0", .weekly), ("0 0 1 1 *", .custom), ("", .never),
    ])
    func readsWhatItCan(_ schedule: String, _ preset: SchedulePreset) {
        #expect(SchedulePreset.read(schedule).preset == preset)
    }

    @Test func offersEveryFifteenMinutes() {
        #expect(SchedulePreset.minutes15.title == "Every 15 minutes")
        #expect(SchedulePreset.minutes15.schedule(hour: 8, minute: 0, weekday: 1, custom: "") == "every 15m")
    }

    @Test func keepsTheTimeAndDay() {
        let r = SchedulePreset.read("45 7 * * 3")
        #expect(r == .init(preset: .weekly, hour: 7, minute: 45, weekday: 3))
        #expect(SchedulePreset.weekly.schedule(hour: 7, minute: 45, weekday: 3, custom: "") == "45 7 * * 3")
    }

    /// Opening an hourly job and saving it leaves its schedule as it was.
    @Test func theSameScheduleIsLeftAlone() {
        #expect(SchedulePreset.same("0 * * * *", "every 1h"))
        #expect(SchedulePreset.same("*/15 * * * *", "every 15m"))
        #expect(!SchedulePreset.same("0 8 * * *", "0 9 * * *"))
        #expect(!SchedulePreset.same("0 0 1 1 *", "0 0 1 2 *"))
    }
}
