import Foundation

/// What changed at one update of a board. Boards only hold the present, so this is what gives them a past.
public struct BoardDigest: Codable, Sendable, Hashable, Identifiable {
    public struct Change: Codable, Sendable, Hashable {
        public var widget: String, item: String, title: String, field: String, from: String, to: String
    }

    public var id: Date { at }
    public var at: Date, summary: String, numbers: [String: Double], changes: [Change], more: Int

    public init(from old: Board?, to new: Board, seen: Date = .now) {
        at = min(new.updatedAt ?? seen, seen)
        summary = new.summary
        let b = BoardFacts(new)
        numbers = b.numbers
        guard let old else {
            changes = []
            more = 0
            return
        }
        let a = BoardFacts(old)
        var c: [Change] = []
        for w in b.order {
            guard let g = b.groups[w] else { continue }
            let before = a.groups[w]?.items ?? [:]
            let labels = Dictionary(g.columns.map { ($0.key, $0.label) }, uniquingKeysWith: { $1 })
            for k in g.order {
                let i = g.items[k]!
                guard let was = before[k] else {
                    if a.groups[w] != nil {
                        c.append(.init(widget: w, item: k, title: i.title, field: "", from: "", to: "added"))
                    }
                    continue
                }
                let names = Set(i.fields.keys).union(was.fields.keys).sorted()
                for f in names where i.fields[f] ?? .null != was.fields[f] ?? .null {
                    c.append(
                        .init(
                            widget: w, item: k, title: i.title, field: labels[f] ?? (f == "value" ? "" : f.capitalized),
                            from: String((was.fields[f]?.display ?? "").prefix(120)),
                            to: String((i.fields[f]?.display ?? "").prefix(120))))
                }
            }
            for (k, i) in before where g.items[k] == nil {
                c.append(.init(widget: w, item: k, title: i.title, field: "", from: "", to: "removed"))
            }
        }
        changes = Array(c.prefix(40))
        more = max(0, c.count - 40)
    }
}

public struct BoardHistory: Codable, Sendable {
    public private(set) var digests: [BoardDigest] = []  // oldest first
    /// When each item was first noticed, and when it last changed.
    public private(set) var firstSeen: [String: Date] = [:]
    public private(set) var lastChanged: [String: Date] = [:]
    public init() {}
    public static let limit = 1000

    public mutating func record(from old: Board?, to new: Board, now: Date = .now) {
        if let last = digests.last, last.at == min(new.updatedAt ?? now, now), old != nil, old?.raw == new.raw {
            return
        }
        var d = BoardDigest(from: old, to: new, seen: now)
        // Rewritten with nothing new: keep the trend going without filling the log.
        if let last = digests.last, d.changes.isEmpty, d.numbers == last.numbers,
            d.at.timeIntervalSince(last.at) < 20 * 3600
        {
            return
        }
        // The time is also what tells two entries apart on screen.
        while digests.contains(where: { $0.at == d.at }) { d.at.addTimeInterval(0.001) }
        digests.append(d)
        digests.sort { $0.at < $1.at }
        if digests.count > 400 { thin(now) }
        let facts = BoardFacts(new)
        var alive = Set<String>()
        for (w, g) in facts.groups {
            for k in g.items.keys {
                let key = w + "/" + k
                alive.insert(key)
                if firstSeen[key] == nil { firstSeen[key] = d.at }
            }
        }
        for c in d.changes where c.to != "removed" || !c.field.isEmpty { lastChanged[c.widget + "/" + c.item] = d.at }
        firstSeen = firstSeen.filter { alive.contains($0.key) }
        lastChanged = lastChanged.filter { alive.contains($0.key) }
    }

    /// Recent updates are kept whole; older ones become one entry a day, so years fit without the file growing forever.
    private mutating func thin(_ now: Date, calendar: Calendar = .current) {
        for days in [45.0, 14, 5] {
            let edge = now.addingTimeInterval(-days * 86400)
            var out: [BoardDigest] = []
            for d in digests {
                if d.at < edge, let last = out.last, last.at < edge, calendar.isDate(last.at, inSameDayAs: d.at) {
                    var m = d
                    let all = last.changes + d.changes
                    m.changes = Array(all.prefix(20))
                    m.more = last.more + d.more + max(0, all.count - 20)
                    out[out.count - 1] = m
                } else {
                    out.append(d)
                }
            }
            digests = out
            if digests.count <= Self.limit { break }
        }
        if digests.count > Self.limit { digests.removeFirst(digests.count - Self.limit) }
    }

    public struct Point: Sendable, Hashable, Identifiable {
        public var id: Date { at }
        public var at: Date, value: Double
    }

    public func trend(_ key: String, since: Date = .distantPast) -> [Point] {
        digests.compactMap { d in d.at >= since ? d.numbers[key].map { Point(at: d.at, value: $0) } : nil }
    }

    /// The value as it stood at a moment, for "this week" comparisons.
    public func value(_ key: String, at date: Date) -> Double? {
        digests.last { $0.at <= date && $0.numbers[key] != nil }?.numbers[key]
    }

    public func first(_ key: String, after date: Date) -> Double? {
        digests.first { $0.at >= date && $0.numbers[key] != nil }?.numbers[key]
    }

    public func changes(widget: String, item: String) -> [(at: Date, change: BoardDigest.Change)] {
        digests.reversed()
            .flatMap { d in d.changes.filter { $0.widget == widget && $0.item == item }.map { (d.at, $0) } }
    }
}

public struct Goal: Codable, Identifiable, Sendable, Hashable, Syncable {
    public enum Period: String, Codable, Sendable, CaseIterable { case week, month, total }
    public var id: String, title: String, board: String, metric: String, target: Double, period: Period,
        updatedAt: Date, deleted: Bool
    public init(
        id: String = UUID().uuidString.lowercased(), title: String, board: String, metric: String, target: Double,
        period: Period, updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.board = board
        self.metric = metric
        self.target = target
        self.period = period
        self.updatedAt = updatedAt
        deleted = false
    }

    public func start(_ now: Date, _ cal: Calendar = .current) -> Date {
        switch period {
        case .week: cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        case .month: cal.dateInterval(of: .month, for: now)?.start ?? now
        case .total: .distantPast
        }
    }

    /// Growth since the period began, or the plain value for a total. `nil` when the board doesn't have it.
    public func progress(
        _ board: Board?, _ history: BoardHistory, now: Date = .now, calendar: Calendar = .current
    ) -> Double? {
        guard let board, let v = BoardFacts(board).numbers[metric] ?? (metric.hasPrefix("status/") ? 0 : nil) else {
            return nil
        }
        if period == .total { return v }
        let s = start(now, calendar)
        return max(0, v - (history.value(metric, at: s) ?? history.first(metric, after: s) ?? v))
    }

    public func periodKey(_ now: Date, _ cal: Calendar = .current) -> String {
        period == .total ? "total" : "\(Int(start(now, cal).timeIntervalSince1970))"
    }
}
