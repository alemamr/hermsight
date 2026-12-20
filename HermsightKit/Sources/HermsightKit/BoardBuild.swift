import Foundation

/// Where a board that Hermes was asked to build has got to, in words a person can act on: what is happening,
/// whether anything is wrong, and what can be done about it from here.
public struct BoardBuild: Sendable, Equatable {
    public enum Phase: String, Sendable {
        /// Hermes is on it and nothing looks wrong.
        case working
        /// Hermes asked something and can't go on until it is answered.
        case needsYou
        /// Still running, for longer than most boards take.
        case slow
        /// The computer can't be reached, so nothing can be told.
        case offline
        /// Hermes stopped and no board was saved.
        case failed
        /// Nothing is running and nothing was ever said.
        case lost
    }

    /// What can be done. The first one offered is the one most worth doing.
    public enum Action: String, Sendable, CaseIterable {
        case watch, answer, retry, ask, remove
    }

    /// What is known about the build at one moment.
    public struct Facts: Sendable, Equatable {
        public var started: Date
        /// Hermes is working on it right now.
        public var running: Bool
        /// Hermes is waiting for an approval or an answer.
        public var asking: Bool
        /// What it is doing this moment, when that is known.
        public var doing: String?
        /// What it said when it stopped.
        public var reply: String?
        /// The boards folder has been looked at since it stopped.
        public var checked: Bool
        public var online: Bool
        /// Whether the app has caught up with the chat at all. Just after the app opens, it has not yet.
        public var known: Bool
        /// Said to be running, with nothing from the computer for this long (past ``Transcript/quietAfter``).
        public var silentFor: TimeInterval?

        public init(
            started: Date, running: Bool = false, asking: Bool = false, doing: String? = nil, reply: String? = nil,
            checked: Bool = false, online: Bool = true, known: Bool = true, silentFor: TimeInterval? = nil
        ) {
            self.started = started
            self.running = running
            self.asking = asking
            self.doing = doing
            self.reply = reply
            self.checked = checked
            self.online = online
            self.known = known
            self.silentFor = silentFor
        }
    }

    /// Longer than this and a build is worth a second look.
    public static let slowAfter: TimeInterval = 10 * 60
    /// A request that has had no answer of any kind for this long has gone missing.
    public static let lostAfter: TimeInterval = 90

    public var phase: Phase
    /// One short line for the tile.
    public var headline: String
    /// The fuller account, for the page that opens from the tile.
    public var detail: String
    public var actions: [Action]

    /// Something went wrong, as opposed to something still going on.
    public var isProblem: Bool { phase == .failed || phase == .lost }
    /// Time is still passing usefully, so a running clock means something.
    public var isTicking: Bool { phase == .working || phase == .slow }

    public init(_ f: Facts, now: Date) {
        let elapsed = max(0, now.timeIntervalSince(f.started))
        let minutes = Int(elapsed / 60)
        let said = f.reply.map(Self.gist) ?? ""
        if f.asking {
            phase = .needsYou
            headline = "Waiting for your answer"
            detail = "Hermes asked something and can’t go on until you answer."
            actions = [.answer, .remove]
        } else if f.running, let q = f.silentFor, q > Transcript.quietAfter {
            let m = Int((q / 60).rounded())
            phase = .slow
            headline = "No activity for \(m) min"
            detail =
                "Hermes still says it is working on this, but nothing has come back from your computer for \(m) min. "
                + "It may be stuck. You can watch what it is doing, or stop and start again."
            actions = [.watch, .retry, .remove]
        } else if f.running, elapsed >= Self.slowAfter {
            phase = .slow
            headline = "Still working after \(minutes) min"
            detail =
                "This is taking longer than most boards. It may be fine: a big job or a slow model takes a while. "
                + "You can watch what it is doing, or stop and start again."
            actions = [.watch, .retry, .remove]
        } else if f.running {
            phase = .working
            headline = f.doing.flatMap { $0.isEmpty ? nil : $0 } ?? "Hermes is building this"
            detail = "Hermes is gathering the information and laying out the page. Most boards take a few minutes."
            actions = [.watch, .remove]
        } else if !f.online {
            phase = .offline
            headline = "Waiting to reach your computer"
            detail =
                "The app can’t reach Hermes right now, so it can’t tell how this board is going. "
                + "It looks again as soon as the connection is back."
            actions = [.remove]
        } else if !f.known {
            phase = .working
            headline = "Checking how it is going"
            detail = "The app has just opened and is catching up with what Hermes did meanwhile."
            actions = [.watch, .remove]
        } else if f.reply != nil, !f.checked {
            phase = .working
            headline = "Finishing up"
            detail = "Hermes has finished. Looking for the board it saved."
            actions = [.watch]
        } else if f.reply != nil {
            phase = .failed
            headline = "Finished without saving a board"
            detail =
                "Hermes stopped, and no board was saved."
                + (said.isEmpty ? "" : " It said: “\(said)”")
            actions = [.retry, .ask, .watch, .remove]
        } else if elapsed < Self.lostAfter {
            phase = .working
            headline = "Starting"
            detail = "Your request is on its way to Hermes."
            actions = [.watch, .remove]
        } else {
            phase = .lost
            headline = minutes < 2 ? "Nothing has happened yet" : "Nothing has happened for \(minutes) min"
            detail =
                "Hermes isn’t working on this and never answered. The request may not have arrived, "
                + "or the run was stopped before it could finish."
            actions = [.retry, .watch, .remove]
        }
    }

    /// The first thing Hermes said, short enough to quote.
    static func gist(_ reply: String) -> String {
        let line =
            reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("```") } ?? ""
        return HumanText.shorten(ResultText.plain(line), to: 180)
    }

    /// What to send Hermes, in the chat that already knows the task, when a build ended with nothing saved.
    /// What to ask in the build's chat after it stopped with no board. With no id the board was asked for in a
    /// chat, so its file name was Hermes's to pick.
    public static func askWhy(id: String?) -> String {
        guard let id else {
            return "The board was not saved. What went wrong? If you can fix it, build the board now and save it in "
                + "\(BoardPrompts.directory)."
        }
        return "The board was not saved. What went wrong? If you can fix it, build the board now and save it to "
            + "\(BoardPrompts.directory)/\(id).json."
    }
}
