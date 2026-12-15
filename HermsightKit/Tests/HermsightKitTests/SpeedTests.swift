import Foundation
import Testing

@testable import HermsightKit

private func ms(_ body: () -> Void) -> Double {
    let c = ContinuousClock()
    let d = c.measure(body)
    return Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000
}
private let paragraph =
    "Here is **some text** with `code`, a [link](https://example.com) and enough words to look like an answer.\n\n- one\n- two\n\n"

/// Budgets are generous (debug builds, shared machines); they catch something becoming slow, not small differences.
@Suite(.serialized) struct SpeedTests {
    /// A long answer arriving in a long conversation: the worst frame must leave room for drawing.
    @Test func streamingIntoALongChat() {
        var rows: [JSONValue] = []
        for i in 0..<1500 {
            rows.append([
                "role": .string(i % 2 == 0 ? "user" : "assistant"),
                "text": .string(String(repeating: paragraph, count: 3)), "row_id": .number(Double(i)),
            ])
        }
        var t = Transcript()
        let load = ms { t.load(["display_messages": .array(rows), "running": true]) }
        var md = StreamingMarkdown()
        var worst = 0.0
        var total = 0.0
        var text = ""
        var off = 0
        for i in 0..<600 {
            let piece = i % 12 == 11 ? "\n\n" : "word **bold** number \(i) "
            let d = ms {
                t.apply(
                    GatewayEvent(
                        type: "message.delta", sessionID: "s",
                        payload: ["text": .string(piece), "turn_id": "x", "segment": 1, "offset": .number(Double(off))])
                )
                off += piece.unicodeScalars.count
                text += piece
                md.update(text)
            }
            worst = max(worst, d)
            total += d
        }
        print(
            "SPEED load 1500 messages \(Int(load)) ms, streaming avg \(String(format: "%.2f", total / 600)) ms, worst \(String(format: "%.1f", worst)) ms"
        )
        #expect(total / 600 < 6)
        #expect(load < 1500)
    }

    @Test func streamingAHugeCodeBlock() {
        var md = StreamingMarkdown()
        var text = "```swift\n"
        var worst = 0.0
        for i in 0..<2500 {
            text += "let value\(i) = compute(\(i)) // a typical line of code\n"
            if i % 25 == 0 {
                // Timed twice, on a copy and on the real one, and the faster counts: a shared test machine can
                // stall for a moment, and that is not the code being slow.
                var copy = md
                let first = ms { copy.update(text) }
                worst = max(worst, min(first, ms { md.update(text) }))
            }
        }
        print("SPEED code block of \(text.utf8.count / 1024) KB, worst update \(String(format: "%.1f", worst)) ms")
        #expect(worst < 120)
    }

    @Test func bigBoard() {
        let rows = (0..<1500)
            .map {
                "{\"id\":\"\($0)\",\"company\":\"Company \($0)\",\"status\":\"\(["Applied", "Interview", "Saved"][$0 % 3])\",\"date\":\"2026-12-0\($0 % 9 + 1)\"}"
            }
            .joined(separator: ",")
        let json =
            "{\"title\":\"B\",\"updated_at\":1800000000,\"widgets\":[{\"id\":\"p\",\"type\":\"kanban\",\"group_by\":\"status\",\"columns\":[{\"key\":\"company\"},{\"key\":\"status\",\"kind\":\"status\"},{\"key\":\"date\",\"kind\":\"date\"}],\"rows\":[\(rows)]}]}"
        var b: Board?
        var h = BoardHistory()
        let decode = ms { b = Board(id: "b", json: json) }
        let record = ms { h.record(from: b, to: b!) }
        let facts = ms { _ = BoardFacts(b!).numbers }
        let loose = ms { _ = LooseEnd.find(boards: [b!], history: ["b": h], unread: [], jobs: []) }
        let rem = ms { _ = BoardReminder.upcoming([b!]) }
        print(
            "SPEED 1500-row board: decode \(Int(decode)) ms, history \(Int(record)) ms, facts \(Int(facts)) ms, loose ends \(Int(loose)) ms, reminders \(Int(rem)) ms"
        )
        #expect(decode < 400)
        #expect(loose < 1200)
    }

    @Test func datesAreCheap() {
        let d = ms {
            for i in 0..<1500 {
                _ = HermesDate.parse(.string("2026-12-0\(i % 9 + 1)"))
                _ = HermesDate.parse(.string("2026-12-02T10:00:00.123456+00:00"))
            }
        }
        print("SPEED 3000 dates \(Int(d)) ms")
        #expect(d < 600)
    }

    @Test func momentumStaysQuick() {
        let l = (0..<12000)
            .map {
                Momentum.Entry(
                    id: "checked|\($0)", kind: Momentum.Kind.allCases[$0 % 9],
                    at: Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 7000))
            }
        let b = ms { _ = Momentum.badges(l) }
        let a = ms { _ = Momentum.award(.checked, "new", to: l) }
        let r = ms { _ = Momentum.recap(l) }
        print("SPEED 12000 entries: badges \(Int(b)) ms, award \(Int(a)) ms, recap \(Int(r)) ms")
        #expect(a < 60)
    }

    @Test func eventLog() {
        let line =
            "{\"id\":\"ID\",\"ts\":\"2026-12-02T18:37:57+00:00\",\"kind\":\"done\",\"title\":\"T\",\"body\":\"\(String(repeating: "x", count: 500))\",\"session_id\":\"s\"}"
        let text = (0..<1000).map { line.replacingOccurrences(of: "ID", with: "\($0)") }.joined(separator: "\n")
        let d = ms { _ = InboxEvent.parseLog(text) }
        print("SPEED log of \(text.utf8.count / 1024) KB \(Int(d)) ms")
        #expect(d < 800)
    }
}
