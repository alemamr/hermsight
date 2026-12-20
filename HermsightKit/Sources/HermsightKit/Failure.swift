import Foundation

/// What went wrong with a job, said the way one person would tell another. The computer's own words for it
/// ("Script exited with code 1 / stderr: Traceback…") are kept for whoever wants them, and never shown first.
public struct Failure: Sendable, Hashable {
    /// A cause a person can do something about. When one is known it is the headline.
    public enum Cause: Sendable, Hashable {
        /// The mail server turned down the password a job signs in with.
        case emailSignIn
        case diskFull
        /// The computer, or another one, wouldn't let it in.
        case notAllowed
        /// The computer or service it talks to couldn't be reached.
        case unreachable
    }

    /// What happened: "The script behind it stopped partway.", or the cause when one is known.
    public private(set) var what: String
    /// The likely reason, in a sentence. Empty when the error says nothing a person could use.
    public private(set) var why: String
    /// What to do about it, when there is something better than asking Hermes to look. Empty otherwise.
    public private(set) var next = ""
    public private(set) var cause: Cause?
    /// Where it happened, for the details: "manager_job_report.py, line 42".
    public let place: String
    /// The error as the computer gave it.
    public let raw: String

    /// One line for a list: the cause when it is known, else the reason when there is one, else what happened.
    public var line: String { cause != nil || why.isEmpty ? what : why }
    /// The main button's words.
    public var action: String { cause == .emailSignIn ? "Sign in" : "Ask Hermes to fix it" }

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
        name(kind: kind, code: code)
    }

    /// The causes a person can act on, said first and with what to do next.
    private mutating func name(kind: String, code: Int?) {
        let low = raw.lowercased()
        let has: (String...) -> Bool = { words in words.contains { low.contains($0) } }
        func first(_ patterns: [Regex<(Substring, Substring)>]) -> String? {
            for p in patterns { if let m = raw.firstMatch(of: p) { return String(m.1) } }
            return nil
        }
        if has(
            "smtpauthenticationerror", "password not accepted", "authenticationfailed",
            "application-specific password required")
            || raw.firstMatch(of: #/(?i)\b535[\s,\-]+(?:b?['"])?(?:5\.7\.\d|auth|incorrect|username|invalid|password)/#)
                != nil
            || (has("smtp") && raw.firstMatch(of: #/\b535\b/#) != nil)
        {
            cause = .emailSignIn
            what = "Your email password was rejected."
            why = "The mail server turned down the password this automation signs in with."
            next = "Sign in to your email again, and Hermes can save a password that works."
        } else if has(
            "no space left on device", "enospc", "disk quota exceeded", "errno 28]", "not enough space on the disk")
        {
            cause = .diskFull
            let disk = first([
                #/\/Volumes\/([^\/'"\n]{1,40})\//#, #/\/Volumes\/([^\/'"\s]{1,40})/#, #/\/mnt\/([^\/'"\s]{1,40})/#,
                #/\/media\/[^\/'"\s]+\/([^\/'"\s]{1,40})/#,
            ])
            what = disk.map { "The disk “\($0)” is full." } ?? "A disk it saves to is full."
            why = "It had no room left to save what it was writing."
            next = "Free up space on that disk, or ask Hermes what is taking it up. Then run it again."
        } else if has(
            "permission denied (publickey", "permission denied (password", "permission denied, please try again")
        {
            cause = .notAllowed
            what = "Another computer turned down its sign-in."
            why = "It may no longer be allowed to sign in there."
            next = "Ask Hermes to fix it. It may need to be let in on that computer again."
        } else if kind == "PermissionError" || code == 126
            || has("permission denied", "operation not permitted", "eacces", "eperm", "errno 13]")
        {
            cause = .notAllowed
            what = "The computer didn’t let it open something it needs."
            why = "The file or folder may belong to another user, or be in a place the computer protects."
            next =
                "Ask Hermes to fix it. If it’s in a protected folder like Documents, you may need to allow access on the computer."
        } else if ["ConnectionRefusedError", "gaierror", "ConnectTimeout", "ConnectTimeoutError"].contains(kind)
            || has(
                "name or service not known", "nodename nor servname", "connection refused", "network is unreachable",
                "no route to host", "could not resolve", "temporary failure in name resolution", "getaddrinfo",
                "connection timed out", "operation timed out", "connecttimeout", "connect timeout", "failed to connect",
                "host is down")
            || raw.firstMatch(of: #/(?i)connection to \S+ timed out/#) != nil
        {
            cause = .unreachable
            let host = first([
                #/host='([^']{1,60})'/#, #/(?i)resolve host(?:name)?:?\s+([A-Za-z0-9.\-]{1,60})/#,
                #/(?i)connect to (?:host )?([A-Za-z0-9.\-]{1,60})/#,
                #/(?i)connection to ([A-Za-z0-9.\-]{1,60}) timed out/#,
            ])
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .flatMap { $0.contains(".") && HumanText.problems(in: $0).isEmpty ? $0 : nil }
            what = host.map { "It couldn’t reach \($0)." } ?? "It couldn’t reach a computer or service it needs."
            why = "The network may have been down, or that computer may be off or have a new address."
            next = "Check that it is up and that this computer is online, then run it again."
        }
    }

    /// What to ask Hermes, with everything it needs and nothing the person has to type.
    public func prompt(job name: String) -> String {
        var p = "My automation “\(name)” failed on its last run."
        if cause == .emailSignIn {
            p +=
                " The email password it signs in with was rejected. Open my email’s sign-in page in your browser so I can sign in from my phone, and tell me when it’s ready. Once I’m in, set the automation up so it can sign in again. Tell me in plain words what you changed, and ask me before sending anything it missed."
            if !raw.isEmpty { p += "\n\nThe error:\n" + raw.prefix(1200) }
            return p
        }
        if !place.isEmpty { p += " It stopped in \(place)." }
        p +=
            " Find the cause, fix it if the fix is small and safe, and tell me in plain words what was wrong and what you changed. Ask me before anything risky."
        if cause == .diskFull {
            p +=
                " The disk it writes to is full. Show me what is taking up the space, and ask me before deleting anything."
        }
        if !raw.isEmpty { p += "\n\nThe error:\n" + raw.prefix(1200) }
        return p
    }
}
