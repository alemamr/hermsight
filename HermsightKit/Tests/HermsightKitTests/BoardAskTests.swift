import Testing

@testable import HermsightKit

/// A board asked for in a chat gets a tile on the Boards screen while Hermes makes it, the same as one started
/// from there. Only a real request for a board counts.
@Suite struct BoardAskTests {
    @Test func plainRequestsForABoardAreNoticed() {
        for t in [
            "Make me a board for my reading list",
            "can you create a dashboard that tracks my job applications?",
            "Set up a board for the kitchen renovation",
            "Turn my price checks into a dashboard",
            "I want a board with my sleep and steps",
            "build a dashboard of my spending this month",
        ] {
            #expect(BoardPrompts.asksForBoard(t), "\(t)")
        }
    }

    @Test func otherBoardsAndPassingMentionsAreNot() {
        for t in [
            "Prepare notes for the board meeting on Friday",
            "Add the new board member to the contacts list",
            "Find a board game for six players",
            "Order a new keyboard",
            "Write the onboarding email",
            "What's on my job board today?",
            "Update my job hunt board",
            "Make a list of the boards I have",
        ] {
            #expect(!BoardPrompts.asksForBoard(t), "\(t)")
        }
    }

    @Test func theAppsOwnBoardRequestsAreLeftToTheBoardsScreen() {
        let own = BoardPrompts.create(id: "reading", title: "Reading", about: "Books", template: nil)
        #expect(!BoardPrompts.asksForBoard(own), "a build started from Boards already has its tile")
        #expect(!BoardPrompts.asksForBoard(BoardBuild.askWhy(id: "reading")))
        #expect(!BoardPrompts.asksForBoard(BoardBuild.askWhy(id: nil)))
    }

    @Test func aChatTheAppStartedForABoardIsNamedForTheBoard() {
        let own = BoardPrompts.create(id: "habits", title: "Habits and health", about: "Sleep", template: nil)
        #expect(SessionRow.clean(own) == "Dashboard: Habits and health", "not the instructions the app sent")
        #expect(SessionRow.clean("Create a dashboard for my team") == "Create a dashboard for my team")
    }
}
