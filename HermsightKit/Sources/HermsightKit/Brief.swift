import Foundation

/// The state of things in under a minute, from what the app already knows. No model is involved, so it can't make anything up.
public struct Brief: Sendable, Hashable {
    /// Where a line of the brief leads. Every line leads somewhere.
    public enum Link: Sendable, Hashable {
        case chat(String), board(String), result(String), automation(String), loose(String), goals
    }

    public struct Item: Sendable, Hashable, Identifiable {
        public var id: String
        public var title: String, detail: String
        public var link: Link?
        public init(id: String, title: String, detail: String = "", link: Link? = nil) {
            self.id = id
            self.title = title
            self.detail = detail
            self.link = link
        }
        /// For reading aloud, and for the one-line forms.
        public var line: String { detail.isEmpty ? title : "\(title): \(detail)" }
    }

    public struct Section: Sendable, Hashable, Identifiable {
        public var id: String { title }
        public var title: String, icon: String, items: [Item]
        public var lines: [String] { items.map(\.line) }
    }
    public var sections: [Section]
    public var isEmpty: Bool { sections.isEmpty }

    public init(
        waiting: [Item], loose: [LooseEnd], results: [InboxEvent],
        boards: [(id: String, title: String, changes: Int, summary: String)],
        goals: [(title: String, value: Double, target: Double)], next: [(id: String, name: String, at: Date)],
        now: Date = .now
    ) {
        var s: [Section] = []
        func add(_ t: String, _ i: String, _ l: [Item]) {
            if !l.isEmpty { s.append(.init(title: t, icon: i, items: l)) }
        }
        func end(_ l: LooseEnd) -> Item {
            .init(id: "loose|" + l.id, title: l.title, detail: l.detail, link: .loose(l.id))
        }
        add("Needs you", "hand.raised.fill", waiting)
        add("Coming up", "calendar", loose.filter { $0.kind == .soon }.prefix(5).map(end))
        add(
            "Finished", "checkmark.circle.fill",
            results.filter { [.done, .cron, .failed].contains($0.kind) }
                .prefix(5)
                .map { e in
                    let link: Link =
                        e.sessionID.map(Link.chat) ?? e.boardID.map(Link.board) ?? .result(e.id)
                    return Item(
                        id: "result|" + e.id, title: e.headline ?? e.displayTitle,
                        detail: (e.kind == .failed ? "Stopped early. " : "") + e.displaySummary, link: link)
                })
        add(
            "Changed on your boards", "square.grid.2x2.fill",
            boards.filter { $0.changes > 0 }
                .prefix(5)
                .map {
                    Item(
                        id: "board|" + $0.id, title: $0.title,
                        detail: $0.summary.isEmpty
                            ? "\($0.changes) change\($0.changes == 1 ? "" : "s")"
                            : HumanText.shorten($0.summary, to: 140),
                        link: .board($0.id))
                })
        add(
            "Slipping", "link",
            loose.filter { [.overdue, .noReply, .failing, .stale].contains($0.kind) }.prefix(4).map(end))
        add(
            "Goals", "target",
            goals.prefix(4).map {
                Item(
                    id: "goal|" + $0.title, title: $0.title,
                    detail:
                        "\($0.value.formatted(.number.precision(.fractionLength(0...1)))) of \($0.target.formatted(.number.precision(.fractionLength(0...1))))",
                    link: .goals)
            })
        add(
            "Next from Hermes", "clock.fill",
            next.prefix(2).map {
                Item(
                    id: "next|" + $0.id, title: PlainName.title($0.name),
                    detail: $0.at.formatted(date: .omitted, time: .shortened), link: .automation($0.id))
            })
        sections = s
    }

    public var spoken: String {
        if sections.isEmpty { return "You’re all caught up. Nothing needs you right now." }
        return sections.map { s in
            s.title + ". "
                + s.lines.map { $0.hasSuffix(".") || $0.hasSuffix("…") ? $0 : $0 + "." }.joined(separator: " ")
        }
        .joined(separator: " ")
    }

    public var headline: String {
        let n: (String) -> Int = { t in sections.first { $0.title == t }?.items.count ?? 0 }
        var p: [String] = []
        if n("Needs you") > 0 { p.append("\(n("Needs you")) waiting on you") }
        if n("Coming up") > 0 { p.append("\(n("Coming up")) coming up") }
        if n("Finished") > 0 { p.append("\(n("Finished")) finished") }
        if n("Changed on your boards") > 0 {
            p.append("\(n("Changed on your boards")) board\(n("Changed on your boards") == 1 ? "" : "s") changed")
        }
        if n("Slipping") > 0 { p.append("\(n("Slipping")) slipping") }
        return p.isEmpty ? "All caught up" : p.joined(separator: ", ")
    }
}

public enum BoardExport {
    /// Opens cleanly in Numbers, Excel and Sheets. Text that a spreadsheet would run as a formula is made inert.
    public static func csv(_ t: BoardWidget.Table) -> String {
        func cell(_ s: String) -> String {
            var s = s
            if let f = s.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(f), Double(s) == nil { s = "'" + s }
            return s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline })
                ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        let rows = [t.columns.map(\.label)] + t.rows.map { r in t.columns.map { r.text($0.key) } }
        return "\u{FEFF}" + rows.map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Dates as a person writes them. Spreadsheets get the original, which sorts correctly.
    static func readable(_ c: BoardWidget.Column, _ r: BoardWidget.Row) -> String {
        let s = r.text(c.key)
        guard c.kind == .date, let d = HermesDate.parse(r.cells[c.key] ?? .null) else { return s }
        return d.formatted(date: .abbreviated, time: s.count <= 10 ? .omitted : .shortened)
    }

