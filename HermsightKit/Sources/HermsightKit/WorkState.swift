import Foundation

/// What a chat is doing, for every place that says so: Today, the chat's header, Chats, the Lock Screen card and
/// the Dynamic Island. One rule, so no screen calls a chat working on evidence another screen would reject.
public enum WorkState: Sendable, Equatable {
    case idle
    /// The app can't tell right now: it is offline, just back from the background, or hasn't heard from Hermes yet.
    case checking
    case working(String)
    /// Hermes says it is running, but nothing has come from the computer for a while.
    case quiet(String)

    /// The words to show, or nil when there is nothing to say.
    public var text: String? {
        switch self {
        case .idle: nil
        case .checking: "Checking…"
        case .working(let s), .quiet(let s): s
        }
    }
    public var isWorking: Bool { if case .working = self { true } else { false } }

    /// Whether a Lock Screen card for this chat should end. Both have to agree: Hermes no longer lists it, and the
    /// chat itself has stopped. Hermes's list can lag a moment behind a chat that has just started.
    public static func cardEnds(listed: Bool, transcript t: Transcript?, now: Date = .now) -> Bool {
        !listed && !(t?.isBusy(now: now) ?? false)
    }

    /// - Parameters:
    ///   - listed: Hermes's live list says this chat is running.
    ///   - confirmed: that list was fetched since the app last came online or back to the screen.
    public static func of(listed: Bool, confirmed: Bool, transcript t: Transcript?, now: Date = .now) -> WorkState {
        guard let t else { return listed ? .checking : .idle }
        // What the app last heard may be from before it went away. It says so instead of guessing.
        guard confirmed, !t.unsure else { return listed || t.isBusy(now: now) ? .checking : .idle }
        if listed {
            if t.isStalled(now: now) { return .quiet(t.workingText(now: now)) }
            // Hermes says running but this chat hasn't caught up with it yet.
            return t.isRunning ? .working(t.workingText(now: now)) : .checking
        }
        // Hermes lists nothing running. Only a helper heard from just now still counts.
        if t.agents.contains(where: \.isActive), t.quietFor(now: now) < Transcript.quietAfter {
            return .working(t.live?.text ?? "A helper is working")
        }
        return .idle
    }
}
