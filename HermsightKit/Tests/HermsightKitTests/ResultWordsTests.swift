import Foundation
import Testing

@testable import HermsightKit

/// A finished result is summed up by its outcome, never by a line that says work is still going on.
@Suite struct ResultWordsTests {
    func done(_ title: String, _ body: String) -> InboxEvent {
        InboxEvent(id: "e", kind: .done, title: title, body: body, sessionID: "s1", date: .now)
    }

    @Test func aTurnThatHandedWorkToAHelperSaysSo() {
        for body in [
            "A helper is checking.", "I've started a helper to look into it and will report back.",
            "Two helpers are working on this now. I'll let you know when they finish.",
        ] {
            let e = done("Check the three supplier sites", body)
            #expect(e.handsOff, "\(body)")
            #expect(e.displaySummary == "Handed to a helper. Its report comes as its own result.")
        }
        #expect(!done("Check the sites", "All three sites are up. Northwind was slow.").handsOff)
        #expect(!done("Hire", "The helper I used found 3 roles.").handsOff, "a past helper is part of an outcome")
    }

    @Test func whatHelpersReportedIsNamedForItsChat() {
        let e = done("[ASYNC DELEGATION BATCH COMPLETE] 1 helper finished", "All three sites are up.")
        #expect(e.isHelperReport)
        #expect(e.displayTitle == "Helpers reported back")
        #expect(!done("Check the sites", "Up.").isHelperReport)
    }
}

/// A chat that begins with a command is named for what the command does, not by the command.
@Suite struct CommandTitleTests {
    @Test func aCommandBecomesWords() {
        let t = SessionRow.clean("rm -rf ~/Downloads/old-installers")
        #expect(!t.contains("rm -rf"), "\(t)")
        #expect(t.contains("old-installers"), "\(t)")
        let two = SessionRow.clean("mkdir -p ~/Downloads/receipts && mv ~/Desktop/*.pdf ~/Downloads/receipts")
        #expect(!two.hasPrefix("mkdir"), "\(two)")
        let e = InboxEvent(id: "e", kind: .done, title: "rm -rf ~/Downloads/old-installers", body: "Done.", date: .now)
        #expect(!e.displayTitle.contains("rm -rf"), "alerts and Today use the same words")
    }

    @Test func ordinaryWordsAreLeftAlone() {
        for s in ["Check the three supplier sites", "Find a cheaper flight to Lisbon", "Make the report shorter"] {
            #expect(SessionRow.clean(s) == s)
        }
    }
}
