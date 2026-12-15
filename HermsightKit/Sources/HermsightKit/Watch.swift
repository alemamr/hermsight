import CryptoKit
import Foundation

/// "Tell me when…" about something on a board. Checked on the computer by the push plugin, and by the app as a backstop.
public struct WatchRule: Codable, Identifiable, Sendable, Hashable, Syncable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case newItem = "new_item", equals, below, above, changed, stale
    }
    public var id: String, board: String, boardTitle: String, kind: Kind
    public var widget: String, item: String, field: String, value: String, number: Double
    public var enabled: Bool, updatedAt: Date, deleted: Bool
    public init(
        id: String = UUID().uuidString.lowercased(), board: String, boardTitle: String, kind: Kind, widget: String = "",
        item: String = "", field: String = "", value: String = "", number: Double = 0, enabled: Bool = true,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.board = board
        self.boardTitle = boardTitle
        self.kind = kind
        self.widget = widget
        self.item = item
        self.field = field
        self.value = value
        self.number = number
        self.enabled = enabled
        self.updatedAt = updatedAt
        deleted = false
    }

    public struct Hit: Sendable, Hashable { public var id: String, title: String, body: String }

    private func satisfied(_ i: BoardFacts.Item) -> Bool {
        switch kind {
        case .equals: (i.fields[field]?.display ?? "").compare(value, options: .caseInsensitive) == .orderedSame
        case .below: BoardFacts.number(i.fields[field]).map { $0 < number } ?? false
        case .above: BoardFacts.number(i.fields[field]).map { $0 > number } ?? false
        default: false
        }
    }

    /// Fires on the moment something becomes true, never on every check while it stays true.
    /// Changes the person made themselves are skipped: they already know.
    public func hits(from old: Board?, to new: Board, edits: BoardEdits? = nil, now: Date = .now) -> [Hit] {
        guard enabled, !deleted, new.id == board else { return [] }
        let stamp = new.updatedAt.map { "\(Int($0.timeIntervalSince1970))" } ?? ""
        func hit(_ key: String, _ body: String) -> Hit {
            let d = SHA256.hash(data: Data("\(id)|\(key)|\(stamp)".utf8))
                .prefix(12)
                .map { String(format: "%02x", $0) }
                .joined()
            return Hit(id: "w" + d, title: new.title, body: body)
        }
        if kind == .stale {
            guard let u = new.updatedAt, number > 0, now.timeIntervalSince(u) > number * 3600 else { return [] }
            return [hit("stale", "Not updated for \(number.clampedInt) hours")]
        }
        guard let old else { return [] }
        let a = BoardFacts(old)
        let b = BoardFacts(new)
        var out: [Hit] = []
        for w in b.order where widget.isEmpty || w == widget {
            guard let g = b.groups[w] else { continue }
            let before = a.groups[w]?.items ?? [:]
            if kind == .newItem && !["rows", "list", "checklist"].contains(g.kind) { continue }
            for key in g.order where item.isEmpty || key == item {
                guard let i = g.items[key] else { continue }
                let was = before[key]
                func mine(_ f: String) -> Bool { edits?.edits[w]?[key]?[f]?.value == i.fields[f] && i.fields[f] != nil }
                switch kind {
                case .newItem: if was == nil { out.append(hit(w + "/" + key, "New: \(i.title)")) }
                case .changed:
                    guard let was else { continue }
                    let f =
                        field.isEmpty
                        ? i.fields.keys.sorted()
                            .filter { i.fields[$0] != was.fields[$0] && !mine($0) }
                        : (i.fields[field] != was.fields[field] && !mine(field) ? [field] : [])
                    if let first = f.first {
                        let v = i.fields[first]?.display ?? ""
                        out.append(hit(w + "/" + key, v.isEmpty ? "\(i.title) changed" : "\(i.title): \(v)"))
                    }
                default:
                    guard satisfied(i), !(was.map(satisfied) ?? false), !mine(field) else { continue }
                    out.append(hit(w + "/" + key, "\(i.title): \(i.fields[field]?.display ?? "")"))
                }
            }
        }
        if out.count > 4 {
            let names = out.prefix(3).map(\.body).joined(separator: "; ")
            return [hit("many", "\(out.count) matches. \(names) and more")]
        }
        return out
    }
}
