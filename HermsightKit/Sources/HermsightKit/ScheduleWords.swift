import Foundation

/// Schedules in the words a person would use. Hermes keeps an interval ("every 30m"), a cron line, the phrase someone
/// typed ("every monday 9am") or a single time (`hermes_cli` `cron/jobs.py`, `parse_schedule`). Whatever can't be put
/// plainly reads as a custom schedule, never as it was written.
public enum ScheduleWords {
    public static let custom = "On a custom schedule"

    public static func describe(_ s: String, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let t = s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let m = minutes(t) { return every(m) }
        if t == "once" || t.hasPrefix("in ") || t.hasPrefix("once in ") { return "Once" }
        // "once at 2026-12-24 18:00" is the wall clock where Hermes runs; a bare ISO time carries its own zone.
        var when: Date?
        if t.hasPrefix("once at ") {
            let d = t.dropFirst(8).split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
            if d.count >= 5 {
                when = calendar.date(from: DateComponents(year: d[0], month: d[1], day: d[2], hour: d[3], minute: d[4]))
            }
            if when == nil { return "Once" }
        } else if t.count >= 10, !t.contains(" "), t.prefix(10).filter(\.isNumber).count == 8 {
            when = HermesDate.parse(.string(s.trimmingCharacters(in: .whitespaces)))
            if when == nil { return custom }
        }
        if let when { return "Once on " + day(when, calendar, locale) + " at " + clock(when, calendar, locale) }
        if let c = Cron(t, typed: true) ?? Cron(t) { return c.words(calendar, locale) ?? custom }
        return custom
    }

    /// The same words in the middle of a sentence: "runs every 15 minutes", "runs Mondays at 9:00 AM".
    public static func clause(_ words: String) -> String {
        guard let first = words.split(separator: " ").first,
            ["Every", "Daily", "Weekdays", "Weekends", "Monthly", "Once", "On"].contains(first)
        else { return words }
        return words.prefix(1).lowercased() + words.dropFirst()
    }

    /// When a job runs next, said once: "next in 22 minutes", "next tomorrow at 9:00 AM". A time already past means
    /// Hermes hasn't moved it on yet, usually because the computer is asleep.
    public static func next(
        _ d: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let s = d.timeIntervalSince(now)
        if s <= 0 { return s > -300 ? "due now" : "was due " + at(d, now, calendar, locale) }
        if s < 30 { return "next in under a minute" }
        let m = Int((s / 60).rounded())
        if m < 60 { return "next in \(m) minute\(m == 1 ? "" : "s")" }
        let time = clock(d, calendar, locale)
        if calendar.isDate(d, inSameDayAs: now) { return "next at \(time)" }
        let days =
            calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d))
            .day ?? 99
        if days == 1 { return "next tomorrow at \(time)" }
        if days < 7 { return "next \(weekday(d, calendar, locale)) at \(time)" }
        return "next on " + day(d, calendar, locale, year: s > 300 * 86400)
    }

    /// "at 12:33 PM" today, "yesterday at 12:33 PM", or "on Dec 18 at 12:33 PM".
    static func at(_ d: Date, _ now: Date, _ calendar: Calendar, _ locale: Locale) -> String {
        let m = moment(d, now, calendar, locale)
        if calendar.isDate(d, inSameDayAs: now) { return "at " + m }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return m }
        return "on " + m
    }

    /// "12:33 PM" today, "yesterday at 12:33 PM", or "Dec 18 at 12:33 PM".
    static func moment(_ d: Date, _ now: Date, _ calendar: Calendar, _ locale: Locale) -> String {
        let time = clock(d, calendar, locale)
        if calendar.isDate(d, inSameDayAs: now) { return time }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) {
            return "yesterday at \(time)"
        }
        return day(d, calendar, locale, year: !calendar.isDate(d, equalTo: now, toGranularity: .year)) + " at \(time)"
    }

    // MARK: Pieces

    static func every(_ m: Int) -> String {
        func say(_ n: Int, _ one: String) -> String { n == 1 ? "Every \(one)" : "Every \(n) \(one)s" }
        return m % 1440 == 0 ? say(m / 1440, "day") : m % 60 == 0 ? say(m / 60, "hour") : say(m, "minute")
    }

    /// "every 30m", "30m", "every 2 hours": an interval in minutes.
    static func minutes(_ t: String) -> Int? {
        var r = t.hasPrefix("every ") ? Substring(t.dropFirst(6)) : Substring(t)
        let digits = r.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 6, let n = Int(digits), n > 0 else { return nil }
        r = r.dropFirst(digits.count).drop(while: { $0 == " " })
        let unit: Int? =
            switch r {
            case "m", "min", "mins", "minute", "minutes": 1
            case "h", "hr", "hrs", "hour", "hours": 60
            case "d", "day", "days": 1440
            default: nil
            }
        guard let unit, n <= 100_000 / unit else { return nil }
        return n * unit
    }

    static func style(_ calendar: Calendar, _ locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
    static func clock(_ d: Date, _ calendar: Calendar, _ locale: Locale) -> String {
        d.formatted(style(calendar, locale))
    }
    static func clock(_ h: Int, _ m: Int, _ calendar: Calendar, _ locale: Locale) -> String {
        let d = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: h, minute: m)) ?? .now
        return clock(d, calendar, locale)
    }
    static func day(_ d: Date, _ calendar: Calendar, _ locale: Locale, year: Bool = false) -> String {
        var f = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated)
            .day()
        if year { f = f.year() }
        return d.formatted(f)
    }
    static func weekday(_ d: Date, _ calendar: Calendar, _ locale: Locale) -> String {
        d.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ items: [String]) -> String {
        items.count <= 2
            ? items.joined(separator: " and ") : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    static func ordinal(_ n: Int) -> String {
        let tens = n % 100
        let suffix = (11...13).contains(tens) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }
}

