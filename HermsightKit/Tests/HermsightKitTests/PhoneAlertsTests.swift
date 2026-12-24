import Foundation
import Testing

@testable import HermsightKit

/// On 2026-12-22 five alerts landed at once: one result and four routine board updates the computer had kept silent.
/// The phone had posted them itself after iOS woke it.
struct PhoneAlertsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func event(
        _ id: String, _ kind: InboxEvent.Kind = .done, chat: String? = nil, ago: Double = 60, silent: Bool = false
    )
        -> InboxEvent
    {
        var e = InboxEvent(id: id, kind: kind, title: "Title \(id)", body: "", sessionID: chat, date: now - ago)
        e.silent = silent
        return e
    }

    @Test func thePhoneAddsNothingWhileTheComputerSends() {
        let all = [event("a"), event("b", .cron, silent: true), event("c", .cron, silent: true), event("d", .approval)]
        #expect(PhoneAlerts.afterALook(unread: all, known: [], told: [:], computerSends: true, now: now) == nil)
    }

    @Test func withoutThePluginSeveralResultsMakeOneAlert() {
        let all = [event("a", chat: "1"), event("b", chat: "2", ago: 90), event("c", ago: 100), event("d", ago: 110)]
        guard
            case .several(let e) = PhoneAlerts.afterALook(
                unread: all, known: [], told: [:], computerSends: false, now: now)
        else { return #expect(Bool(false), "several") }
        #expect(e.map(\.id) == ["a", "b", "c", "d"])
        let words = PhoneAlerts.words(for: e)
        #expect(words.title == "4 new results")
        #expect(words.body == "Title a, Title b, Title c and 1 more")
    }

    @Test func nothingIsSaidTwiceOrTooLate() {
        func look(_ e: [InboxEvent], known: Set<String> = [], told: [String: Date] = [:]) -> PhoneAlerts.Alert? {
            PhoneAlerts.afterALook(unread: e, known: known, told: told, computerSends: false, now: now)
        }
        #expect(look([event("a")], known: ["a"]) == nil)
        #expect(look([event("a")], told: ["a": now]) == nil)
        #expect(look([event("s-1-2", chat: "1")], told: ["1": now - 65]) == nil, "the live connection said it already")
        #expect(look([event("s-1-3", chat: "1")], told: ["1": now - 4000]) != nil, "a later turn in that chat")
        #expect(look([event("a", .approval, ago: 3600)]) == nil, "Hermes stopped waiting long ago")
        #expect(look([event("a", .cron, silent: true)]) == nil, "a routine check")
        #expect(look([event("a", ago: 20 * 3600)]) == nil, "yesterday's news")
        #expect(look([event("new", chat: "1"), event("old", chat: "1", ago: 300)]) == .one(event("new", chat: "1")))
    }
}
