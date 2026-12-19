import Foundation

/// Says in plain words what a command does, for someone deciding whether to allow it.
///
/// It reads only the command's own text, so it can be wrong about what a script inside it goes on to do. The app
/// says so, and always keeps the command itself one tap away.
public enum CommandExplainer {
    public enum Risk: Int, Sendable, Comparable {
        case reads, changes, removes
        public static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Step: Hashable, Sendable {
        public var text: String, risk: Risk
        public init(_ text: String, _ risk: Risk = .reads) {
            self.text = text
            self.risk = risk
        }
    }

    /// One line, for an alert: "List files in jobsearch, then run a short Python script".
    public static func summary(_ command: String) -> String {
        let steps = explain(command)
        guard let first = steps.first else { return "" }
        let rest = steps.dropFirst().prefix(2).map { $0.text.prefix(1).lowercased() + $0.text.dropFirst() }
        let more = steps.count > 3 ? ", and \(steps.count - 3) more" : ""
        return ([first.text] + rest).joined(separator: ", then ") + more
    }

    public static func risk(_ command: String) -> Risk { explain(command).map(\.risk).max() ?? .reads }

    public static func explain(_ command: String) -> [Step] {
        let t = command.trimmingCharacters(in: .whitespacesAndNewlines)
        // Hermes describes some actions instead of quoting a command: "<write to NOTES.md>".
        if t.hasPrefix("<"), t.hasSuffix(">"), !t.contains("\n") {
            let inner = t.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            if let m = inner.wholeMatch(of: /(?i)(write|edit|patch|create|delete|read)(?:\s+to)?\s+(.+)/) {
                let name = short(String(m.2))
                switch m.1.lowercased() {
                case "delete": return [Step("Delete \(name)", .removes)]
                case "read": return [Step("Read \(name)")]
                default: return [Step("Write to the file \(name)", .changes)]
                }
            }
            return [Step(inner.prefix(1).uppercased() + inner.dropFirst(), .changes)]
        }
        var names: [String: String] = [:]
        var out: [Step] = []
        for raw in segments(t) {
            var words = split(raw)
            // NAME=value in front of a command, or alone on its line: remembered so "$NAME" can be read later.
            while let w = words.first, let eq = w.firstIndex(of: "="),
                w[..<eq].allSatisfy({ $0.isLetter || $0 == "_" }),
                !w.hasPrefix("=")
            {
                names[String(w[..<eq])] = String(w[w.index(after: eq)...])
                words.removeFirst()
            }
            words = words.map { w in
                guard w.hasPrefix("$") else { return w }
                let key = w.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
                return names[key] ?? w
            }
            // "curl … | sh": what was downloaded is run. That is one act, and the riskiest kind.
            let runner = words.drop { $0 == "sudo" }.first ?? ""
            if raw.hasPrefix("|"), ["sh", "bash", "zsh"].contains(runner), let last = out.last,
                last.text.hasPrefix("Download from")
            {
                out[out.count - 1] = Step(last.text + " and run what it downloads", .removes)
                continue
            }
            guard var step = step(words, raw: raw) else { continue }
            if let file = target(of: raw), step.risk == .reads, !["echo", "printf"].contains(words.first ?? "") {
                step = Step(step.text + ", saving the result to \(short(file))", .changes)
            }
            if !out.contains(step) { out.append(step) }
        }
        return out
    }

    // MARK: One command

