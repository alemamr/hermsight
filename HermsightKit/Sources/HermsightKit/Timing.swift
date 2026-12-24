import Foundation

/// How long things took, in words short enough for the end of a row.
public enum Timing {
    /// "15ms", "1.2s", "48s", "3m 25s", "2h 5m".
    public static func short(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, seconds) : 0
        if s < 0.9995 { return "\(Int((s * 1000).rounded()))ms" }
        if s < 9.95 {
            let tenths = Int((s * 10).rounded())
            return tenths % 10 == 0 ? "\(tenths / 10)s" : "\(tenths / 10).\(tenths % 10)s"
        }
        let n = Int(min(s, 8_640_000).rounded())
        return n < 60 ? "\(n)s" : n < 3600 ? "\(n / 60)m \(n % 60)s" : "\(n / 3600)h \(n % 3600 / 60)m"
    }

    /// How long each finished turn took, from the message that started it to the last thing Hermes did, under the id
    /// of the reply that ended it. A turn still running has no entry, and neither has one without times.
    public static func worked(_ items: [ChatItem], running: Bool) -> [String: Double] {
        var out: [String: Double] = [:]
        var start: Date?
        var end: Date?
        var reply: String?
        func close() {
            if let start, let end, let reply {
                let took = end.timeIntervalSince(start)
                if took >= 1, took < 86_400 { out[reply] = took }
            }
        }
        for i in items {
            if case .user = i.content {
                close()
                start = i.date
                end = nil
                reply = nil
                continue
            }
            if let d = i.date, let s = start, d >= s { end = max(end ?? d, d) }
            if case .assistant = i.content { reply = i.id }
        }
        if !running { close() }
        return out
    }

    /// The steps and thoughts since the last message from the person: the turn they are watching or just watched.
    public static func latestWork(_ items: [ChatItem]) -> Set<String> {
        var out: Set<String> = []
        for i in items.reversed() {
            switch i.content {
            case .user: return out
            case .tool, .thought: out.insert(i.id)
            default: break
            }
        }
        return out
    }
}

/// Where a chat's list is, worked out from its measurements.
public enum ChatScroll {
    /// The list is showing the empty stretch below its last row. `top` is how far it has moved down from its start,
    /// `room` how much of it shows, `content` how tall everything in it is. A chat shorter than the screen is never past.
    public static func isPast(top: Double, room: Double, content: Double) -> Bool {
        top > 2 && top + room > content + 2
    }

    /// How many of a chat's latest items to lay out. Every one of them is measured, so the list always knows its real
    /// height and where its end is; a list that guesses can open on an empty stretch. What keeps that quick is a
    /// limit on how much there is to measure, counted in characters, so a chat of short messages shows many of them
    /// and a chat of very long answers shows fewer.
    public static func shown(weights: [Int], budget: Int, least: Int = 12, most: Int = 120) -> Int {
        var sum = 0
        var n = 0
        for w in weights.reversed() {
            if n >= most { break }
            if n >= least, sum + w > budget { break }
            sum += w
            n += 1
        }
        return n
    }
}

extension ChatItem {
    /// Roughly how much there is to draw. Steps fold into a line, so they count for little.
    public var weight: Int {
        switch content {
        case .user(let t, let a, _): t.count + a.count * 40 + 40
        case .assistant(let t, _): t.count + 80
        case .command(let c, let o): c.count + (o?.count ?? 0) + 40
        case .aside(_, let t, _): t.count + 80
        case .notice(let t, _): t.count + 40
        case .tool, .thought: 30
        case .decision: 60
        }
    }
}

extension Timing {
    /// For each turn's last reply, the steps in that turn that failed and weren't done again successfully. A reply
    /// that says "Done" over a failed step is then followed by what didn't work.
    public static func failures(_ items: [ChatItem]) -> [String: [WorkKind]] {
        var out: [String: [WorkKind]] = [:]
        var failed: [String: WorkKind] = [:]
        var order: [String] = []
        var reply: String?
        func close() {
            if let r = reply, !order.isEmpty { out[r] = order.compactMap { failed[$0] } }
            failed = [:]
            order = []
            reply = nil
        }
        for i in items {
            switch i.content {
            case .user: close()
            case .tool(let t) where t.state == .failed:
                if failed[t.name] == nil { order.append(t.name) }
                failed[t.name] = WorkKind(tool: t.name)
            case .tool(let t) where t.state == .done:
                failed[t.name] = nil
                order.removeAll { $0 == t.name }
            case .assistant(let text, false) where !text.isEmpty: reply = i.id
            default: break
            }
        }
        close()
        return out
    }

    public static func failureLine(_ kinds: [WorkKind]) -> String {
        guard !kinds.isEmpty else { return "" }
        let what = kinds.map(\.didntWork)
        let list = what.count == 1 ? what[0] : what.dropLast().joined(separator: ", ") + ", and " + what.last!
        return "\(kinds.count) step\(kinds.count == 1 ? "" : "s") didn’t work: \(list)."
    }
}

extension WorkKind {
    /// What a failed step of this kind means for the person.
    public var didntWork: String {
        switch self {
        case .terminal: "a command didn’t finish"
        case .browser: "a step in the browser didn’t finish"
        case .search: "a search didn’t finish"
        case .page: "a page couldn’t be read"
        case .read: "a file couldn’t be read"
        case .edit: "a file wasn’t changed"
        case .code: "some code didn’t run"
        case .helper: "a helper didn’t start"
        case .memory: "memory wasn’t checked"
        case .skill: "a skill didn’t run"
        case .image: "an image wasn’t made"
        case .look: "an image couldn’t be looked at"
        case .computer: "a step on the computer didn’t finish"
        case .ask: "a question didn’t reach you"
        case .schedule: "the automation wasn’t changed"
        case .message: "a message wasn’t sent"
        case .plan: "the plan wasn’t updated"
        case .voice: "audio wasn’t made"
        case .connect: "a connected app didn’t answer"
        case .phone: "your phone’s app didn’t answer"
        case .other: "a step didn’t finish"
        }
    }
}