/// A five-field cron line, read as the sets of minutes, hours, days and months it fires on.
struct Cron {
    var minutes: [Int], hours: [Int], days: [Int], months: [Int], weekdays: [Int]
    var anyDay: Bool, anyWeekday: Bool

    init?(_ t: String) {
        let aliases = [
            "@hourly": "0 * * * *", "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@weekly": "0 0 * * 0",
            "@monthly": "0 0 1 * *", "@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *",
        ]
        var f = (aliases[t] ?? t).split(separator: " ").map(String.init)
        // croniter reads a sixth field as seconds; only "on the minute" is plain.
        if f.count == 6, f[5] == "0" { f.removeLast() }
        guard f.count == 5 else { return nil }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        guard let mi = Self.values(f[0], 0...59), let h = Self.values(f[1], 0...23),
            let dom = Self.values(f[2], 1...31), let mon = Self.values(f[3], 1...12, names: months, base: 1),
            let dow = Self.values(f[4], 0...7, names: days, base: 0)
        else { return nil }
        minutes = mi
        hours = h
        self.days = dom
        self.months = mon
        weekdays = Array(Set(dow.map { $0 % 7 })).sorted()
        anyDay = dom.count == 31
        anyWeekday = weekdays.count == 7
    }

    /// What a person typed and Hermes kept as written: "every monday 9am", "weekdays at 9am", "every day at 7:30pm".
    init?(_ t: String, typed: Bool) {
        var tokens = t.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        if tokens.first == "every" { tokens.removeFirst() }
        let specs = [
            "day": "*", "daily": "*", "everyday": "*", "weekday": "1-5", "weekdays": "1-5", "weekend": "0,6",
            "weekends": "0,6",
        ]
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        func weekday(_ s: String) -> Int? {
            names.firstIndex { $0 == s || $0 + "s" == s || (s.count >= 3 && $0.hasPrefix(s)) }
        }
        guard let first = tokens.first else { return nil }
        var dow: String
        var rest: ArraySlice<String>
        if let spec = specs[first] {
            dow = spec
            rest = tokens.dropFirst()
        } else {
            var picked: [Int] = []
            var i = 0
            while i < tokens.count, tokens[i] == "and" || weekday(tokens[i]) != nil {
                if let d = weekday(tokens[i]), !picked.contains(d) { picked.append(d) }
                i += 1
            }
            guard !picked.isEmpty else { return nil }
            dow = picked.map(String.init).joined(separator: ",")
            rest = tokens.dropFirst(i)
        }
        if rest.first == "at" { rest = rest.dropFirst() }
        guard !rest.isEmpty, let (h, m) = Self.clock(rest.joined()) else { return nil }
        self.init("\(m) \(h) * * \(dow)")
    }

    /// "9am", "9:30am", "14:00", "7", "noon", "midnight".
    static func clock(_ s: String) -> (Int, Int)? {
        if s == "noon" { return (12, 0) }
        if s == "midnight" { return (0, 0) }
        var t = Substring(s)
        var half: Int?
        if t.hasSuffix("am") || t.hasSuffix("pm") {
            half = t.hasSuffix("pm") ? 12 : 0
            t = t.dropLast(2)
        }
        let p = t.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(p.count), let h = Int(p[0]), let m = p.count == 2 ? Int(p[1]) : 0, (0...59).contains(m)
        else { return nil }
        if let half {
            guard (1...12).contains(h) else { return nil }
            return (h % 12 + half, m)
        }
        return (0...23).contains(h) ? (h, m) : nil
    }