    private static func step(_ all: [String], raw: String) -> Step? {
        var words = all
        var admin = false
        while let w = words.first, ["sudo", "nohup", "time", "exec", "command", "env", "nice"].contains(w) {
            if w == "sudo" { admin = true }
            words.removeFirst()
        }
        guard let name = words.first.map({ String($0.split(separator: "/").last ?? "") }), !name.isEmpty else {
            return nil
        }
        let args = words.dropFirst().filter { !$0.hasPrefix("-") && !isRedirect($0) }
        let flags = words.dropFirst().filter { $0.hasPrefix("-") }.joined(separator: " ")
        let first = args.first.map(short) ?? ""
        let last = args.last.map(short) ?? ""
        let s: Step?
        switch name {
        case "echo", "printf", "true", ":", "cd", "export", "set", "source", ".", "sleep", "wait", "head", "tail",
            "sort",
            "uniq", "cut", "tr", "awk", "xargs", "tee", "column", "jq", "less", "more":
            // Plumbing between other commands, unless it is the one doing the reading.
            if ["head", "tail", "less", "more", "jq", "awk"].contains(name), !first.isEmpty, raw.first != "|" {
                s = Step("Read \(last)")
            } else if name == "tee", !first.isEmpty {
                s = Step("Write to \(first)", .changes)
            } else {
                s = nil
            }
        case "ls", "tree", "du", "stat", "file":
            s = Step(first.isEmpty ? "List the files in the current folder" : "List files in \(first)")
        case "find", "fd", "mdfind", "locate":
            s = Step(first.isEmpty ? "Look for files" : "Look for files in \(first)")
        case "cat", "bat", "open-file", "nl", "strings", "xxd", "plutil":
            s = Step("Read \(first.isEmpty ? "a file" : first)")
        case "wc": s = Step("Measure \(first.isEmpty ? "the output" : first)")
        case "grep", "rg", "ag", "egrep", "fgrep":
            let what = args.first.map { "“\(clip($0, 28))”" } ?? "some text"
            s = Step(args.count > 1 ? "Search inside \(last) for \(what)" : "Search for \(what)")
        case "python", "python3", "node", "ruby", "perl", "bash", "sh", "zsh", "osascript", "deno", "bun", "php":
            let lang = language(name)
            if name == "osascript" {
                s = Step("Control an app on the computer with a script", .changes)
            } else if flags.contains("-c") || flags.contains("-e") || raw.contains("<<") || args.isEmpty {
                let files = quotedPaths(raw)
                let writes =
                    raw.contains("'w'") || raw.contains("\"w\"") || raw.contains("write(") || raw.contains("remove(")
                let reads = files.isEmpty ? "" : " that uses \(list(files.map(short)))"
                s = Step("Run a short \(lang) script\(reads)", writes ? .changes : .reads)
            } else {
                s = Step("Run the \(lang) script \(first)", .changes)
            }
        case "curl", "wget", "http", "https":
            let host = all.compactMap { URL(string: $0)?.host() }.first ?? "the internet"
            let piped = raw.range(of: #"\|\s*(sudo\s+)?(ba|z)?sh"#, options: .regularExpression) != nil
            var text = "Download from \(host)"
            if let i = all.firstIndex(where: { $0 == "-o" || $0 == "-O" || $0 == "--output" }), i + 1 < all.count {
                text += " and save it as \(short(all[i + 1]))"
            }
            s =
                piped
                ? Step(text + " and run what it downloads", .removes)
                : Step(text, text.contains("save") ? .changes : .reads)
        case "rm", "rmdir", "trash", "shred", "unlink":
            let deep = flags.contains("r") || flags.contains("R")
            s = Step("Delete \(list(args.map(short)))" + (deep ? " and everything inside" : ""), .removes)
        case "mv": s = Step("Move \(first) to \(last)", .changes)
        case "cp", "rsync", "ditto": s = Step("Copy \(first) to \(last)", .changes)
        case "mkdir": s = Step("Create the folder \(first)", .changes)
        case "touch": s = Step("Create the file \(first)", .changes)
        case "chmod", "chown", "chgrp", "xattr": s = Step("Change who may use \(last)", .changes)
        case "ln": s = Step("Link \(last) to \(first)", .changes)
        case "sed", "perl-i":
            s =
                flags.contains("-i")
                ? Step("Edit \(last) in place", .changes) : Step("Read \(last) and change its text on the way")
        case "git":
            switch args.first ?? "" {
            case "status", "log", "diff", "show", "branch", "remote", "blame":
                s = Step("Look at the project’s Git history")
            case "add", "commit", "stash", "tag", "merge", "rebase", "checkout", "switch", "restore":
                s = Step("Change the project in Git (\(args.first ?? ""))", .changes)
            case "push": s = Step("Send the project’s changes to its Git server", .changes)
            case "pull", "fetch", "clone": s = Step("Get the project from its Git server", .changes)
            case "reset", "clean": s = Step("Throw away changes in Git (\(args.first ?? ""))", .removes)
            default: s = Step("Run Git (\(args.first ?? "a command"))", .changes)
            }
        case "pip", "pip3", "npm", "pnpm", "yarn", "brew", "uv", "apt", "apt-get", "gem", "cargo", "pipx", "npx":
            let does = args.first ?? ""
            let what = args.dropFirst().first.map { " \($0)" } ?? ""
            if ["install", "add", "i", "tap"].contains(does) {
                s = Step("Install\(what.isEmpty ? " software" : what) with \(name)", .changes)
            } else if ["uninstall", "remove", "rm"].contains(does) {
                s = Step("Remove\(what) with \(name)", .removes)
            } else {
                s = Step("Run \(name) \(does)".trimmingCharacters(in: .whitespaces), .changes)
            }
        case "kill", "pkill", "killall": s = Step("Stop the program \(last.isEmpty ? "it names" : last)", .changes)
        case "ps", "pgrep", "top", "lsof", "netstat", "df", "date", "whoami", "uname", "which", "type", "hostname",
            "id",
            "sw_vers", "uptime", "printenv", "nproc", "sysctl", "vm_stat", "ifconfig", "pwd":
            s = Step("Check the computer’s state (\(name))")
        case "open": s = Step("Open \(first) on the computer", .changes)
        case "launchctl", "defaults", "systemctl", "crontab", "networksetup", "pmset", "scutil":
            let reads = ["read", "list", "print", "status", "-l"].contains(args.first ?? flags)
            s = Step(
                reads ? "Read a system setting (\(name))" : "Change a system setting (\(name))",
                reads ? .reads : .changes)
        case "ssh", "scp", "sftp":
            s = Step("Connect to another computer, \(first.isEmpty ? "by \(name)" : first)", .changes)
        case "hermes": s = Step("Run Hermes itself (\(args.prefix(2).joined(separator: " ")))", .changes)
        case "sqlite3", "psql", "mysql":
            let edits = raw.range(of: #"(?i)\b(insert|update|delete|drop|alter)\b"#, options: .regularExpression) != nil
            s = Step(edits ? "Change the database \(first)" : "Read the database \(first)", edits ? .changes : .reads)
        default: s = Step("Run \(name)" + (first.isEmpty ? "" : " on \(first)"), .changes)
        }
        guard var made = s else { return nil }
        if admin { made = Step(made.text + ", as the computer’s administrator", max(made.risk, .changes)) }
        return made
    }

    // MARK: Reading the text

    private static func language(_ name: String) -> String {
        switch name {
        case "python", "python3": "Python"
        case "node", "deno", "bun": "JavaScript"
        case "ruby": "Ruby"
        case "perl": "Perl"
        case "php": "PHP"
        default: "shell"
        }
    }

    /// The command cut where one program ends and the next begins, outside quotes. A script written inline after
    /// `<<` stays with the command that reads it.
    static func segments(_ t: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var here: String?
        let chars = Array(t)
        var i = 0
        func push() {
            let s = cur.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { out.append(s) }
            cur = ""
        }
        while i < chars.count {
            let c = chars[i]
            if let end = here {
                // Inside an inline script: everything up to the line that is only its end word.
                cur.append(c)
                if c == "\n" {
                    let rest = String(chars[(i + 1)...])
                    let line = rest.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
                    if line == end {
                        i += 1 + rest.prefix { $0 != "\n" }.count
                        here = nil
                        push()
                    }
                }
                i += 1
                continue
            }
            if let q = quote {
                cur.append(c)
                if c == q, i == 0 || chars[i - 1] != "\\" { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
                cur.append(c)
            } else if c == "<", i + 1 < chars.count, chars[i + 1] == "<" {
                let word = String(chars[(i + 2)...]).prefix { $0 != "\n" }
                here = word.trimmingCharacters(in: CharacterSet(charactersIn: " -'\""))
                cur.append(c)
            } else if c == ";" || c == "\n" {
                push()
            } else if c == "&", i + 1 < chars.count, chars[i + 1] == "&" {
                push()
                i += 1
            } else if c == "|" {
                if i + 1 < chars.count, chars[i + 1] == "|" { i += 1 }
                push()
                cur = "|"
            } else {
                cur.append(c)
            }
            i += 1
        }
        push()
        return out
    }

    /// Words of one command, with quotes removed and a leading pipe dropped.
    static func split(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var open = false
        for c in s.drop(while: { $0 == "|" || $0 == " " }) {
            if let q = quote {
                if c == q { quote = nil } else { cur.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
                open = true
            } else if c == " " || c == "\t" || c == "\n" {
                if !cur.isEmpty || open { out.append(cur) }
                cur = ""
                open = false
            } else {
                cur.append(c)
            }
        }
        if !cur.isEmpty || open { out.append(cur) }
        return out
    }

    private static func isRedirect(_ w: String) -> Bool {
        w.hasPrefix(">") || w.hasPrefix("2>") || w.hasPrefix("&>") || w.hasPrefix("<") || w == "/dev/null"
    }

    /// The file a command's output is written to with `>` or `>>`, if it is a real file.
    private static func target(of raw: String) -> String? {
        guard let m = raw.firstMatch(of: /(?:^|[^0-9&>])>>?\s*([^\s;&|>]+)/) else { return nil }
        let f = String(m.1)
        return f.hasPrefix("/dev/") || f.hasPrefix("&") ? nil : f
    }

    private static func quotedPaths(_ raw: String) -> [String] {
        var seen: [String] = []
        for m in raw.matches(of: /['"]((?:~|\/)[^'"\s]{2,}\.[A-Za-z0-9]{1,6})['"]/) where !seen.contains(String(m.1)) {
            seen.append(String(m.1))
        }
        return Array(seen.prefix(3))
    }

    /// A path as a person would name it: its last part, or the folder's name.
    static func short(_ path: String) -> String {
        let p = path.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if p == "~" || p == "$HOME" { return "the home folder" }
        if p == "." { return "the current folder" }
        if p == "/" { return "the whole disk" }
        guard p.contains("/") else { return clip(p, 40) }
        let parts = p.split(separator: "/")
        guard let last = parts.last else { return p }
        return clip(String(last), 40)
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

    private static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: "files"
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }
}

extension PendingPrompt {
    /// What an approval is for, in a sentence: worked out from the command, else Hermes's own reason, else the
    /// command. Nil for anything that isn't an approval.
    public var plainWords: String? {
        guard case .approval(let command, let reason, _) = kind else { return nil }
        let s = CommandExplainer.summary(command)
        return s.isEmpty ? (reason.isEmpty ? command : reason) : s
    }
}

extension String {
    /// This text, or another when there is none.
    public func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
