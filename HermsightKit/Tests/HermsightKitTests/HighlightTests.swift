import Foundation
import Testing

@testable import HermsightKit

private func marks(_ code: String, _ language: String) -> [String] {
    Highlight.spans(code, language: language).map { "\($0.tint):\(code[$0.range])" }
}

@Suite struct HighlightTests {
    @Test func swiftCode() {
        let got = marks("let n = 42 // count\nfunc go(_ s: String) -> Bool { \"a\\\"b\" }", "swift")
        #expect(
            got == [
                "keyword:let", "number:42", "comment:// count", "keyword:func", "type:String", "type:Bool",
                "string:\"a\\\"b\"",
            ])
    }

    @Test func pythonCode() {
        let got = marks("def f(x):\n    \"\"\"two\n    lines\"\"\"\n    return None  # done", "python")
        #expect(got == ["keyword:def", "string:\"\"\"two\n    lines\"\"\"", "keyword:return", "keyword:None", "comment:# done"])
    }

    @Test func aStrayQuoteEndsWithItsLine() {
        let got = marks("echo \"open\nexit 1", "bash")
        #expect(got == ["string:\"open", "keyword:exit", "number:1"])
    }

    @Test func sqlIgnoresCase() {
        #expect(marks("SELECT id FROM t -- all", "sql") == ["keyword:SELECT", "keyword:FROM", "comment:-- all"])
    }

    @Test func diffLines() {
        let got = marks("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff")
        #expect(got == ["comment:--- a/x", "comment:+++ b/x", "section:@@ -1 +1 @@", "removed:-old", "added:+new"])
    }

    @Test func unknownAndHugeStayPlain() {
        #expect(marks("let x = 1", "klingon").isEmpty)
        #expect(marks("let x = 1", "").isEmpty)
        #expect(Highlight.spans(String(repeating: "let x = 1\n", count: 4000), language: "swift").isEmpty)
    }

    /// Whatever arrives, the spans stay inside the text, in order, and never overlap.
    @Test func neverBreaksOnOddText() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["\"", "'", "`", "/*", "*/", "//", "#", "\\", "\n", "let", "é", "👩‍💻", "0x1F", " ", "\"\"\"", "@@", "+", "-"]
        for language in ["swift", "python", "js", "json", "sql", "bash", "diff", "rust", "go", "yaml"] {
            for _ in 0..<200 {
                let code = (0..<Int.random(in: 0...30, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
                var last = code.startIndex
                for s in Highlight.spans(code, language: language) {
                    #expect(s.range.lowerBound >= last && s.range.upperBound <= code.endIndex && !s.range.isEmpty)
                    last = s.range.upperBound
                }
            }
        }
    }

    @Test func whichFilesTheSystemViewerMayOpen() {
        #expect(FileKind.of("Chart.PNG") == .image)
        #expect(FileKind.of("report.pdf") == .text)
        #expect(FileKind.mayPreview("report.pdf") && FileKind.mayPreview("sheet.xlsx"))
        #expect(!FileKind.mayPreview("page.html") && !FileKind.mayPreview("logo.SVG"))
        #expect(FileKind.safeName("/tmp/a/Q3 report.pdf") == "Q3 report.pdf")
        #expect(FileKind.safeName("..") == "file" && FileKind.safeName("") == "file")
        #expect(!FileKind.safeName("a:b\nc.txt").contains(where: { $0 == ":" || $0.isNewline }))
    }
}

@Suite struct TimingTests {
    @Test func shortTimes() {
        #expect(Timing.short(0.015) == "15ms" && Timing.short(0.088) == "88ms" && Timing.short(0) == "0ms")
        #expect(Timing.short(0.9996) == "1s" && Timing.short(1.24) == "1.2s" && Timing.short(2.0) == "2s")
        #expect(Timing.short(9.96) == "10s" && Timing.short(48.4) == "48s")
        #expect(Timing.short(205) == "3m 25s" && Timing.short(7500) == "2h 5m")
        #expect(Timing.short(-3) == "0ms" && Timing.short(.nan) == "0ms" && Timing.short(.infinity) == "0ms")
    }

    private func item(_ id: String, _ c: ChatItem.Content, _ at: Double?) -> ChatItem {
        ChatItem(id: id, content: c, date: at.map { Date(timeIntervalSince1970: 1_000_000 + $0) })
    }

    @Test func howLongEachTurnTook() {
        let tool = ChatItem.Content.tool(ToolRun(name: "read_file", detail: "a.py"))
        let items = [
            item("u1", .user(text: "go", attachments: [], delivery: .sent), 0),
            item("k1", .thought("hm", streaming: false), 2),
            item("t1", tool, 5),
            item("a1", .assistant(text: "First I looked.", streaming: false), 60),
            item("t2", tool, 100),
            item("a2", .assistant(text: "Done.", streaming: false), 205),
            item("u2", .user(text: "more", attachments: [], delivery: .sent), 300),
            item("t3", tool, 310),
            item("a3", .assistant(text: "Still going", streaming: true), 320),
        ]
        // The reply that ended the first turn carries its whole length; the running turn has none yet.
        #expect(Timing.worked(items, running: true) == ["a2": 205])
        #expect(Timing.worked(items, running: false) == ["a2": 205, "a3": 20])
        #expect(Timing.latestWork(items) == ["t3"])
        #expect(Timing.latestWork(Array(items.prefix(6))) == ["k1", "t1", "t2"])
    }

    @Test func turnsWithoutTimesSayNothing() {
        let items = [
            item("u1", .user(text: "go", attachments: [], delivery: .sent), nil),
            item("a1", .assistant(text: "ok", streaming: false), 9),
            item("u2", .user(text: "go", attachments: [], delivery: .sent), 20),
            item("a2", .assistant(text: "ok", streaming: false), 20.2),
            item("u3", .user(text: "go", attachments: [], delivery: .sent), 30),
            item("a3", .assistant(text: "ok", streaming: false), 10),
        ]
        #expect(Timing.worked(items, running: false).isEmpty)
        #expect(Timing.worked([], running: false).isEmpty && Timing.latestWork([]).isEmpty)
    }
}
