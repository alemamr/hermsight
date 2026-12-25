import Foundation
import Testing

@testable import HermsightKit

@Suite struct MadeFileTests {
    private func file(_ path: String, _ title: String = "", at: Double = 0) -> MadeFile? {
        MadeFile(.object(["path": .string(path), "kind": "page", "title": .string(title), "at": .number(at)]))
    }

    @Test func itHasANameAPersonWouldUse() {
        #expect(file("/home/sam/games/rep-run/index.html")?.title == "Rep run")
        #expect(file("/home/sam/q3_report.pdf")?.title == "Q3 report")
        #expect(file("C:\\Users\\sam\\star-map\\index.html")?.title.isEmpty == false)
        #expect(file("/home/sam/a.html", " My page ")?.title == "My page")
    }

    @Test func whatItCannotReadIsLeftOut() {
        #expect(MadeFile(.object(["path": "/a.html", "kind": "hologram"])) == nil)
        #expect(MadeFile(.object(["kind": "page"])) == nil)
    }

    @Test func byDay() throws {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let all = [-60.0, -200_000, -5_000_000].compactMap { file("/home/sam/\($0).html", at: 1_800_000_000 + $0) }
        let g = MadeFile.grouped(all.reversed(), now: now, calendar: c)
        #expect(g.map(\.title) == ["Today", "This week", "Earlier"])
        #expect(g.allSatisfy { $0.files.count == 1 })
    }
}
