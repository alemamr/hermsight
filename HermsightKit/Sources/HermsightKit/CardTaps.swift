import Foundation

/// Answers given by a tap on a Lock Screen card, kept in the App Group so the card can tell, whatever update reaches
/// it, that this request was already answered. An update sent before the answer arrived can land after the tap;
/// it must never bring the buttons back.
public struct CardTaps: Sendable {
    nonisolated(unsafe) private let defaults: UserDefaults?
    private static let key = "cardTaps"
    /// Long enough for any update still on its way; after that the card goes by what the computer says.
    public static let holds: TimeInterval = 120

    public init(_ defaults: UserDefaults?) { self.defaults = defaults }

    public func hold(_ prompt: String, allow: Bool, at: Date = .now) {
        var all = defaults?.dictionary(forKey: Self.key) as? [String: [Double]] ?? [:]
        all = all.filter { at.timeIntervalSince1970 - ($0.value.last ?? 0) < Self.holds }
        all[prompt] = [allow ? 1 : 0, at.timeIntervalSince1970]
        defaults?.set(all, forKey: Self.key)
    }

    public func release(_ prompt: String) {
        var all = defaults?.dictionary(forKey: Self.key) as? [String: [Double]] ?? [:]
        all[prompt] = nil
        defaults?.set(all, forKey: Self.key)
    }

    /// Whether this request was answered by a tap here, and how: true for Allow.
    public func held(_ prompt: String?, now: Date = .now) -> Bool? {
        guard let prompt, let v = (defaults?.dictionary(forKey: Self.key) as? [String: [Double]])?[prompt],
            v.count == 2, now.timeIntervalSince1970 - v[1] < Self.holds
        else { return nil }
        return v[0] == 1
    }
}

/// What the card's answer area shows.
public enum CardPhase: Equatable, Sendable {
    case nothing, buttons, sending(allow: Bool), answered(allow: Bool), expired

    /// From the card's state and the taps kept here. A tap here wins over any update that still asks. `until` is
    /// when Hermes stops waiting: past it an untapped request has run out, whether or not an update said so.
    public static func of(
        answered: String?, prompt: String?, answering: String?, held: Bool?, until: Double? = nil, now: Date = .now
    ) -> CardPhase {
        if answered == "expired" { return .expired }
        if let answered { return .answered(allow: answered == "allowed") }
        guard prompt != nil else { return .nothing }
        if let answering { return .sending(allow: answering == "allow") }
        if let held { return .sending(allow: held) }
        if let until, now.timeIntervalSince1970 >= until { return .expired }
        return .buttons
    }
}