    /// Every value a field stands for, or nil when it isn't one this reads (`L`, `#`, `W`, out of range).
    static func values(_ field: String, _ r: ClosedRange<Int>, names: [String] = [], base: Int = 0) -> [Int]? {
        func number(_ s: Substring) -> Int? {
            if let n = Int(s) { return r.contains(n) ? n : nil }
            return names.firstIndex(of: String(s)).map { $0 + base }
        }
        var out = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let bits = part.split(separator: "/", omittingEmptySubsequences: false)
            guard (1...2).contains(bits.count) else { return nil }
            var step = 1
            if bits.count == 2 {
                guard let s = Int(bits[1]), s > 0 else { return nil }
                step = s
            }
            var lo: Int
            var hi: Int
            if bits[0] == "*" {
                (lo, hi) = (r.lowerBound, r.upperBound)
            } else {
                let ends = bits[0].split(separator: "-", omittingEmptySubsequences: false)
                guard (1...2).contains(ends.count), let a = number(ends[0]) else { return nil }
                lo = a
                hi = a
                if ends.count == 2 {
                    guard let b = number(ends[1]), b >= a else { return nil }
                    hi = b
                } else if bits.count == 2 {
                    hi = r.upperBound
                }
            }
            out.formUnion(stride(from: lo, through: hi, by: step))
        }
        return out.isEmpty ? nil : out.sorted()
    }

    /// The step between evenly spaced values that cover the whole of `span`, starting within the first step.
    static func step(_ v: [Int], span: Int) -> Int? {
        guard v.count >= 2 else { return nil }
        let s = v[1] - v[0]
        guard s > 0, span % s == 0, v[0] < s, v.count == span / s else { return nil }
        for (a, b) in zip(v, v.dropFirst()) where b - a != s { return nil }
        return s
    }

    private enum Times {
        case at([(Int, Int)])
        case repeating(String)
    }

    func words(_ c: Calendar, _ locale: Locale) -> String? {
        var calendar = c
        calendar.locale = locale
        func clock(_ h: Int, _ m: Int) -> String { ScheduleWords.clock(h, m, calendar, locale) }
        let allHours = hours.count == 24
        let contiguous = hours.count >= 3 && hours.last! - hours.first! == hours.count - 1

        let times: Times
        if minutes.count == 60 {
            guard allHours else { return nil }
            times = .repeating("Every minute")
        } else if minutes.count == 1 {
            let m = minutes[0]
            if allHours {
                times = .repeating(m == 0 ? "Every hour" : "Every hour at \(m) minute\(m == 1 ? "" : "s") past")
            } else if let k = Self.step(hours, span: 24) {
                times = .repeating("Every \(k) hours" + (m == 0 ? "" : " at \(m) minute\(m == 1 ? "" : "s") past"))
            } else if contiguous {
                times = .repeating("Every hour from \(clock(hours.first!, m)) to \(clock(hours.last!, m))")
            } else if hours.count <= 6 {
                times = .at(hours.map { ($0, m) })
            } else {
                return nil
            }
        } else if hours.count <= 2, minutes.count * hours.count <= 6 {
            times = .at(hours.flatMap { h in minutes.map { (h, $0) } })
        } else if let s = Self.step(minutes, span: 60) {
            let base = ScheduleWords.every(s)
            if allHours {
                times = .repeating(base)
            } else if contiguous {
                times = .repeating(
                    base + " from \(clock(hours.first!, minutes.first!)) to \(clock(hours.last!, minutes.last!))")
            } else {
                return nil
            }
        } else {
            return nil
        }

        // Cron fires when either the day of the month or the day of the week matches, which nobody means.
        let allMonths = months.count == 12
        enum Days {
            case daily, weekdays, weekends, week([Int]), month([Int]), year(Int, Int)
        }
        let when: Days
        if anyDay, allMonths {
            when =
                anyWeekday
                ? .daily : weekdays == [1, 2, 3, 4, 5] ? .weekdays : weekdays == [0, 6] ? .weekends : .week(weekdays)
        } else if anyWeekday, !anyDay, days.count <= 3 {
            if allMonths {
                when = .month(days)
            } else if months.count == 1, days.count == 1 {
                when = .year(months[0], days[0])
            } else {
                return nil
            }
        } else {
            return nil
        }

        let symbols = calendar.weekdaySymbols
        let order = weekdays.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }
        let plural = ScheduleWords.list(order.map { symbols[$0] + "s" })
        let dates = ScheduleWords.list(days.map(ScheduleWords.ordinal))
        func monthDay(_ mo: Int, _ d: Int) -> String { "\(calendar.monthSymbols[mo - 1]) \(d)" }

        switch times {
        case .at(let list):
            let at = ScheduleWords.list(list.sorted { $0 < $1 }.map { clock($0.0, $0.1) })
            switch when {
            case .daily: return "Daily at \(at)"
            case .weekdays: return "Weekdays at \(at)"
            case .weekends: return "Weekends at \(at)"
            case .week: return "\(plural) at \(at)"
            case .month: return "Monthly on the \(dates) at \(at)"
            case .year(let mo, let d): return "Every year on \(monthDay(mo, d)) at \(at)"
            }
        case .repeating(let base):
            switch when {
            case .daily: return base
            case .weekdays: return base + " on weekdays"
            case .weekends: return base + " on weekends"
            case .week: return base + " on \(plural)"
            case .month: return base + " on the \(dates) of each month"
            case .year(let mo, let d): return base + " on \(monthDay(mo, d))"
            }
        }
    }
}

