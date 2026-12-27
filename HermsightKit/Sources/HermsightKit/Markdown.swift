import Foundation

public enum MarkdownBlock: Hashable, Sendable {
    public struct ListItem: Hashable, Sendable { public var text: String, level: Int, marker: String, checked: Bool? }
    case heading(Int, String)
    case paragraph(String)
    case list([ListItem])
    case code(language: String, text: String)
    case quote(String)
    case table(header: [String], rows: [[String]])
    case rule
    /// A file on the computer that Hermes wants shown, from a `::preview{file="…"}` line.
    case file(path: String)
    /// A web address alone on its line. The title is empty when only the address was given.
    case link(title: String, url: URL)
}

extension MarkdownBlock {
    /// The block as it should be read aloud: the words, without the marks around them. Code is skipped.
    public var spoken: String {
        func words(_ s: String) -> String {
            s.replacingOccurrences(of: "!?\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "https?://\\S+", with: "link", options: .regularExpression)
                .replacingOccurrences(of: "[#*_`>|~]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func sentence(_ s: String) -> String {
            let w = words(s)
            guard let last = w.last else { return "" }
            return ".!?:;…".contains(last) ? w : w + "."
        }
        switch self {
        case .heading(_, let t): return sentence(t)
        case .paragraph(let t), .quote(let t): return words(t)
        case .list(let items): return items.map { sentence($0.text) }.filter { !$0.isEmpty }.joined(separator: " ")
        case .table(let header, let rows):
            return rows.map { r in
                zip(r.indices, r).compactMap { i, c -> String? in
                    let cell = words(c)
                    if cell.isEmpty { return nil }
                    let name = i < header.count ? words(header[i]) : ""
                    return i == 0 || name.isEmpty ? sentence(cell) : sentence("\(name): \(cell)")
                }
                .joined(separator: " ")
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        case .link(let title, _): return title.isEmpty ? "Link." : sentence(title)
        case .code, .rule, .file: return ""
        }
    }
}

public enum Markdown {
    public static func parse(_ source: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var para: [Substring] = []
        func flush() {
            func text(_ lines: ArraySlice<Substring>) {
                let t = lines.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { out.append(.paragraph(t)) }
            }
            let links = para.enumerated().compactMap { n, l in link(l).map { (n, $0) } }
            var from = 0
            // One or two are something to tap. More are a list of sources, which reads better as text.
            if links.count <= 2 {
                for (n, block) in links {
                    text(para[from..<n])
                    out.append(block)
                    from = n + 1
                }
            }
            text(para[from...])
            para = []
        }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if let path = directive(t) {
                flush()
                out.append(.file(path: path))
                i += 1
                continue
            }
            if let fence = fence(t) {
                flush()
                var body: [Substring] = []
                i += 1
                while i < lines.count {
                    let c = lines[i].trimmingCharacters(in: .whitespaces)
                    if c.hasPrefix(fence.mark), c.allSatisfy({ $0 == fence.mark.first }) { break }
                    body.append(lines[i])
                    i += 1
                }
                out.append(.code(language: fence.lang, text: body.joined(separator: "\n")))
                i += 1
                continue
            }
            if t.isEmpty {
                flush()
                i += 1
                continue
            }
            if let h = heading(t) {
                flush()
                out.append(h)
                i += 1
                continue
            }
            if isRule(t) {
                flush()
                out.append(.rule)
                i += 1
                continue
            }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count {
                    let c = lines[i].trimmingCharacters(in: .whitespaces)
                    guard c.hasPrefix(">") else { break }
                    q.append(c.dropFirst().trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if t.contains("|"), i + 1 < lines.count, let n = separatorColumns(lines[i + 1]) {
                let head = cells(t)
                if head.count == n {
                    flush()
                    var rows: [[String]] = []
                    i += 2
                    while i < lines.count {
                        let c = lines[i].trimmingCharacters(in: .whitespaces)
                        guard c.contains("|"), !c.isEmpty else { break }
                        var r = cells(c)
                        if r.count < n { r += Array(repeating: "", count: n - r.count) }
                        rows.append(Array(r.prefix(n)))
                        i += 1
                    }
                    out.append(.table(header: head, rows: rows))
                    continue
                }
            }
            if listItem(line) != nil {
                flush()
                var items: [MarkdownBlock.ListItem] = []
                while i < lines.count {
                    if let it = listItem(lines[i]) {
                        items.append(it)
                        i += 1
                    } else {
                        let c = lines[i].trimmingCharacters(in: .whitespaces)
                        // An indented line continues the item above it.
                        if !c.isEmpty, lines[i].first == " " || lines[i].first == "\t", !items.isEmpty, fence(c) == nil
                        {
                            items[items.count - 1].text += "\n" + c
                            i += 1
                        } else if c.isEmpty, i + 1 < lines.count, listItem(lines[i + 1]) != nil {
                            i += 1
                        } else {
                            break
                        }
                    }
                }
                out.append(.list(items))
                continue
            }
            para.append(line[...])
            i += 1
        }
        flush()
        return out
    }

    /// `::preview{file="/path/page.html"}` on a line of its own: Hermes's way of saying "show this file".
    static func directive(_ t: String) -> String? {
        guard t.hasPrefix("::"), t.hasSuffix("}"),
            let m = t.wholeMatch(of: /::(?:preview|file|open)\{(?:file|path|url)="([^"]+)"[^}]*\}/)
        else { return nil }
        return String(m.1)
    }

    /// `[Title](https://…)`, or only the address, with nothing else on the line.
    static func link(_ line: Substring) -> MarkdownBlock? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.count < 2000, t.hasSuffix(")") || t.contains("https://"),
            t.first == "[" || t.first == "<" || t.first == "h"
        else { return nil }
        var title = ""
        var address = t
        if let m = t.wholeMatch(of: /\[([^\[\]]+)\]\(<?(https:\/\/[^\s()<>]+)>?\)/) {
            title = String(m.1).replacingOccurrences(of: "[*_`~]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            address = String(m.2)
        } else if let m = t.wholeMatch(of: /<?(https:\/\/[^\s()<>\[\]*`]+)>?/) {
            address = String(m.1)
        } else {
            return nil
        }
        // The card names the site, so an address made to look like another one is left alone.
        guard let url = URL(string: address), url.scheme == "https", url.user() == nil, url.password() == nil,
            let host = url.host(), host.contains(".")
        else { return nil }
        return .link(title: title == address ? "" : String(title.prefix(120)), url: url)
    }

    static func fence(_ t: String) -> (mark: String, lang: String)? {
        for ch in ["`", "~"] where t.hasPrefix(String(repeating: ch, count: 3)) {
            let n = t.prefix(while: { String($0) == ch }).count
            let rest = t.dropFirst(n).trimmingCharacters(in: .whitespaces)
            if ch == "`", rest.contains("`") { return nil }
            return (String(repeating: ch, count: n), rest.split(separator: " ").first.map(String.init) ?? "")
        }
        return nil
    }

    static func heading(_ t: String) -> MarkdownBlock? {
        let n = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(n), t.dropFirst(n).first == " " else { return nil }
        return .heading(n, t.dropFirst(n).trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
    }

    static func isRule(_ t: String) -> Bool {
        let s = t.filter { $0 != " " }
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    static func listItem(_ line: Substring) -> MarkdownBlock.ListItem? {
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let f = t.first else { return nil }
        var marker = "•"
        var rest: Substring
        if "-*+".contains(f), t.dropFirst().first == " " {
            rest = t.dropFirst(2)
        } else {
            let digits = t.prefix(while: \.isNumber)
            guard !digits.isEmpty, digits.count < 5 else { return nil }
            let after = t.dropFirst(digits.count)
            guard let d = after.first, d == "." || d == ")", after.dropFirst().first == " " else { return nil }
            marker = digits + "."
            rest = after.dropFirst(2)
        }
        var checked: Bool?
        for (mark, v) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where rest.hasPrefix(mark) {
            checked = v
            rest = rest.dropFirst(4)
        }
        return .init(
            text: rest.trimmingCharacters(in: .whitespaces), level: min(indent / 2, 4), marker: marker, checked: checked
        )
    }

    static func separatorColumns(_ line: Substring) -> Int? {
        let c = cells(line.trimmingCharacters(in: .whitespaces))
        guard !c.isEmpty, line.contains("-"), c.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } })
        else { return nil }
        return c.count
    }

    static func cells(_ t: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var escaped = false
        var code = false
        for ch in t {
            if escaped {
                cur += ch == "|" ? "|" : "\\" + String(ch)
                escaped = false
                continue
            }
            switch ch {
            case "\\": escaped = true
            case "`":
                code.toggle()
                cur.append(ch)
            case "|" where !code:
                out.append(cur)
                cur = ""
            default: cur.append(ch)
            }
        }
        if escaped { cur += "\\" }
        out.append(cur)
        if t.hasPrefix("|"), !out.isEmpty { out.removeFirst() }
        if t.hasSuffix("|"), !out.isEmpty { out.removeLast() }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Re-parses only the unfinished end of a reply as it streams, so a long answer costs the same per update as a short one.
public struct StreamingMarkdown: Sendable {
    private var settled: [MarkdownBlock] = []
    private var settledCount = 0  // UTF-8 bytes already in `settled`
    private var prefix = ""
    public private(set) var blocks: [MarkdownBlock] = []

    public init() {}

    public mutating func update(_ text: String) {
        if !text.hasPrefix(prefix) {
            settled = []
            settledCount = 0
            prefix = ""
        }
        let tail = text.utf8.dropFirst(settledCount)
        let t = String(Substring(tail))
        if let cut = Self.safeCut(t) {
            let done = String(t[..<cut])
            settled += Markdown.parse(done)
            settledCount += done.utf8.count
            prefix += done
            blocks = settled + Markdown.parse(String(t[cut...]))
        } else {
            blocks = settled + Markdown.parse(t)
        }
    }

    /// The last blank line outside a code fence that isn't inside a list, where everything before it can no longer change.
    static func safeCut(_ t: String) -> String.Index? {
        var open: String?
        var cut: String.Index?
        var i = t.startIndex
        var previousBlank = false
        var inList = false
        while i < t.endIndex {
            let end = t[i...].firstIndex(of: "\n") ?? t.endIndex
            let line = t[i..<end]
            let s = line.trimmingCharacters(in: .whitespaces)
            if let o = open {
                if s.hasPrefix(o), s.allSatisfy({ $0 == o.first }) { open = nil }
            } else if let f = Markdown.fence(s) {
                if previousBlank { cut = i }
                open = f.mark
                inList = false
            } else if !s.isEmpty {
                let isItem = Markdown.listItem(line) != nil
                // While in a list, an unfinished last line might still turn into the next item.
                let mayGrow = inList && (isItem || line.first == " " || line.first == "\t" || end == t.endIndex)
                if previousBlank, !mayGrow { cut = i }
                inList = isItem || (inList && line.first == " ")
            }
            previousBlank = s.isEmpty && open == nil
            if end == t.endIndex { break }
            i = t.index(after: end)
        }
        return cut == t.startIndex ? nil : cut
    }
}

/// Hermes hands over a file by naming it on a line of its own.
public enum MediaTags {
    public static func paths(_ text: String) -> [String] {
        guard text.contains("MEDIA:") else { return [] }
        var seen = Set<String>()
        return text.split(whereSeparator: \.isNewline).compactMap { l -> String? in
            guard let r = l.range(of: "MEDIA:") else { return nil }
            let p = l[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " `\"'*[]()"))
            guard p.hasPrefix("/") || p.hasPrefix("~/"), !p.contains(".."), p.count < 500 else { return nil }
            return seen.insert(p).inserted ? p : nil
        }
    }

    /// The same text without those lines.
    public static func without(_ text: String) -> String {
        guard text.contains("MEDIA:") else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { paths(String($0)).isEmpty }
            .joined(separator: "\n")
    }
}
