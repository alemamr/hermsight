import Foundation

/// What the phone may announce by itself.
///
/// The computer decides what is worth an alert, waits through quiet hours, keeps scheduled checks silent, and tries
/// again when an alert doesn't get through. While it does, the phone adds nothing: it can't see those decisions, and
/// everything it announced on top came as a burst of doubles whenever iOS happened to wake it. Only a computer without
/// the plugin leaves the phone to notice results, and then several at once make one alert.
public enum PhoneAlerts {
    public enum Alert: Equatable, Sendable {
        case one(InboxEvent)
        case several([InboxEvent])
    }

    /// - Parameters:
    ///   - known: ids that were in the inbox before this look.
    ///   - told: ids and chats the person has already been alerted about, and when.
    public static func afterALook(
        unread: [InboxEvent], known: Set<String>, told: [String: Date], computerSends: Bool, now: Date = .now
    ) -> Alert? {
        guard !computerSends else { return nil }
        var chats: Set<String> = []
        let fresh = unread.sorted { $0.date > $1.date }
            .filter { e in
                guard !known.contains(e.id), told[e.id] == nil, !e.isRoutine, !e.isExpired(now: now),
                    now.timeIntervalSince(e.date) < 12 * 3600
                else { return false }
                guard let s = e.sessionID else { return true }
                // The same finished turn, noticed first over the live connection and now in the list of chats.
                if let at = told[s], e.date.timeIntervalSince(at) < 90 { return false }
                return chats.insert(s).inserted
            }
        return fresh.isEmpty ? nil : fresh.count == 1 ? .one(fresh[0]) : .several(fresh)
    }

    /// The one alert for several results.
    public static func words(for all: [InboxEvent]) -> (title: String, body: String) {
        let names = all.prefix(3).map(\.displayTitle)
        let more = all.count - names.count
        return ("\(all.count) new results", names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : ""))
    }
}