    public static func markdown(_ b: Board) -> String {
        var s = "# \(b.title)\n\n"
        if !b.summary.isEmpty { s += b.summary + "\n\n" }
        if let u = b.updatedAt { s += "_Updated \(u.formatted(date: .long, time: .shortened))_\n\n" }
        func esc(_ t: String) -> String {
            t.replacingOccurrences(of: "|", with: "\\|")
                .split(whereSeparator: \.isNewline)
                .joined(separator: " ")
        }
        for w in b.widgets {
            if case .actions = w.content { continue }
            if !w.title.isEmpty { s += "## \(w.title)\n\n" }
            switch w.content {
            case .stats(let x):
                s += x.map { "- **\($0.label):** \($0.value)\($0.delta.isEmpty ? "" : " (\($0.delta))")" }
                    .joined(separator: "\n")
            case .table(let t), .kanban(let t, _):
                s +=
                    "| "
                    + t.columns.map { esc($0.label) }
                    .joined(separator: " | ") + " |\n|"
                    + t.columns.map { _ in "---|" }
                    .joined() + "\n"
                s += t.rows.map { r in "| " + t.columns.map { esc(readable($0, r)) }.joined(separator: " | ") + " |" }
                    .joined(separator: "\n")
            case .list(let l), .timeline(let l):
                s += l.map {
                    "- \($0.date.map { $0.formatted(date: .abbreviated, time: .omitted) + ": " } ?? "")\($0.title)\($0.detail.isEmpty ? "" : " — \($0.detail)")"
                }
                .joined(separator: "\n")
            case .checklist(let l):
                s += l.map { "- [\($0.done == true ? "x" : " ")] \($0.title)" }
                    .joined(separator: "\n")
            case .progress(let p):
                s += p.map { "- \($0.label): \($0.value.formatted()) of \($0.total.formatted())" }
                    .joined(separator: "\n")
            case .chart(let c):
                s += c.series.map {
                    "- \($0.name): " + $0.points.map { "\($0.x) \($0.y.formatted())" }.joined(separator: ", ")
                }
                .joined(separator: "\n")
            case .markdown(let t): s += t
            case .actions: break
            }
            s += "\n\n"
        }
        return s
    }
}

extension BoardExport {
    public static func html(_ b: Board) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        var s =
            "<html><head><meta charset=\"utf-8\"><style>body{font:12px -apple-system,Helvetica;color:#111}h1{font-size:24px;margin:0 0 4px}h2{font-size:15px;margin:20px 0 6px}p{margin:4px 0}table{width:100%;border-collapse:collapse}th{text-align:left;font-size:10px;color:#555;border-bottom:1px solid #999;padding:4px}td{font-size:10px;border-bottom:1px solid #ddd;padding:5px 4px;vertical-align:top}.m{color:#666}</style></head><body>"
        s += "<h1>\(esc(b.title))</h1>"
        if let u = b.updatedAt { s += "<p class=m>Updated \(esc(u.formatted(date: .long, time: .shortened)))</p>" }
        if !b.summary.isEmpty { s += "<p>\(esc(b.summary))</p>" }
        for w in b.widgets {
            if case .actions = w.content { continue }
            if !w.title.isEmpty { s += "<h2>\(esc(w.title))</h2>" }
            switch w.content {
            case .stats(let x):
                s +=
                    "<table>"
                    + x.map { "<tr><td>\(esc($0.label))</td><td><b>\(esc($0.value))</b> \(esc($0.delta))</td></tr>" }
                    .joined() + "</table>"
            case .table(let t), .kanban(let t, _):
                s +=
                    "<table><tr>"
                    + t.columns.map { "<th>\(esc($0.label))</th>" }
                    .joined() + "</tr>"
                    + t.rows.map { r in "<tr>" + t.columns.map { "<td>\(esc(readable($0, r)))</td>" }.joined() + "</tr>"
                    }
                    .joined() + "</table>"
            case .list(let l), .timeline(let l):
                s += l.map {
                    "<p>\($0.date.map { esc($0.formatted(date: .abbreviated, time: .omitted)) + ": " } ?? "")\(esc($0.title)) <span class=m>\(esc($0.detail))</span></p>"
                }
                .joined()
            case .checklist(let l): s += l.map { "<p>\($0.done == true ? "☑" : "☐") \(esc($0.title))</p>" }.joined()
            case .progress(let p):
                s += p.map { "<p>\(esc($0.label)): \($0.value.formatted()) of \($0.total.formatted())</p>" }
                    .joined()
            case .chart(let c):
                s += c.series.map { x in
                    "<table><tr><th></th><th>\(esc(x.name))</th></tr>"
                        + x.points.map { "<tr><td>\(esc($0.x))</td><td>\($0.y.formatted())</td></tr>" }.joined()
                        + "</table>"
                }
                .joined()
            case .markdown(let t): s += "<p>" + esc(t).replacingOccurrences(of: "\n", with: "<br>") + "</p>"
            case .actions: break
            }
        }
        return s + "</body></html>"
    }
}
