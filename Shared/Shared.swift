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
        /// What it asks in the request's own words, sealed by the computer for this phone; the card opens it.
        var askLocked: String? = nil
        /// When Hermes stops waiting for the answer, in seconds since 1970.
        var until: Double? = nil
        /// "allowed" or "denied", once an answer has gone, or "expired" when none came in time; "allow" or "deny"
        /// while the card's own tap is sending; and whether that send failed, so the buttons come back.
        var answered: String? = nil, answering: String? = nil, sendFailed: Bool? = nil
        /// Rises with each update the computer sends.
        var rev: Double? = nil
        /// The computer says the turn is open but nothing is running or being thought about, and hasn't been for a
        /// while. Only the computer can know that, so only its updates say it.
        var quiet: Bool? = nil
        /// When the computer was last heard from about this chat, in seconds since 1970.
        var since: Double? = nil
        /// Hermes's own plan for the task, when it keeps one: how far along, and the step under way.
        var planDone: Int? = nil, planTotal: Int? = nil, planNow: String? = nil

        /// Which card iOS puts on top when there are several: one that needs an answer, then work, then what's over.
        /// The relay and the computer's plugin give the same numbers (relay/core.mjs, live.py).
        var rank: Double { finished ? 0 : waiting ? 100 : 50 }

        /// The state once Hermes has stopped waiting: nothing left to tap, and the card says why.
        var ranOut: Self {
            var s = self
            s.answered = "expired"
            s.status = "Ran out"
            s.waiting = false
            s.prompt = nil
            s.generation = nil
            s.answering = nil
            s.sendFailed = nil
            return s
        }
        var heard: Date? { since.map { Date(timeIntervalSince1970: $0) } }
        var progress: Double? {
            guard let n = planTotal, n > 0 else { return nil }
            return Double(planDone ?? 0) / Double(n)
        }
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

/// The names the person gave their scheduled jobs, kept where the app and its notification extension both read.
/// An alert is put into words by the extension, which has none of the app's own state.
nonisolated enum JobNamesStore {
    private static let key = "jobNames"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.app.hermsight.ios") }
    static func save(_ names: [String: String]) { defaults?.set(names, forKey: key) }
    static func load() -> [String: String] { defaults?.dictionary(forKey: key) as? [String: String] ?? [:] }
}
