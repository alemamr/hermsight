import Foundation

/// Something Hermes made for the person: a page, a document, a picture. The plugin keeps the list on the computer.
public struct MadeFile: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case page, document, picture, sound, film
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .page: "Pages and games"
            case .document: "Documents"
            case .picture: "Pictures"
            case .sound: "Sound"
            case .film: "Video"
            }
        }
    }

    public var id: String { path }
    public var path: String, name: String, title: String, kind: Kind, size: Int, at: Date, session: String

    public init?(_ v: JSONValue) {
        guard let p = v["path"].string, !p.isEmpty, let k = v["kind"].string.flatMap(Kind.init) else { return nil }
        path = p
        name = v["name"].string ?? (p as NSString).lastPathComponent
        kind = k
        size = v["size"].int ?? 0
        at = Date(timeIntervalSince1970: v["at"].number ?? 0)
        session = v["session_id"].string ?? ""
        let given = (v["title"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = given.isEmpty ? Self.words(name, in: p) : given
    }

    public var entry: FileEntry { FileEntry(name: name, path: path) }

    /// "rep-run/index.html" is called "Rep run", "q3_report.pdf" is called "Q3 report".
    static func words(_ name: String, in path: String) -> String {
        var stem = (name as NSString).deletingPathExtension
        if ["index", "main", "page"].contains(stem.lowercased()) {
            let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).dropLast()
            stem = parts.last.map(String.init) ?? stem
        }
        let w = stem.split(whereSeparator: { "-_ ".contains($0) }).joined(separator: " ")
        return w.isEmpty ? name : w.prefix(1).uppercased() + w.dropFirst()
    }

    /// Newest first, under Today, This week and Earlier. Groups with nothing in them are left out.
    public static func grouped(
        _ all: [MadeFile], now: Date = .now, calendar: Calendar = .current
    ) -> [(
        title: String, files: [MadeFile]
    )] {
        let day = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: day) ?? day
        let sorted = all.sorted { $0.at > $1.at }
        return [
            ("Today", sorted.filter { $0.at >= day }), ("This week", sorted.filter { $0.at < day && $0.at >= week }),
            ("Earlier", sorted.filter { $0.at < week }),
        ].filter { !$0.1.isEmpty }
    }
}
