import Foundation
import Testing

@testable import HermsightKit

struct ProblemReportTests {
    private let details = ProblemReport.Details(
        app: "1.0 (1)", system: "26.0", device: "iPhone18,2", hermes: "0.9", connection: "Connected", alerts: "Apple")

    @Test func saysWhatThePersonWroteAndNothingElse() {
        let r = ProblemReport(kind: .bug, text: "  It froze\nafter I tapped Send \n")
        #expect(r.subject == "Something’s wrong: It froze")
        #expect(r.body == "It froze\nafter I tapped Send")
    }

    @Test func detailsAndQuoteOnlyWhenIncluded() {
        let r = ProblemReport(kind: .reply, text: "Wrong", quote: "one\ntwo", details: details)
        #expect(r.body.contains("> one\n> two"))
        #expect(r.body.contains("Device: iPhone18,2"))
        #expect(!ProblemReport(kind: .reply, text: "Wrong").body.contains("Device"))
    }

    @Test func blankIsNotReady() {
        #expect(!ProblemReport(kind: .idea, text: " \n\t").isReady)
        #expect(ProblemReport(kind: .idea, text: "x").isReady)
        #expect(ProblemReport(kind: .idea).subject == "An idea")
    }

    @Test(arguments: ["a+b & c = d? #1 100%", "line\none", "naïve 👩‍👩‍👧 日本語", "\" <script> '"])
    func survivesTheTripThroughAnAddress(_ text: String) throws {
        let r = ProblemReport(kind: .bug, text: text)
        for u in [r.issue(on: "someone/hermsight"), r.email(to: "help@example.com")] {
            let url = try #require(u)
            let c = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(c.queryItems?.first { $0.name == "body" }?.value == text)
            #expect(!(c.percentEncodedQuery ?? "").contains("+"))
        }
    }

    @Test func longReportsStayShortEnoughToOpen() throws {
        let r = ProblemReport(kind: .bug, text: String(repeating: "é ", count: 20_000), details: details)
        #expect(try #require(r.issue(on: "a/b")).absoluteString.count < 6_200)
        #expect(try #require(r.email(to: "a@b.c")).absoluteString.count < 12_200)
    }

    @Test func needsSomewhereToGo() {
        #expect(ProblemReport(kind: .bug, text: "x").issue(on: "") == nil)
        #expect(ProblemReport(kind: .bug, text: "x").email(to: "") == nil)
    }
}
