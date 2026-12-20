import Foundation

/// Reads what a job reported, in the form jobs actually write it. Most reports are laid out for a chat app: a line
/// that starts with a symbol is a heading, "•" starts an item, and "Status: all good" is a labelled line. Shown as
/// they stand, they run together into one paragraph, and a preview is whatever happened to come first.
public struct ResultText: Sendable, Hashable {
    public struct Section: Sendable, Hashable {
        public var title: String
        public var items: [String]
    }

    /// The same report as markdown, which the app already knows how to lay out.
    public let markdown: String
    public let sections: [Section]
    /// One or two lines that say what is in it.
    public let summary: String
    /// What the report calls itself: its opening heading, or a first line that is a sentence by itself. Empty when
    /// it opens with nothing of the kind. A better title for a row than the name of the job that wrote it.
    public let headline: String

    public init(_ raw: String) {
        let text = Self.unflatten(raw.replacingOccurrences(of: "\r\n", with: "\n"))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [String] = []
        var sections: [Section] = []
        var labelled: [(String, String)] = []
        var inCode = false
        var kind = ""
        var headline = ""
        let firstLine = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? 0
        let hasMore = lines.dropFirst(firstLine + 1).contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        func open(_ k: String) {
            // The markdown reader wants a gap between a paragraph and a list, and between two kinds of block.
            if k != kind || k == "para" || k == "head", let l = out.last, !l.isEmpty { out.append("") }
            kind = k
        }
        for (n, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                inCode.toggle()
                out.append(line)
                kind = "code"
                continue
            }
            if inCode {
                out.append(line)
                continue
            }
            if t.isEmpty {
                if out.last?.isEmpty == false { out.append("") }
                kind = ""
                continue
            }
            if t.hasPrefix("#") || t.hasPrefix("|") || t.hasPrefix(">") || t.hasPrefix("::") {
                if t.hasPrefix("#") {
                    open("head")
                    sections.append(.init(title: Self.bare(String(t.drop { $0 == "#" })), items: []))
                    if n == firstLine { headline = sections[sections.count - 1].title }
                } else {
                    open(t.hasPrefix("|") ? "table" : "quote")
                }
                out.append(t)
                continue
            }
            if let item = Self.bullet(t) {
                open("list")
                out.append("- " + item)
                if sections.isEmpty { sections.append(.init(title: "", items: [])) }
                sections[sections.count - 1].items.append(item)
                continue
            }
            if t.firstMatch(of: #/^\d{1,3}[.)]\s+\S/#) != nil {
                open("list")
                out.append(t.replacing(#/^(\d{1,3})\)/#) { "\($0.1)." })
                if sections.isEmpty { sections.append(.init(title: "", items: [])) }
                sections[sections.count - 1].items.append(String(t.replacing(#/^\d{1,3}[.)]\s+/#, with: "")))
                continue
            }
            let next = lines.dropFirst(n + 1).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
            let nextIsItem = Self.bullet(next.trimmingCharacters(in: .whitespaces)) != nil
            // A line that opens with a symbol, or a short one that ends in a colon above a list, names what follows.
            if let f = t.first, Self.isSymbol(f), t.count <= 90, nextIsItem || t.hasSuffix(":") || n == 0 {
                open("head")
                var title = t.hasSuffix(":") ? String(t.dropLast()) : t
                // The first line often ends with the time the job ran, which the page shows already.
                if n == 0, let cut = title.range(of: " · ", options: .backwards),
                    Self.isStamp(String(title[cut.upperBound...]))
                {
                    title = String(title[..<cut.lowerBound])
                }
                out.append((n == 0 ? "## " : "### ") + title)
                sections.append(.init(title: Self.bare(title), items: []))
                if n == firstLine { headline = Self.bare(title) }
                continue
            }
            if t.hasSuffix(":"), t.count <= 60, nextIsItem {
                open("head")
                out.append("### " + t.dropLast())
                sections.append(.init(title: Self.bare(String(t.dropLast())), items: []))
                continue
            }
            if let m = t.firstMatch(of: #/^([A-Z][\w’'\/&-]*(?: [\w’'\/&-]+){0,2}):\s+(\S.*)$/#), m.1.count <= 24,
                !t.hasPrefix("http"), !Self.opensASentence(String(m.1)), !["AM", "PM"].contains(m.1)
            {
                open("para")
                out.append("**\(m.1):** \(m.2)")
                labelled.append((String(m.1), String(m.2)))
                continue
            }
            // A first line that is a short sentence by itself, with the detail below it, is the report's own
            // headline.
            if n == firstLine, hasMore, t.count <= 110, !Self.isStamp(t),
                lines.dropFirst(n + 1).first.map({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? false
            {
                headline = Self.plain(t).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            }
            if kind == "text" {
                out.append(t)
            } else {
                open("text")
                out.append(t)
            }
        }
        while out.last?.isEmpty == true { out.removeLast() }
        markdown = out.joined(separator: "\n")
        self.sections = sections
        self.headline = HumanText.problems(in: headline).isEmpty ? headline : ""
        // The summary says what the headline doesn't.
        summary = Self.summarize(
            sections.filter { !$0.items.isEmpty || $0.title != headline }, labelled, text, without: headline)
    }

    // MARK: Pieces

    /// An alert carries the report with its lines run together. The marks that began each line are still there.
    static func unflatten(_ s: String) -> String {
        guard !s.contains("\n"), s.count > 80 else { return s }
        var out = ""
        var previous: Character = "\n"
        var chars = Array(s)[...]
        // Labelled lines leave no mark of their own, but each began with a short label and a colon, after the
        // end of a sentence or after the time the job stamped on its first line.
        if !s.contains(" • "), !s.contains(where: isSymbol) {
            // "12:30 PM: 14 new emails" is a time, not a line labelled "PM".
            let label = #/([.!?]|\d{1,2}:\d{2}(?: ?[AP]M)?) (?![AP]M:)(?=[A-Z][\w’'\/&-]*(?: [\w’'\/&-]+){0,2}: \S)/#
            return s.replacing(label) { "\($0.1)\n" }
        }
        while let c = chars.first {
            chars = chars.dropFirst()
            let next = chars.first
            if c == "•", previous == " ", next == " " {
                out.removeLast()
                out += "\n•"
            } else if isSymbol(c), previous == " ", next == " ", !out.isEmpty {
                out.removeLast()
                out += "\n\n" + String(c)
            } else {
                out.append(c)
            }
            previous = c
        }
        return out
    }

    /// "The plan is simple: wait" is a sentence with a colon in it, not a labelled line.
    static func opensASentence(_ label: String) -> Bool {
        let first = label.split(separator: " ").first.map { $0.lowercased() } ?? ""
        return [
            "the", "a", "an", "this", "that", "these", "those", "it", "i", "we", "you", "there", "here", "my",
            "your", "our", "if", "when", "so", "and", "but",
        ].contains(first)
    }

    static func isSymbol(_ c: Character) -> Bool {
        guard let f = c.unicodeScalars.first, f.value > 0xFF else { return false }
        return f.properties.isEmojiPresentation || (f.properties.isEmoji && c.unicodeScalars.count > 1)
            || (0x2600...0x27BF).contains(f.value)
    }

    static func bullet(_ t: String) -> String? {
        for mark in ["• ", "◦ ", "▪ ", "‣ ", "– ", "— ", "- ", "* ", "· "] where t.hasPrefix(mark) {
            let rest = t.dropFirst(mark.count).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    /// A heading without its symbol, its markdown or the date some jobs stamp on it.
    public static func bare(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        while let f = t.first, isSymbol(f) || f == "#" || f == "*" || f.isWhitespace || f == "\u{FE0F}" {
            t.removeFirst()
        }
        t = t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        if let cut = t.range(of: " · ") ?? t.range(of: " | ") {
            let tail = t[cut.upperBound...]
            if tail.contains(where: \.isNumber) { t = String(t[..<cut.lowerBound]) }
        }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " :"))
    }

    public static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        t = t.replacing(#/\[([^\]]+)\]\([^)]+\)/#) { String($0.1) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func summarize(
        _ sections: [Section], _ labelled: [(String, String)], _ text: String, without headline: String = ""
    ) -> String {
        let listed = sections.filter { !$0.items.isEmpty && !$0.title.isEmpty }
        if listed.count >= 2 || (listed.count == 1 && listed[0].items.count >= 3) {
            let parts = listed.prefix(3).map { s -> String in
                // Many jobs count their own items in the heading. Then the heading already says it.
                s.title.contains(where: \.isNumber) ? s.title : "\(s.title): \(s.items.count)"
            }
            let line = parts.joined(separator: " · ")
            if line.count <= 150 { return line }
            return HumanText.shorten(parts.prefix(2).joined(separator: " · "), to: 150)
        }
        if let first = listed.first, let item = first.items.first {
            return HumanText.shorten("\(first.title): \(plain(item))", to: 150)
        }
        if let (label, value) = labelled.first {
            return HumanText.shorten("\(label): \(plain(value))", to: 160)
        }
        // Otherwise what it says first, without a heading that only names the job and the time.
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("|") }
        let said = { (l: String) in plain(l).trimmingCharacters(in: CharacterSet(charactersIn: ":# ")) }
        let opening = lines.first.map {
            isStamp($0) || (!headline.isEmpty && (said($0) == headline || bare($0) == headline))
        }
        let body = lines.count > 1 && opening == true ? Array(lines.dropFirst()) : lines
        let words = body.prefix(3).map { l -> String in
            bullet(l).map(plain) ?? plain(bare(l).isEmpty ? l : (l.hasPrefix("#") ? bare(l) : l))
        }
        return HumanText.shorten(words.joined(separator: " "), to: 160)
    }

    /// "Manager summary, Sat Dec 19 9:05 AM": a first line that says which job and when, which the screen shows
    /// already.
    static func isStamp(_ line: String) -> Bool {
        guard line.count <= 80, !line.hasSuffix(".") else { return false }
        return line.firstMatch(of: #/\b\d{1,2}:\d{2}\b/#) != nil
            || line.firstMatch(of: #/\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]* \d{1,2}\b/#) != nil
    }
}
