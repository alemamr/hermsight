import Foundation

/// A dashboard Hermes keeps up to date. Decoding is per-widget: one bad widget never hides the rest.
public struct Board: Identifiable, Sendable, Hashable {
    public var id: String, title: String, icon: String, accent: String, summary: String
    public var updatedAt: Date?, jobID: String?, sessionID: String?
    public var widgets: [BoardWidget]
    public var unreadable: Int
    public var raw: String

    public init?(id fallback: String, json: String) {
        guard let v = try? JSONValue.parse(json), v.object != nil else { return nil }
        id = fallback
        title = v["title"].string ?? fallback.replacingOccurrences(of: "-", with: " ").capitalized
        icon = v["icon"].string ?? "square.grid.2x2"
        accent = v["accent"].string ?? "blue"
        summary = v["summary"].string ?? ""
        updatedAt = HermesDate.parse(v["updated_at"])
        jobID = v["job_id"].string
        sessionID = v["session_id"].string
        let all = v["widgets"].array ?? []
        var seen = Set<String>()
        var ok: [BoardWidget] = []
        for (i, w) in all.enumerated() {
            guard var b = BoardWidget(w, index: i) else { continue }
            if !seen.insert(b.id).inserted {
                b.id += "-\(i)"
                seen.insert(b.id)
            }
            ok.append(b)
        }
        widgets = ok
        unreadable = all.count - ok.count
        raw = json
    }

    public var headline: BoardWidget.Stat? {
        for w in widgets { if case .stats(let s) = w.content, let f = s.first { return f } }
        return nil
    }

    public var stats: [BoardWidget.Stat] {
        widgets.flatMap { w -> [BoardWidget.Stat] in
            if case .stats(let s) = w.content { return s }
            return []
        }
    }

    public func isStale(now: Date = .now, after: TimeInterval = 36 * 3600) -> Bool {
        updatedAt.map { now.timeIntervalSince($0) > after } ?? false
    }
}

public struct BoardWidget: Identifiable, Sendable, Hashable {
    public struct Stat: Identifiable, Sendable, Hashable {
        public var id: String { label }
        public var label: String, value: String, delta: String, trend: String, tone: String
    }

    public struct Column: Identifiable, Sendable, Hashable {
        public enum Kind: String, Sendable { case text, status, date, link, number, money }
        public var id: String { key }
        public var key: String, label: String, kind: Kind
    }

    public struct Row: Identifiable, Sendable, Hashable {
        public var id: String, cells: [String: JSONValue]
        public func text(_ key: String) -> String { cells[key]?.display ?? "" }
    }

    public struct Table: Sendable, Hashable {
        public var columns: [Column], rows: [Row], editable: Set<String>, options: [String: [String]]
    }

    public struct Point: Sendable, Hashable { public var x: String, y: Double }
    public struct Series: Identifiable, Sendable, Hashable {
        public var id: String { name }
        public var name: String, points: [Point]
    }

    public struct Chart: Sendable, Hashable {
        public enum Style: String, Sendable { case line, bar, area, donut }
        public var style: Style, series: [Series], unit: String
    }

    public struct Entry: Identifiable, Sendable, Hashable {
        public var id: String, title: String, detail: String, url: URL?, done: Bool?, date: Date?, tone: String
        /// The date is a whole day with no time.
        public var allDay = false
    }

    public struct Progress: Identifiable, Sendable, Hashable {
        public var id: String { label }
        public var label: String, value: Double, total: Double, tone: String
    }

    public struct Action: Identifiable, Sendable, Hashable {
        public var id: String { label }
        public var label: String, prompt: String, icon: String
    }

    public enum Content: Sendable, Hashable {
        case stats([Stat]), table(Table), kanban(Table, groupBy: String), chart(Chart), list([Entry]), checklist(
            [Entry])
        case progress([Progress]), timeline([Entry]), markdown(String), actions([Action])
    }
    public var id: String, title: String, content: Content