/// The choices the schedule picker offers, and which of them a schedule already is.
public enum SchedulePreset: String, CaseIterable, Identifiable, Sendable {
    case never, minutes15, minutes30, hourly, hours3, hours6, daily, weekdays, weekly, custom
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .never: "Only when I ask"
        case .minutes15: "Every 15 minutes"
        case .minutes30: "Every 30 minutes"
        case .hourly: "Every hour"
        case .hours3: "Every 3 hours"
        case .hours6: "Every 6 hours"
        case .daily: "Every day"
        case .weekdays: "Weekdays"
        case .weekly: "Every week"
        case .custom: "Custom"
        }
    }

    /// Whether the choice needs a time of day.
    public var hasTime: Bool { [.daily, .weekdays, .weekly].contains(self) }

    /// What Hermes is given for it. `weekday` counts from Sunday, 0.
    public func schedule(hour: Int, minute: Int, weekday: Int, custom: String) -> String {
        switch self {
        case .never: ""
        case .minutes15: "every 15m"
        case .minutes30: "every 30m"
        case .hourly: "every 1h"
        case .hours3: "every 3h"
        case .hours6: "every 6h"
        case .daily: "\(minute) \(hour) * * *"
        case .weekdays: "\(minute) \(hour) * * 1-5"
        case .weekly: "\(minute) \(hour) * * \(weekday)"
        case .custom: custom
        }
    }

    public struct Reading: Equatable, Sendable {
        public var preset: SchedulePreset, hour: Int?, minute: Int?, weekday: Int?
        public init(preset: SchedulePreset, hour: Int? = nil, minute: Int? = nil, weekday: Int? = nil) {
            self.preset = preset
            self.hour = hour
            self.minute = minute
            self.weekday = weekday
        }
    }

    public static func read(_ s: String) -> Reading {
        let t = s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if t.isEmpty { return Reading(preset: .never) }
        let byMinutes: [Int: SchedulePreset] = [
            15: .minutes15, 30: .minutes30, 60: .hourly, 180: .hours3, 360: .hours6,
        ]
        if let m = ScheduleWords.minutes(t) { return Reading(preset: byMinutes[m] ?? .custom) }
        guard let c = Cron(t), c.anyDay, c.months.count == 12 else { return Reading(preset: .custom) }
        if c.anyWeekday, c.hours.count == 24, let s = Cron.step(c.minutes, span: 60), c.minutes[0] == 0,
            let p = byMinutes[s]
        {
            return Reading(preset: p)
        }
        guard c.minutes.count == 1 else { return Reading(preset: .custom) }
        let m = c.minutes[0]
        if c.anyWeekday, m == 0, c.hours.count == 24 { return Reading(preset: .hourly) }
        if c.anyWeekday, m == 0, let k = Cron.step(c.hours, span: 24), c.hours[0] == 0, let p = byMinutes[k * 60] {
            return Reading(preset: p)
        }
        guard c.hours.count == 1 else { return Reading(preset: .custom) }
        let h = c.hours[0]
        if c.anyWeekday { return Reading(preset: .daily, hour: h, minute: m) }
        if c.weekdays == [1, 2, 3, 4, 5] { return Reading(preset: .weekdays, hour: h, minute: m) }
        if c.weekdays.count == 1 { return Reading(preset: .weekly, hour: h, minute: m, weekday: c.weekdays[0]) }
        return Reading(preset: .custom)
    }

    /// Two ways of writing the same choice, so opening a job and saving it doesn't rewrite its schedule.
    public static func same(_ a: String, _ b: String) -> Bool {
        let (x, y) = (read(a), read(b))
        return x == y
            && (x.preset != .custom || a.trimmingCharacters(in: .whitespaces) == b.trimmingCharacters(in: .whitespaces))
    }
}

extension CronJob {
    /// The schedule and when it runs next, said once: "Every 15 minutes · next in 4 minutes".
    public func line(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let words = ScheduleWords.describe(schedule, calendar: calendar, locale: locale)
        return nextText(now: now, calendar: calendar, locale: locale).map { words + " · " + $0 } ?? words
    }

    /// "next in 4 minutes", or nil when it is paused or Hermes gave no time.
    public func nextText(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard !isPaused, let n = nextRun else { return nil }
        return ScheduleWords.next(n, now: now, calendar: calendar, locale: locale)
    }
}
