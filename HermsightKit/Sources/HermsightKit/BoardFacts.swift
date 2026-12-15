import Foundation

/// A board flattened into comparable facts. Alerts, history, goals and loose ends all read this, so they agree with each other.
/// `bridge/hermsight-push/watch.py` builds the same thing on the computer; `bridge/tests/watch_vectors.json` keeps the two in step.
public struct BoardFacts: Sendable {
    public struct Item: Sendable, Hashable { public var id: String, title: String, fields: [String: JSONValue] }
    public struct Group: Sendable {
        public var id: String, title: String, kind: String, items: [String: Item], order: [String],
            columns: [BoardWidget.Column]
    }
    public var groups: [String: Group] = [:]
    public var order: [String] = []

    public init(_ b: Board) {
        for w in b.widgets {
            var kind = ""
            var items: [Item] = []
            var cols: [BoardWidget.Column] = []
            switch w.content {
            case .stats(let s):
                kind = "stats"
                items = s.map { Item(id: $0.label, title: $0.label, fields: ["value": .string($0.value)]) }
            case .progress(let p):
                kind = "progress"
                items = p.map {
                    Item(
                        id: $0.label, title: $0.label, fields: ["value": .number($0.value), "total": .number($0.total)])
                }
            case .table(let t), .kanban(let t, _):
                kind = "rows"
                cols = t.columns
                items = t.rows.map { Item(id: $0.id, title: $0.text(t.columns[0].key), fields: $0.cells) }
            case .list(let l), .timeline(let l):
                kind = "list"
                items = l.map { Item(id: $0.id, title: $0.title, fields: ["detail": .string($0.detail)]) }
            case .checklist(let l):
                kind = "checklist"
                items = l.map {
                    Item(id: $0.id, title: $0.title, fields: ["done": .string($0.done == true ? "Yes" : "No")])
                }
            default: continue
            }
            var d: [String: Item] = [:]
            var o: [String] = []
            for i in items where d[i.id] == nil {
                d[i.id] = i
                o.append(i.id)
            }
            groups[w.id] = Group(id: w.id, title: w.title, kind: kind, items: d, order: o, columns: cols)
            order.append(w.id)
        }
    }

    /// "$1,149", "18%", "1.2k" and "-$46" as numbers. Anything without a digit is not one.
    public static func number(_ v: JSONValue?) -> Double? {
        guard let v else { return nil }
        if let n = v.number { return n }
        guard let s = v.string else { return nil }
        var digits = ""
        var negative = false
        var scale = 1.0
        var started = false
        for c in s {
            if c.isASCII, c.isNumber {
                digits.append(c)
                started = true
            } else if c == ".", started {
                digits.append(c)
            } else if c == ",", started {
                continue
            } else if !started, c == "-" || c == "−" {
                negative = true
            } else if started {
                if c == "k" || c == "K" { scale = 1e3 } else if c == "m" || c == "M" { scale = 1e6 }
                break
            }
        }
        while digits.hasSuffix(".") { digits.removeLast() }
        guard started, let n = Double(digits) else { return nil }
        return (negative ? -n : n) * scale
    }

    /// Everything on the board that can be counted, so it can be charted or aimed at.
    public var numbers: [String: Double] {
        var out: [String: Double] = [:]
        for (w, g) in groups {
            switch g.kind {
            case "stats", "progress":
                for i in g.items.values { if let n = Self.number(i.fields["value"]) { out["stat/\(i.id)"] = n } }
            case "rows":
                out["rows/\(w)"] = Double(g.items.count)
                for c in g.columns where c.kind == .status {
                    for i in g.items.values {
                        let s = i.fields[c.key]?.display ?? ""
                        if !s.isEmpty { out["status/\(w)/\(c.key)/\(s)", default: 0] += 1 }
                    }
                }
            case "checklist": out["done/\(w)"] = Double(g.items.values.filter { $0.fields["done"] == "Yes" }.count)
            case "list": out["rows/\(w)"] = Double(g.items.count)
            default: break
            }
        }
        return out
    }

    /// A readable name for a key from `numbers`.
    public func label(_ key: String) -> String {
        let p = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        func name(_ w: String) -> String { groups[w].map { $0.title.isEmpty ? "Items" : $0.title } ?? "Items" }
        switch p.first {
        case "stat": return p.dropFirst().joined(separator: "/")
        case "rows" where p.count >= 2: return "\(name(p[1])), total"
        case "status" where p.count >= 4: return p[3...].joined(separator: "/")
        case "done" where p.count >= 2: return "\(name(p[1])), done"
        default: return key
        }
    }

    public var metricKeys: [String] {
        numbers.keys.sorted { label($0).localizedStandardCompare(label($1)) == .orderedAscending }
    }
}

public enum Status {
    static let finished = [
        "offer", "reject", "done", "closed", "declin", "accept", "hired", "withdrawn", "complete", "cancel", "paid",
        "lost", "won", "ghosted", "expired", "archived",
    ]
    static let waiting = ["applied", "sent", "submitted", "waiting", "pending", "contacted", "follow", "requested"]
    public static func isFinished(_ s: String) -> Bool {
        let t = s.lowercased()
        return finished.contains(where: t.contains)
    }

    public static func isWaiting(_ s: String) -> Bool {
        let t = s.lowercased()
        return !isFinished(t) && waiting.contains(where: t.contains)
    }
}
