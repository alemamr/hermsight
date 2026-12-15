import Foundation

/// What Hermes's usage numbers add up to, in terms a person can picture.
public struct UsageFacts: Sendable, Equatable {
    public struct Day: Sendable, Equatable, Identifiable {
        public var id: String { day }
        public var day: String, date: Date, tokens: Double, chats: Int
    }
    public struct Share: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public var name: String, count: Double
        public init(name: String, count: Double) {
            self.name = name
            self.count = count
        }
    }

    public var days: [Day] = []
    public var chats = 0
    public var tokensIn = 0.0
    public var tokensOut = 0.0
    public var cost = 0.0
    /// What Hermes did, by kind of work, most first.
    public var work: [Share] = []
    public var skills: [Share] = []
    public var models: [Share] = []

    public var tokens: Double { tokensIn + tokensOut }
    public var activeDays: Int { days.filter { $0.tokens > 0 || $0.chats > 0 }.count }
    public var busiest: Day? { days.filter { $0.tokens > 0 }.max { $0.tokens < $1.tokens } }
    public var perActiveDay: Double { activeDays == 0 ? 0 : tokens / Double(activeDays) }

    /// The longest run of days in a row with any work.
    public var streak: Int {
        var best = 0
        var run = 0
        var last: Date?
        for d in days.sorted(by: { $0.date < $1.date }) where d.tokens > 0 || d.chats > 0 {
            if let l = last, let gap = Calendar.current.dateComponents([.day], from: l, to: d.date).day, gap == 1 {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            last = d.date
        }
        return best
    }

    /// A token is about three quarters of a word, and a paperback page holds about 300 words.
    public var pages: Int { Int((tokensOut * 0.75 / 300).rounded()) }

    public init(_ v: JSONValue) {
        days = (v["daily"].array ?? []).compactMap { d in
            guard let s = d["day"].string, let date = HermesDate.parse(.string(s)) else { return nil }
            return Day(
                day: s, date: date, tokens: (d["input_tokens"].number ?? 0) + (d["output_tokens"].number ?? 0),
                chats: d["sessions"].int ?? 0)
        }
        let t = v["totals"]
        chats = t["total_sessions"].int ?? 0
        tokensIn = t["total_input"].number ?? 0
        tokensOut = t["total_output"].number ?? 0
        cost = t["total_estimated_cost"].number ?? 0
        var kinds: [WorkKind: Double] = [:]
        for tool in v["tools"].array ?? [] {
            guard let n = tool["tool_name"].string else { continue }
            kinds[WorkKind(tool: n), default: 0] += tool["count"].number ?? 0
        }
        work = kinds.filter { $0.value > 0 }.map { Share(name: $0.key.past, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        skills = (v["skills"]["top_skills"].array ?? []).compactMap { s in
            s["skill"].string.map { Share(name: $0, count: s["total_count"].number ?? 0) }
        }
        models = (v["by_model"].array ?? []).compactMap { m in
            guard let n = m["model"].string, !n.isEmpty else { return nil }
            let tokens = (m["input_tokens"].number ?? 0) + (m["output_tokens"].number ?? 0)
            return Share(
                name: n.split(separator: "/").last.map(String.init) ?? n,
                count: tokens > 0 ? tokens : Double(m["sessions"].int ?? 0))
        }
        .sorted { $0.count > $1.count }
    }
}
