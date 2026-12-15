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
