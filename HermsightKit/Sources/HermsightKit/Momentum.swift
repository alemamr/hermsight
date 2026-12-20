import Foundation

/// Progress earned by finishing things, not by opening the app. Every award has a fixed id, so nothing can be earned twice,
/// and each kind has a daily limit, so there is no reason to grind.
public enum Momentum {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case handedOff, reviewed, decided, moved, checked, closed, goal, built, clear
        public var points: Int {
            switch self {
            case .handedOff: 2
            case .reviewed: 3
            case .decided: 3
            case .moved: 5
            case .checked: 4
            case .closed: 6
            case .goal: 40
            case .built: 10
            case .clear: 5
            }
        }

        public var dailyLimit: Int {
            switch self {
            case .handedOff: 5
            case .reviewed, .decided: 8
            case .moved, .closed: 6
            case .checked: 10
            case .goal: 5
            case .built: 2
            case .clear: 1
            }
        }

        /// Sending a message is easy. A day counts when something was actually finished or decided.
        public var isOutcome: Bool { self != .handedOff }
        public var title: String {
            switch self {
            case .handedOff: "Tasks handed off"
            case .reviewed: "Results read"
            case .decided: "Decisions made"
            case .moved: "Items moved forward"
            case .checked: "To-dos done"
            case .closed: "Loose ends tied up"
            case .goal: "Goals reached"
            case .built: "Boards built"
            case .clear: "Cleared inboxes"
            }
        }
    }

    public struct Entry: Codable, Sendable, Hashable {
        public var id: String, kind: Kind, at: Date
        public init(id: String, kind: Kind, at: Date) {
            self.id = id
            self.kind = kind
            self.at = at
        }
    }

    /// Returns the entry to add, or nil if it was already earned or today's limit is reached.
    public static func award(
        _ kind: Kind, _ key: String, to ledger: [Entry], now: Date = .now, calendar: Calendar = .current
    ) -> Entry? {
        let id = kind.rawValue + "|" + key
        guard !ledger.contains(where: { $0.id == id }) else { return nil }
        guard ledger.filter({ $0.kind == kind && calendar.isDate($0.at, inSameDayAs: now) }).count < kind.dailyLimit
        else { return nil }
        return Entry(id: id, kind: kind, at: now)
    }

    public struct Level: Sendable, Hashable {
        public var number: Int, title: String, points: Int, floor: Int, next: Int
        public var fraction: Double { next > floor ? Double(points - floor) / Double(next - floor) : 1 }
    }
    static func floor(_ n: Int) -> Int { 25 * n * (n - 1) }
    public static func level(_ ledger: [Entry]) -> Level {
        let p = ledger.reduce(0) { $0 + $1.kind.points }
        var n = 1
        while floor(n + 1) <= p { n += 1 }
        return Level(number: n, title: "Level \(n)", points: p, floor: floor(n), next: floor(n + 1))
    }

    /// A note for Today when a badge or a level was just reached. It is shown there, in the list, and never over
    /// another screen.
    public struct Celebration: Identifiable, Sendable, Hashable {
        public var id: String, title: String, body: String, icon: String
    }

    public static func celebration(
        from old: [Entry], to new: [Entry], now: Date = .now, calendar: Calendar = .current
    ) -> Celebration? {
        let had = Dictionary(
            uniqueKeysWithValues: badges(old, now: now, calendar: calendar).map { ($0.id, $0.tier) })
        if let b = badges(new, now: now, calendar: calendar).first(where: { $0.tier > had[$0.id] ?? 0 }) {
            let single = b.tiers.count == 1
            return Celebration(
                id: "badge|\(b.id)|\(b.tier)",
                title: "New badge: " + (single ? b.title : "\(b.title), \(b.tierName.lowercased())"),
                body: b.id == "first" ? "You handed your first task to Hermes." : "\(b.count) \(b.detail.lowercased())",
                icon: b.icon)
        }
        let a = level(old).number
        let b = level(new).number
        guard b > a else { return nil }
        return Celebration(
            id: "level|\(b)", title: "You reached level \(b)",
            body: "Points come from tasks you hand to Hermes and the things you finish.", icon: "arrow.up.circle.fill")
    }

    public struct Badge: Identifiable, Sendable, Hashable {
        public var id: String, title: String, icon: String, detail: String, tiers: [Int], count: Int
        public var tier: Int { tiers.filter { count >= $0 }.count }
        public var nextTarget: Int? { tiers.first { count < $0 } }
        public var tierName: String {
            tier == 0 ? "Not yet" : tiers.count == 1 ? "Earned" : ["", "Bronze", "Silver", "Gold"][min(tier, 3)]
        }

        public var fraction: Double {
            guard let n = nextTarget else { return 1 }
            let low = tiers.last { $0 <= count } ?? 0
            return Double(count - low) / Double(n - low)
        }
    }

    public static func badges(_ l: [Entry], now: Date = .now, calendar: Calendar = .current) -> [Badge] {
        func n(_ k: Kind) -> Int { l.filter { $0.kind == k }.count }
        return [
            .init(
                id: "first", title: "First flight", icon: "paperplane.fill", detail: "Hand your first task to Hermes",
                tiers: [1], count: min(n(.handedOff), 1)),
            .init(
                id: "delegate", title: "Delegator", icon: "arrow.triangle.branch", detail: "Tasks handed off",
                tiers: [25, 100, 500], count: n(.handedOff)),
            .init(
                id: "reader", title: "Nothing buried", icon: "tray.full.fill", detail: "Results read",
                tiers: [25, 100, 500], count: n(.reviewed)),
            .init(
                id: "decide", title: "Decisive", icon: "hand.thumbsup.fill", detail: "Approvals and questions answered",
                tiers: [10, 50, 200], count: n(.decided)),
            .init(
                id: "closer", title: "Closer", icon: "link", detail: "Loose ends tied up", tiers: [5, 25, 100],
                count: n(.closed)),
            .init(
                id: "done", title: "Finisher", icon: "checklist", detail: "Board to-dos done", tiers: [25, 100, 400],
                count: n(.checked)),
            .init(
                id: "forward", title: "Forward motion", icon: "arrow.right.circle.fill",
                detail: "Items moved to a new stage", tiers: [5, 25, 100], count: n(.moved)),
            .init(
                id: "builder", title: "Builder", icon: "square.grid.2x2.fill", detail: "Boards built",
                tiers: [1, 5, 15], count: n(.built)),
            .init(
                id: "goals", title: "Goal getter", icon: "target", detail: "Goals reached", tiers: [1, 5, 20],
                count: n(.goal)),
            .init(
                id: "clear", title: "Clear desk", icon: "sparkles", detail: "Days you caught up on every result",
                tiers: [3, 15, 50], count: n(.clear)),
            .init(
                id: "steady", title: "Steady", icon: "calendar", detail: "Weeks with three or more productive days",
                tiers: [2, 6, 20], count: steadyWeeks(l, now: now, calendar: calendar).total),
        ]
    }

    public static func activeDays(_ l: [Entry], inWeekOf d: Date, calendar: Calendar = .current) -> Set<Date> {
        guard let w = calendar.dateInterval(of: .weekOfYear, for: d) else { return [] }
        return Set(
            l.filter { $0.kind.isOutcome && w.contains($0.at) && $0.at < w.end }.map { calendar.startOfDay(for: $0.at) }
        )
    }

    /// Weeks, not days: rest days cost nothing, and the week in progress can only help.
    public static func steadyWeeks(
        _ l: [Entry], now: Date = .now, calendar: Calendar = .current
    ) -> (run: Int, total: Int) {
        let days = Set(l.filter(\.kind.isOutcome).map { calendar.startOfDay(for: $0.at) })
        let weeks = Dictionary(grouping: days) { calendar.dateInterval(of: .weekOfYear, for: $0)?.start ?? $0 }
            .filter { $0.value.count >= 3 }
        guard var w = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return (0, weeks.count) }
        var run = 0
        if weeks[w] == nil, let p = calendar.date(byAdding: .weekOfYear, value: -1, to: w) { w = p }
        while weeks[w] != nil, let p = calendar.date(byAdding: .weekOfYear, value: -1, to: w) {
            run += 1
            w = p
        }
        return (run, weeks.count)
    }

    public struct Recap: Sendable { public var thisWeek: [Kind: Int], lastWeek: [Kind: Int] }
    public static func recap(_ l: [Entry], now: Date = .now, calendar: Calendar = .current) -> Recap {
        func count(_ d: Date) -> [Kind: Int] {
            guard let w = calendar.dateInterval(of: .weekOfYear, for: d) else { return [:] }
            return Dictionary(grouping: l.filter { $0.at >= w.start && $0.at < w.end }, by: \.kind).mapValues(\.count)
        }
        return Recap(
            thisWeek: count(now), lastWeek: count(calendar.date(byAdding: .weekOfYear, value: -1, to: now) ?? now))
    }
}
