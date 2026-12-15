import Foundation

/// One search over everything that's already on the phone. Every word has to match somewhere; a title match ranks first.
public enum Finder {
    public struct Hit: Identifiable, Sendable, Hashable {
        public enum Place: Sendable, Hashable {
            case board(String), result(InboxEvent), playbook(String), automation(String)
        }
        public var id: String, title: String, detail: String, place: Place
        var rank: Int
    }

    static func words(_ q: String) -> [String] { q.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }
    static func rank(_ words: [String], title: String, rest: String) -> Int? {
        let t = title.lowercased()
        let all = t + "\n" + rest.lowercased()
        guard words.allSatisfy({ all.localizedStandardContains($0) }) else { return nil }
        if t.hasPrefix(words[0]) { return 0 }
        return words.allSatisfy({ t.localizedStandardContains($0) }) ? 1 : 2
    }

    public static func search(
        _ query: String, boards: [Board], results: [InboxEvent], playbooks: [Playbook], jobs: [CronJob], limit: Int = 40
    ) -> [Hit] {
        let w = words(query)
        guard !w.isEmpty else { return [] }
        var out: [Hit] = []
        for b in boards {
            if let r = rank(w, title: b.title, rest: b.summary) {
                out.append(.init(id: "b|\(b.id)", title: b.title, detail: b.summary, place: .board(b.id), rank: r))
            }
            let f = BoardFacts(b)
            for g in f.order {
                guard let group = f.groups[g], group.kind != "stats", group.kind != "progress" else { continue }
                for k in group.order {
                    let i = group.items[k]!
                    let rest =
                        group.columns.isEmpty
                        ? i.fields.values.map(\.display)
                            .joined(separator: " ")
                        : group.columns.dropFirst()
                            .map { BoardExport.readable($0, .init(id: k, cells: i.fields)) }
                            .filter { !$0.isEmpty && !$0.hasPrefix("http") }
                            .joined(separator: ", ")
                    if let r = rank(w, title: i.title, rest: rest) {
                        out.append(
                            .init(
                                id: "i|\(b.id)|\(g)|\(k)", title: i.title,
                                detail: rest.isEmpty || group.kind == "checklist" ? b.title : "\(b.title): \(rest)",
                                place: .board(b.id), rank: r))
                    }
                }
            }
        }
        for e in results {
            if let r = rank(w, title: e.title, rest: e.body) {
                out.append(.init(id: "r|\(e.id)", title: e.title, detail: e.body, place: .result(e), rank: r))
            }
        }
        for p in playbooks {
            if let r = rank(w, title: p.title, rest: p.steps.joined(separator: " ")) {
                out.append(
                    .init(id: "p|\(p.id)", title: p.title, detail: p.steps.first ?? "", place: .playbook(p.id), rank: r)
                )
            }
        }
        for j in jobs {
            if let r = rank(w, title: j.name, rest: "") {
                out.append(
                    .init(id: "j|\(j.id)", title: j.name, detail: j.scheduleText, place: .automation(j.id), rank: r))
            }
        }
        return Array(
            out.enumerated()
                .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .map(\.element)
                .prefix(limit))
    }
}
