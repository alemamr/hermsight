import Foundation

/// What each open approval asks, in plain words, as the app or its alert extension opened it. The Lock Screen card
/// opens its own locked copy; when it can't, it shows these. Kept on this phone only, a few at a time, for an hour.
public struct CardAsks: Sendable {
    nonisolated(unsafe) private let defaults: UserDefaults?
    private static let key = "cardAsks"
    public static let keeps: TimeInterval = 3600
    private static let most = 10

    public init(_ defaults: UserDefaults?) { self.defaults = defaults }

    private var all: [String: [String]] { defaults?.dictionary(forKey: Self.key) as? [String: [String]] ?? [:] }

    public func keep(_ prompt: String, _ words: String, at: Date = .now) {
        guard !prompt.isEmpty, !words.isEmpty else { return }
        var kept = all.filter { at.timeIntervalSince1970 - (Double($0.value.last ?? "") ?? 0) < Self.keeps }
        while kept.count >= Self.most, let oldest = kept.min(by: { ($0.value.last ?? "") < ($1.value.last ?? "") }) {
            kept[oldest.key] = nil
        }
        kept[prompt] = [String(words.prefix(300)), String(at.timeIntervalSince1970)]
        defaults?.set(kept, forKey: Self.key)
    }

    public func words(_ prompt: String?, now: Date = .now) -> String? {
        guard let prompt, let v = all[prompt], v.count == 2, let at = Double(v[1]),
            now.timeIntervalSince1970 - at < Self.keeps
        else { return nil }
        return v[0]
    }

    public func forget() { defaults?.removeObject(forKey: Self.key) }
}
