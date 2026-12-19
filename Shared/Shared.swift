import ActivityKit
import Foundation

/// The small slice of state the widgets read. Written by the app into the shared container.
nonisolated struct WidgetSnapshot: Codable, Sendable, Equatable {
    struct BoardCard: Codable, Sendable, Identifiable, Hashable {
        struct Stat: Codable, Sendable, Hashable { var label: String, value: String, delta: String, trend: String }
        var id: String, title: String, icon: String, accent: String, summary: String, updatedAt: Date?, stats: [Stat]
    }
    var boards: [BoardCard] = []
    var running: [String] = []
    var waiting = 0
    var unread = 0
    var updatedAt = Date.distantPast

    static let group = "group.app.hermsight.ios"
    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appending(path: "widgets.json")
    }

    static func load() -> WidgetSnapshot {
        guard let url, let d = try? Data(contentsOf: url) else { return WidgetSnapshot() }
        return (try? JSONDecoder().decode(WidgetSnapshot.self, from: d)) ?? WidgetSnapshot()
    }

    func save() {
        guard let url = Self.url, let d = try? JSONEncoder().encode(self) else { return }
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

nonisolated struct RunActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        var status: String, step: Int, finished: Bool, waiting: Bool
        /// When what is waiting is an approval the card itself can answer: what it is in plain words, and which one.
        var ask: String? = nil, prompt: String? = nil, generation: Int? = nil
    }
    var title: String, sessionID: String, startedAt: Date
}

nonisolated enum DeepLink {
    static let scheme = "hermsight"
    static func session(_ id: String) -> URL {
        URL(
            string:
                "hermsight://session/\(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id)")
            ?? newChat
    }

    static func board(_ id: String) -> URL {
        URL(
            string: "hermsight://board/\(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id)"
        )
            ?? boards
    }
    static let newChat = URL(string: "hermsight://new")!
    static let boards = URL(string: "hermsight://boards")!
}
