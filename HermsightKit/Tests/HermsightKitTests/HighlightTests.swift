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