    init?(_ v: JSONValue, index: Int) {
        guard let type = v["type"].string else { return nil }
        id = v["id"].string ?? "\(type)-\(index)"
        title = v["title"].string ?? ""
        let items = v["items"].array ?? []
        func entries(_ a: [JSONValue]) -> [Entry] {
            a.enumerated().compactMap { i, e in
                guard let t = e.string ?? e["title"].string ?? e["text"].string else { return nil }
                return Entry(
                    id: e["id"].display.isEmpty ? "\(i)-\(t)" : e["id"].display, title: t,
                    detail: e["detail"].string ?? e["subtitle"].string ?? "",
                    url: Self.safeURL(e["url"].string), done: e["done"].bool, date: HermesDate.parse(e["date"]),
                    tone: e["tone"].string ?? "", allDay: HermesDate.isDateOnly(e["date"]))
            }
        }

        func table() -> Table? {
            let cols = (v["columns"].array ?? []).compactMap { c -> Column? in
                if let s = c.string { return Column(key: s, label: s.capitalized, kind: .text) }
                guard let k = c["key"].string else { return nil }
                return Column(
                    key: k, label: c["label"].string ?? k.capitalized,
                    kind: c["kind"].string.flatMap(Column.Kind.init) ?? .text)
            }
            guard !cols.isEmpty else { return nil }
            var seen = Set<String>()
            let rows = (v["rows"].array ?? []).enumerated().compactMap { i, r -> Row? in
                var cells: [String: JSONValue]
                if let o = r.object {
                    cells = o
                } else if let a = r.array {
                    cells = Dictionary(zip(cols.map(\.key), a), uniquingKeysWith: { $1 })
                } else {
                    return nil
                }
                var rid = cells["id"]?.display ?? ""
                if rid.isEmpty { rid = cells[cols[0].key]?.display ?? "\(i)" }
                if !seen.insert(rid).inserted {
                    rid += "#\(i)"
                    seen.insert(rid)
                }
                cells["id"] = nil
                return Row(id: rid, cells: cells)
            }
            var opts: [String: [String]] = [:]
            for (k, o) in v["options"].object ?? [:] { opts[k] = o.array?.compactMap(\.string) }
            return Table(
                columns: cols, rows: rows, editable: Set((v["editable"].array ?? []).compactMap(\.string)),
                options: opts)
        }
        switch type {
        case "stats":
            content = .stats(
                items.compactMap { s in
                    s["label"].string.map {
                        Stat(
                            label: $0, value: s["value"].display, delta: s["delta"].display,
                            trend: s["trend"].string ?? "", tone: s["tone"].string ?? "")
                    }
                })
        case "table":
            guard let t = table() else { return nil }
            content = .table(t)
        case "kanban":
            guard let t = table() else { return nil }
            content = .kanban(
                t, groupBy: v["group_by"].string ?? t.columns.first { $0.kind == .status }?.key ?? t.columns[0].key)
        case "chart":
            let series = (v["series"].array ?? []).compactMap { s -> Series? in
                let pts = (s["points"].array ?? []).compactMap { p -> Point? in
                    // A chart can't be drawn across an absurd range.
                    if let y = p["y"].number, abs(y) < 1e12 { return Point(x: p["x"].display, y: y) }
                    if let a = p.array, a.count == 2, let y = a[1].number, abs(y) < 1e12 {
                        return Point(x: a[0].display, y: y)
                    }
                    return nil
                }
                return pts.isEmpty ? nil : Series(name: s["name"].string ?? "Value", points: pts)
            }
            content = .chart(
                Chart(
                    style: v["style"].string.flatMap(Chart.Style.init) ?? .line, series: series,
                    unit: v["unit"].string ?? ""))
        case "list", "links": content = .list(entries(items))
        case "checklist": content = .checklist(entries(items))
        case "timeline": content = .timeline(entries(items))
        case "progress":
            content = .progress(
                items.compactMap { p in
                    guard let l = p["label"].string, let x = p["value"].number, abs(x) < 1e15 else { return nil }
                    return Progress(
                        label: l, value: x, total: max(p["total"].number ?? 100, 0.0001), tone: p["tone"].string ?? "")
                })
        case "markdown", "text": content = .markdown(v["text"].string ?? "")
        case "actions":
            content = .actions(
                items.compactMap { a in
                    guard let l = a["label"].string, let p = a["prompt"].string else { return nil }
                    return Action(label: l, prompt: p, icon: a["icon"].string ?? "bolt")
                })
        default: return nil
        }
    }

