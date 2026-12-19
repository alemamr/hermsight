import Foundation
import Synchronization

/// A name a person can read, from one a program was given. Scheduled jobs are called things like
/// "manager-status-relay", because that is what they are called on the computer.
public enum PlainName {
    /// Written in capitals whatever the job called them.
    private static let initials: Set<String> = [
        "ai", "api", "ats", "csv", "pdf", "url", "ui", "ux", "llc", "ein", "fba", "seo", "id", "ip", "tv", "hr", "qa",
        "faq", "sms", "usa", "uk", "eu", "ceo", "cto", "crm", "kpi", "roi", "rss", "sql", "ssh", "vpn", "va", "pr",
        "ci", "os", "db", "pc", "gpu", "cpu", "llm", "mcp", "tts",
    ]
    private static let asWritten = [
        "ios": "iOS", "macos": "macOS", "iphone": "iPhone", "ipad": "iPad", "github": "GitHub", "youtube": "YouTube",
        "testflight": "TestFlight", "linkedin": "LinkedIn", "hermsight": "Hermsight", "hermes": "Hermes",
        "roblox": "Roblox", "omlx": "oMLX", "icloud": "iCloud", "paypal": "PayPal",
    ]

    /// Names the person chose, or had Hermes choose, keyed by the name on the computer. They come before anything
    /// worked out here: nobody can guess from "cc-jobwatch" what its owner calls it.
    private static let chosen = Mutex<[String: String]>([:])

    public static func setChosen(_ names: [String: String]) {
        chosen.withLock { $0 = Dictionary(names.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a }) }
    }

    public static func chosenName(for name: String) -> String? {
        chosen.withLock { $0[key(name)] }.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func key(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// True for a name made for a program: no spaces, and words joined by hyphens, underscores, dots or capitals.
    public static func isMachine(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return false }
        if t.contains(where: { "-_.".contains($0) }) { return true }
        // "weeklyReport", or one bare lowercase word.
        return t.allSatisfy { $0.isLetter || $0.isNumber } && t.first?.isLowercase == true
    }

    /// "manager-status-relay" becomes "Manager status relay". A name that already reads as one is left alone.
    public static func title(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let own = chosenName(for: t) { return own }
        guard isMachine(t) else { return t }
        var name = t
        for ext in [".py", ".sh", ".js", ".json", ".md", ".txt"] where name.lowercased().hasSuffix(ext) {
            name = String(name.dropLast(ext.count))
        }
        var words: [String] = []
        var word = ""
        var last: Character?
        for c in name {
            if "-_. ".contains(c) {
                if !word.isEmpty { words.append(word) }
                word = ""
            } else if let l = last, c.isUppercase, l.isLowercase || l.isNumber {
                words.append(word)
                word = String(c)
            } else {
                word.append(c)
            }
            last = c
        }
        if !word.isEmpty { words.append(word) }
        guard !words.isEmpty else { return t }
        let out = words.enumerated().map { i, w -> String in
            let low = w.lowercased()
            if let fixed = asWritten[low] { return fixed }
            if initials.contains(low) { return low.uppercased() }
            return i == 0 ? low.prefix(1).uppercased() + low.dropFirst() : low
        }
        return out.joined(separator: " ")
    }
}

/// The bar every main line of text in the app has to clear: written for a person, not copied from a program.
/// The tests run each screen's words through this, so a new feature can't quietly bring the raw form back.
public enum HumanText {
    /// What is wrong with showing this as a title or a summary. Empty when nothing is.
    public static func problems(in label: String) -> [String] {
        var out: [String] = []
        let low = label.lowercased()
        for word in ["traceback", "stderr", "stdout", "errno", "exited with code", "exit code", "exit status"]
        where low.contains(word) {
            out.append("says “\(word)”")
        }
        if label.firstMatch(of: #/(^|[\s(“"'])(~\/|\/)[\w.\-]+\/[\w.\-\/]+/#) != nil { out.append("shows a file path") }
        if label.firstMatch(of: #/\b[A-Z][a-z]+(?:[A-Z][a-z]+)*(?:Error|Exception)\b/#) != nil {
            out.append("names a program error")
        }
        if label.firstMatch(of: #/\b[0-9a-f]{12,}\b/#) != nil { out.append("shows an id") }
        let t = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let f = t.first, "{[".contains(f), t.contains("\":") { out.append("is raw data") }
        for token in label.split(whereSeparator: { $0.isWhitespace || ",;:()“”\"".contains($0) }) {
            let w = token.trimmingCharacters(in: CharacterSet(charactersIn: ".!?'’"))
            guard w.count > 3, w == w.lowercased(), w.contains(where: \.isLetter) else { continue }
            let hyphens = w.count(where: { $0 == "-" })
            // "follow-up" and "one-tap" are words. Three parts joined, or anything with an underscore, is a name
            // a program was given.
            if w.contains("_") || hyphens >= 2 || (hyphens == 1 && t == w && !t.contains(" ")) {
                out.append("shows the program’s name “\(w)”")
            }
        }
        return out
    }

    /// For text cut to fit: it has to stop at the end of a word of the original, never inside one.
    public static func isCutMidWord(_ shown: String, from source: String) -> Bool {
        guard shown.hasSuffix("…") else { return false }
        let kept = shown.dropLast().trimmingCharacters(in: .whitespaces)
        guard let r = source.range(of: kept) else { return false }
        guard r.upperBound < source.endIndex, let before = kept.last else { return false }
        let next = source[r.upperBound]
        return (before.isLetter || before.isNumber) && (next.isLetter || next.isNumber)
    }

    /// Shortens to a length without stopping inside a word, and at the end of a sentence when one is near.
    public static func shorten(_ s: String, to limit: Int) -> String {
        let t = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard t.count > limit else { return t }
        let head = t.prefix(limit)
        // A sentence that ends in the last third is a better place to stop than a few more words.
        if let stop = head.lastIndex(where: { ".!?".contains($0) }),
            head.distance(from: head.startIndex, to: stop) > limit * 2 / 3
        {
            return String(head[...stop])
        }
        guard let space = head.lastIndex(where: \.isWhitespace) else { return String(head) + "…" }
        return head[..<space].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:—–-·•(")) + "…"
    }
}
