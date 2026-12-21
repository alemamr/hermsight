import Foundation
import Testing

@testable import HermsightKit

struct CardTapsTests {
    /// The owner's tap on 202612210704: "Allowing…", then an update sent before the answer arrived, still asking,
    /// then the computer's "allowed". The buttons must never come back.
    @Test func aStaleAskAfterTheTapNeverBringsTheButtonsBack() {
        let d = UserDefaults(suiteName: "card-taps-\(UUID().uuidString)")!
        let taps = CardTaps(d)
        let now = Date(timeIntervalSince1970: 1_000_000)
        // The intent: kept first, then the card updated locally.
        taps.hold("p1", allow: true, at: now)
        var seen = [CardPhase.of(answered: nil, prompt: "p1", answering: "allow", held: taps.held("p1", now: now))]
        // The stale push: still asking, no "answering" (the push replaced the local state).
        let later = now.addingTimeInterval(1)
        seen.append(CardPhase.of(answered: nil, prompt: "p1", answering: nil, held: taps.held("p1", now: later)))
        // The computer's update once the answer was applied.
        seen.append(CardPhase.of(answered: "allowed", prompt: nil, answering: nil, held: taps.held("p1", now: later)))
        #expect(seen == [.sending(allow: true), .sending(allow: true), .answered(allow: true)])
        #expect(!seen.contains(.buttons))
    }

    @Test func aFailedSendBringsTheButtonsBack() {
        let taps = CardTaps(UserDefaults(suiteName: "card-taps-\(UUID().uuidString)")!)
        taps.hold("p2", allow: false)
        taps.release("p2")
        #expect(CardPhase.of(answered: nil, prompt: "p2", answering: nil, held: taps.held("p2")) == .buttons)
    }

    @Test func aTapIsForgottenOnceNoUpdateCanStillBeOnItsWay() {
        let taps = CardTaps(UserDefaults(suiteName: "card-taps-\(UUID().uuidString)")!)
        let then = Date(timeIntervalSince1970: 2_000_000)
        taps.hold("p3", allow: true, at: then)
        #expect(taps.held("p3", now: then.addingTimeInterval(CardTaps.holds + 1)) == nil)
        #expect(taps.held("other", now: then) == nil)
    }

    /// Hermes stops waiting at a set time. From then on the card says so by itself, whether or not an update came.
    @Test func afterTheDeadlineThereIsNothingLeftToTap() {
        let end = Date(timeIntervalSince1970: 3_000_000)
        func phase(_ answered: String?, _ prompt: String?, held: Bool?, _ after: TimeInterval) -> CardPhase {
            .of(
                answered: answered, prompt: prompt, answering: nil, held: held, until: end.timeIntervalSince1970,
                now: end.addingTimeInterval(after))
        }
        #expect(phase(nil, "p4", held: nil, -1) == .buttons)
        #expect(phase(nil, "p4", held: nil, 0) == .expired)
        #expect(phase(nil, "p4", held: true, 1) == .sending(allow: true), "sent in time: the computer has the say")
        #expect(phase("expired", nil, held: true, 1) == .expired)
    }
}