    /// Board files are written by an agent that reads the open web, so only ordinary web links are tappable.
    static func safeURL(_ s: String?) -> URL? {
        guard let s, let u = URL(string: s), let scheme = u.scheme?.lowercased(),
            ["https", "http", "mailto"].contains(scheme)
        else { return nil }
        return u
    }
}

/// What the person changed on the phone. Only the app writes this file, so it never races Hermes.
public struct BoardEdits: Codable, Sendable, Hashable {
    public struct Edit: Codable, Sendable, Hashable {
        public var value: JSONValue
        public var at: Date
    }
    /// widget id → row or item id → field → edit
    public var edits: [String: [String: [String: Edit]]] = [:]
    public init() {}

    public static func decode(_ text: String) -> BoardEdits? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(BoardEdits.self, from: Data(text.utf8))
    }

    public func encoded() -> String {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(decoding: e.encode(self), as: UTF8.self)) ?? "{}"
    }

    public mutating func set(_ widget: String, _ item: String, _ field: String, _ value: JSONValue, at: Date = .now) {
        edits[widget, default: [:]][item, default: [:]][field] = Edit(value: value, at: at)
    }

    public var isEmpty: Bool { edits.isEmpty }

    /// Shows the person's edits on top of what Hermes last wrote. Once Hermes has rewritten the board with the
    /// same value, or long after it could have seen the edit, the overlay drops out.
    public func apply(to board: Board) -> Board {
        var b = board
        for i in b.widgets.indices {
            guard let w = edits[b.widgets[i].id] else { continue }
            func patch(_ t: Table) -> Table {
                var t = t
                for r in t.rows.indices { for (f, e) in w[t.rows[r].id] ?? [:] { t.rows[r].cells[f] = e.value } }
                return t
            }
            switch b.widgets[i].content {
            case .table(let t): b.widgets[i].content = .table(patch(t))
            case .kanban(let t, let g): b.widgets[i].content = .kanban(patch(t), groupBy: g)
            case .checklist(var l):
                for r in l.indices { if let e = w[l[r].id]?["done"], let d = e.value.bool { l[r].done = d } }
                b.widgets[i].content = .checklist(l)
            default: break
            }
        }
        return b
    }
    typealias Table = BoardWidget.Table

    /// Edits Hermes has already folded into the board itself.
    public func pruned(against board: Board) -> BoardEdits {
        var out = self
        for w in board.widgets {
            guard let items = edits[w.id] else { continue }
            func settled(_ item: String, _ field: String, _ value: JSONValue?) {
                if let v = value, v == items[item]?[field]?.value {
                    out.edits[w.id]?[item]?[field] = nil
                    if out.edits[w.id]?[item]?.isEmpty == true { out.edits[w.id]?[item] = nil }
                    if out.edits[w.id]?.isEmpty == true { out.edits[w.id] = nil }
                }
            }
            switch w.content {
            case .table(let t), .kanban(let t, _):
                for r in t.rows { for f in (items[r.id] ?? [:]).keys { settled(r.id, f, r.cells[f]) } }
            case .checklist(let l): for e in l { settled(e.id, "done", e.done.map(JSONValue.bool)) }
            default: break
            }
        }
        return out
    }
}

/// What is different since the person last looked, so updates are not buried.
public struct BoardChanges: Sendable, Hashable {
    public var added: Set<String> = [], changed: Set<String> = []
    public var count: Int { added.count + changed.count }
    public init(from old: Board?, to new: Board) {
        guard let old else { return }
        func rows(_ b: Board) -> [String: JSONValue] {
            var out: [String: JSONValue] = [:]
            for w in b.widgets {
                switch w.content {
                case .table(let t), .kanban(let t, _): for r in t.rows { out[w.id + "/" + r.id] = .object(r.cells) }
                case .stats(let s): for x in s { out[w.id + "/" + x.id] = .string(x.value) }
                case .list(let l), .timeline(let l), .checklist(let l):
                    for e in l { out[w.id + "/" + e.id] = .string(e.title + "|" + e.detail) }
                case .progress(let p): for x in p { out[w.id + "/" + x.id] = .number(x.value) }
                default: break
                }
            }
            return out
        }
        let a = rows(old)
        let b = rows(new)
        for (k, v) in b { if let o = a[k] { if o != v { changed.insert(k) } } else { added.insert(k) } }
    }
}
