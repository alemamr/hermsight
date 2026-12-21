import Foundation

/// Hermes's own status lines, said the way its desktop app says them, in plain words.
///
/// Hermes rewrites one live line while it waits: on the model ("⏳ waiting on provider — retrying in 6s (attempt
/// 1/3)"), on a model loading into memory, on the prompt being read. It sends that line as `thinking.delta`, the
/// same event its spinner uses. The app shows each of these for what it is, and a line it doesn't know in Hermes's
/// own words, never a guess.
public enum HermesStatus {
    /// What a wait line says, in plain words; nil for the spinner's own noise ("◉_◉ cogitating...").
    public static func wait(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Hermes marks a real wait line; the spinner's faces and verbs carry no mark and say nothing.
        // By its first character alone: "⚠️" carries an invisible variant mark that makes it a different letter.
        guard let mark = s.unicodeScalars.first, "⏳⏱⚙⚠🔄🔁⛔❌".unicodeScalars.contains(mark) else { return nil }
        var t = strip(s)
        t = t.replacingOccurrences(of: "; press Esc to stop", with: "")
            .replacingOccurrences(of: " (responses start once the model is loaded)", with: "")
        let retry = retrying(t)
        let head = (t.components(separatedBy: " — ").first ?? t).trimmingCharacters(in: .whitespaces)
        let lower = head.lowercased()
        func with(_ words: String) -> String { retry.map { words + ", " + $0 } ?? words }
        if lower.hasPrefix("waiting on provider") { return with("Waiting for the model") }
        if lower.hasPrefix("the free model is busy") { return with("The free model is busy") }
        if lower.hasPrefix("rate limited") { return with("The model’s service is limiting requests" + resets(t)) }
        if lower.hasPrefix("provider overloaded") { return with("The model’s service is overloaded" + resets(t)) }
        if lower.hasPrefix("provider temporarily unavailable") { return with("The model’s service is unavailable") }
        if lower.hasPrefix("loading ") {
            let model = head.dropFirst("loading ".count).replacingOccurrences(of: " into memory", with: "")
            return "Loading \(model) into memory" + percent(t)
        }
        if lower.hasPrefix("processing prompt") { return "Reading the conversation" + percent(t) }
        if lower.hasPrefix("still waiting on ") {
            let model = head.dropFirst("still waiting on ".count)
            return "Still waiting for \(model)" + seconds(t, "without a reply")
        }
        if lower.hasPrefix("waiting on ") {
            let model = head.dropFirst("waiting on ".count)
            return "Waiting for \(model)" + seconds(t, "with no reply yet")
        }
        if lower.hasPrefix("max retries") {
            let n = t.range(of: "[0-9]+", options: .regularExpression).map { String(t[$0]) } ?? ""
            let backup = t.lowercased().contains("fallback")
            return "The model failed \(n.isEmpty ? "every" : n + " times")"
                + (backup ? ". Trying the backup model" : "")
        }
        if lower.hasPrefix("retrying in") || lower.hasPrefix("retrying automatically") {
            return retry.map { "Waiting for the model, " + $0 } ?? t
        }
        // One it doesn't know: Hermes's own words, cleaned of the terminal's decoration, ids and paths.
        return t.isEmpty ? nil : String(t.prefix(160))
    }

    /// An error from the model's service in plain words, when it is one Hermes's people would recognise; nil
    /// otherwise, and then the error is shown as Hermes gave it.
    public static func modelError(_ raw: String) -> String? {
        let s = raw.lowercased()
        if s.contains("prefill memory guard") || s.contains("prefill would require")
            || s.contains("close other apps to free ram")
        {
            return
                "The model ran out of memory on your computer. Close other apps there to free memory, then try again."
        }
        if s.contains("context length") || s.contains("context_length_exceeded") || s.contains("maximum context") {
            return "The conversation is too long for the model. Start a new chat, or let Hermes summarize this one."
        }
        if s.contains("connection refused") || s.contains("connecterror") {
            return "Hermes couldn’t reach the model on your computer. Check that it is running."
        }
        return nil
    }

    /// "retrying in 6 s (try 1 of 3)", from "retrying in 6s (attempt 1/3)" or "(cycle 1/5)".
    static func retrying(_ t: String) -> String? {
        guard
            let r = t.range(
                of: "retrying (automatically )?in ([0-9.]+)s( \\((attempt|cycle) ([0-9]+)/([0-9]+)\\))?",
                options: .regularExpression)
        else { return nil }
        let m = String(t[r])
        let n = m.range(of: "[0-9.]+(?=s)", options: .regularExpression).map { String(m[$0]) } ?? ""
        let secs = Double(n).map { "\(Int($0.rounded())) s" } ?? n + " s"
        var out = "retrying in \(secs)"
        if let a = m.range(of: "[0-9]+/[0-9]+", options: .regularExpression) {
            let parts = m[a].split(separator: "/")
            out += m.contains("cycle") ? " (round \(parts[0]) of \(parts[1]))" : " (try \(parts[0]) of \(parts[1]))"
        }
        return out
    }

    private static func resets(_ t: String) -> String {
        guard let r = t.range(of: "resets in [0-9]+[smh]", options: .regularExpression) else { return "" }
        return " until it " + t[r].replacingOccurrences(of: "resets in ", with: "resets in ")
    }

    private static func percent(_ t: String) -> String {
        guard let r = t.range(of: "[0-9]{1,3}%", options: .regularExpression) else { return "" }
        return ", " + t[r]
    }

    private static func seconds(_ t: String, _ tail: String) -> String {
        guard let r = t.range(of: "— [0-9]+s", options: .regularExpression) else { return "" }
        return ", \(t[r].dropFirst(2).dropLast()) s \(tail)"
    }

    /// The terminal's emoji and colours off the front, ids and file paths out.
    public static func strip(_ s: String) -> String {
        var t = WorkSubject.plain(s)
        while let f = t.unicodeScalars.first,
            f.properties.isEmoji && !("0"..."9").contains(Character(f)) || f == "\u{FE0F}"
        {
            t = String(t.unicodeScalars.dropFirst())
        }
        t = t.replacingOccurrences(
            of: "(?:~|/Users|/home|/private|/var|/tmp)/[^\\s,;)]+", with: "a file", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\b[0-9a-f]{16,}\\b", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\.\\.\\.$", with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }
}
