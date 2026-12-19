import Foundation

/// What went wrong with a job, said the way one person would tell another. The computer's own words for it
/// ("Script exited with code 1 / stderr: Traceback…") are kept for whoever wants them, and never shown first.
public struct Failure: Sendable, Hashable {
    /// What happened: "The script behind it stopped partway."
    public let what: String
    /// The likely reason, in a sentence. Empty when the error says nothing a person could use.
    public let why: String
    /// Where it happened, for the details: "manager_job_report.py, line 42".
    public let place: String
    /// The error as the computer gave it.
    public let raw: String

    /// One line for a list: the reason when there is one, otherwise what happened.
    public var line: String { why.isEmpty ? what : why }

    public init(_ error: String) {
        raw = error.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = raw.lowercased()
        let code = raw.firstMatch(
            of: #/(?i)(?:exited with code|exit code|exit status|returned non-zero exit status)\s+(\d+)/#
        )
        .flatMap { Int($0.1) }
        let script =
            low.contains("script") || low.contains("traceback") || raw.contains(".py") || raw.contains(".sh")
        what =
            raw.isEmpty
            ? "The last run didn’t finish."
            : script ? "The script behind it stopped partway." : "The last run stopped with an error."

        // Python says what broke on its last line, and where on the last "File …, line …" above it.
        let lines = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var kind = ""
        var said = ""
        for l in lines.reversed() {
            if let m = l.firstMatch(
                of: #/^((?:\w+\.)*\w*(?:Error|Exception|Exit|Interrupt|Expired|Timeout|Warning))(?::\s*(.*))?$/#)
            {
                kind = String(m.1.split(separator: ".").last ?? "")
                said = String(m.2 ?? "")
                break
            }
        }
        var where_ = ""
        for l in lines.reversed() {
            if let m = l.firstMatch(of: #/File "([^"]+)", line (\d+)/#) {
                let file = m.1.split(separator: "/").last.map(String.init) ?? String(m.1)
                // Python's own files say nothing about whose mistake it was.
                if m.1.contains("/lib/python") || m.1.contains("site-packages") { continue }
                where_ = "\(file), line \(m.2)"
                break
            }
        }
        var named = ""
        if let last = lines.last, last.hasPrefix("FileNotFoundError") || last.hasPrefix("PermissionError"),
            let q = last.firstMatch(of: #/['"]([^'"]{1,200})['"]/#)
        {
            named = q.1.split(separator: "/").last.map(String.init) ?? String(q.1)
        }
        place = [where_, named.isEmpty ? "" : "the file is \(named)"].filter { !$0.isEmpty }.joined(separator: "; ")

        func quoted(_ s: String) -> String? {
            s.firstMatch(of: #/['"“]([^'"”]{1,80})['"”]/#).map { String($0.1) }
        }
        let has: (String...) -> Bool = { words in words.contains { low.contains($0) } }
        let status = raw.firstMatch(of: #/(?i)\b(?:http(?: error)?|status(?: code)?|error code)[:\s]+(\d{3})\b/#)
            .flatMap { Int($0.1) }

        /// With the name when it reads as a word, without it when it is a name only a program would use.
        func naming(_ withName: String?, or plain: String) -> String {
            guard let withName, HumanText.problems(in: withName).isEmpty else { return plain }
            return withName
        }
        switch kind {
        case "ModuleNotFoundError", "ImportError":
            why = naming(
                quoted(said).map { "A Python package it needs isn’t installed: \($0)." },
                or: "A Python package it needs isn’t installed.")
        case "FileNotFoundError", "NotADirectoryError":
            why = "A file it needs is missing."
        case "PermissionError":
            why = "It wasn’t allowed to open something it needs."
        case "JSONDecodeError":
            why = "A file or reply it reads wasn’t in the form it expects."
        case "KeyError":
            why = naming(
                quoted(said).map { "The data it reads has changed: “\($0)” wasn’t there." },
                or: "The data it reads has changed: something it looks for wasn’t there.")
        case "AttributeError", "TypeError", "IndexError", "ValueError", "UnboundLocalError", "NameError",
            "AssertionError", "ZeroDivisionError":
            why = "The data it reads has changed shape, and the script wasn’t written for the new one."
        case "TimeoutError", "TimeoutExpired", "ReadTimeout", "ConnectTimeout", "Timeout":
            why = "It ran out of time waiting for an answer."
        case "ConnectionError", "ConnectionRefusedError", "ConnectionResetError", "URLError", "SSLError", "gaierror":
            why = "It couldn’t reach a service it depends on. The network or that service may have been down."
        case "MemoryError":
            why = "The computer ran out of memory while it worked."
        case "KeyboardInterrupt", "SystemExit":
            why = "It was stopped before it finished."
        default:
            if status == 401 || status == 403 || has("unauthorized", "forbidden", "invalid api key", "invalid_api_key")
            {
                why = "A service refused it. A sign-in or a key may have run out."
            } else if status == 429 || has("rate limit", "too many requests", "quota") {
                why = "A service said it was asked too often. That usually clears by itself."
            } else if status == 409 || has("model busy", "model is busy", "is busy") {
                why = "The model was busy with something else."
            } else if status == 404 {
                why = "Something it asks for is no longer there."
            } else if let s = status, (500...599).contains(s) {
                why = "A service it calls had trouble of its own."
            } else if has("timed out", "timeout", "deadline exceeded") || code == 124 {
                why = "It ran out of time waiting for an answer."
            } else if has(
                "connection refused", "could not resolve", "name or service not known", "getaddrinfo",
                "network is unreachable", "no route to host", "connection reset")
            {
                why = "It couldn’t reach a service it depends on. The network or that service may have been down."
            } else if has("no such file or directory") {
                why = "A file it needs is missing."
            } else if has("permission denied", "operation not permitted") || code == 126 {
                why = "It wasn’t allowed to open or run something it needs."
            } else if has("command not found") || code == 127 {
                why = "A command it uses isn’t installed on this computer."
            } else if has("context length", "maximum context", "too many tokens", "context window") {
                why = "The conversation grew too long for the model."
            } else if has("max iterations", "iteration limit", "max_turns", "maximum number of turns") {
                why = "It used up the number of steps it is allowed."
            } else if has("out of memory") || code == 137 {
                why = "The computer ran out of memory while it worked."
            } else if code == 130 || code == 143 {
                why = "It was stopped before it finished."
            } else {
                why = ""
            }
        }
    }

    /// What to ask Hermes, with everything it needs and nothing the person has to type.
    public func prompt(job name: String) -> String {
        var p = "My automation “\(name)” failed on its last run."
        if !place.isEmpty { p += " It stopped in \(place)." }
        p +=
            " Find the cause, fix it if the fix is small and safe, and tell me in plain words what was wrong and what you changed. Ask me before anything risky."
        if !raw.isEmpty { p += "\n\nThe error:\n" + raw.prefix(1200) }
        return p
    }
}
