import Foundation
import Testing

@testable import HermsightKit

/// A board being built always says where it stands and always offers a way on. Nothing spins without end.
@Suite struct BoardBuildTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ minutes: Double, _ f: BoardBuild.Facts) -> BoardBuild {
        BoardBuild(f, now: start.addingTimeInterval(minutes * 60))
    }

    @Test func whileHermesWorksItSaysWhatItIsDoing() {
        let b = at(2, .init(started: start, running: true, doing: "Searching the web"))
        #expect(b.phase == .working)
        #expect(b.headline == "Searching the web")
        #expect(b.actions.first == .watch)
        #expect(b.actions.contains(.remove), "there is always a way to stop waiting")
        #expect(b.isTicking && !b.isProblem)
        #expect(at(2, .init(started: start, running: true)).headline == "Hermes is building this")
    }

    @Test func aQuestionFromHermesComesBeforeEverythingElse() {
        let b = at(3, .init(started: start, running: true, asking: true, doing: "Waiting for you"))
        #expect(b.phase == .needsYou)
        #expect(b.headline == "Waiting for your answer")
        #expect(b.actions.first == .answer)
    }

    @Test func aBuildThatHasGoneSilentIsNeverCalledWorking() {
        let b = at(4, .init(started: start, running: true, doing: "Thinking", silentFor: 3 * 60))
        #expect(b.phase == .slow)
        #expect(b.headline == "No activity for 3 min")
        #expect(b.detail.contains("nothing has come back"))
        #expect(b.actions.first == .watch && b.actions.contains(.retry))
        #expect(at(4, .init(started: start, running: true, doing: "Thinking", silentFor: 30)).headline == "Thinking")
        #expect(
            at(4, .init(started: start, running: true, asking: true, silentFor: 600)).phase == .needsYou,
            "waiting on a person is not being stuck")
    }

    @Test func aLongBuildSaysSoAndOffersAFreshStart() {
        let b = at(12, .init(started: start, running: true, doing: "Reading a page"))
        #expect(b.phase == .slow)
        #expect(b.headline == "Still working after 12 min")
        #expect(b.actions == [.watch, .retry, .remove])
    }

    @Test func finishedWithNothingSavedIsAFailureWithItsReason() {
        let said =
            "## Result\n\nI could not reach the job site, so I did not save a board. The site asked for a sign-in."
        let waiting = at(1, .init(started: start, reply: said))
        #expect(waiting.phase == .working, "not called a failure until the folder has been looked at")
        #expect(waiting.headline == "Finishing up")
        let b = at(1, .init(started: start, reply: said, checked: true))
        #expect(b.phase == .failed)
        #expect(b.headline == "Finished without saving a board")
        #expect(b.detail.contains("I could not reach the job site"))
        #expect(!b.detail.contains("##"), "the reason is quoted as words, not as markup")
        #expect(b.actions == [.retry, .ask, .watch, .remove])
        #expect(b.isProblem && !b.isTicking)
    }

    @Test func aRequestThatWasNeverAnsweredIsNotLeftSpinning() {
        #expect(at(0.5, .init(started: start)).phase == .working)
        #expect(at(0.5, .init(started: start)).headline == "Starting")
        let b = at(7, .init(started: start))
        #expect(b.phase == .lost)
        #expect(b.headline == "Nothing has happened for 7 min")
        #expect(b.actions.first == .retry)
    }

    @Test func withTheComputerOutOfReachItSaysThatInstead() {
        let b = at(7, .init(started: start, online: false))
        #expect(b.phase == .offline)
        #expect(b.headline == "Waiting to reach your computer")
        #expect(!b.isProblem, "being out of reach is not the board's failure")
        // A run that is known to be going is still shown as going.
        #expect(at(2, .init(started: start, running: true, online: false)).phase == .working)
    }

    @Test func justAfterTheAppOpensItChecksBeforeItJudges() {
        let b = at(30, .init(started: start, known: false))
        #expect(b.phase == .working)
        #expect(b.headline == "Checking how it is going")
        #expect(at(30, .init(started: start, online: false, known: false)).phase == .offline)
    }

    @Test func everyStateReadsAsWrittenForAPersonAndOffersSomething() {
        let all: [BoardBuild.Facts] = [
            .init(started: start), .init(started: start, running: true), .init(started: start, asking: true),
            .init(started: start, reply: "Done."), .init(started: start, reply: "Done.", checked: true),
            .init(started: start, online: false), .init(started: start, known: false),
        ]
        for f in all {
            for m in [0.2, 3, 15, 600] {
                let b = at(m, f)
                #expect(!b.actions.isEmpty)
                #expect(HumanText.problems(in: b.headline).isEmpty, "\(b.headline)")
                #expect(HumanText.problems(in: b.detail).isEmpty, "\(b.detail)")
            }
        }
    }

    @Test func askingWhyNamesTheFileToSave() {
        #expect(BoardBuild.askWhy(id: "job-search").hasSuffix("~/.hermes/hermsight/boards/job-search.json."))
    }
}
