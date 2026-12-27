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
        /// The other computer it happens on, when it isn't this one. Already part of the text.
        public var place: String
        public init(_ text: String, _ risk: Risk = .reads, place: String = "") {
            self.text = text
            self.risk = risk
            self.place = place
        }
    }

    private static let starts: Set<String> = [
        "rm", "mkdir", "mv", "cp", "cd", "ls", "cat", "find", "grep", "git", "python", "python3", "pip", "pip3", "npm",
        "npx", "node", "brew", "curl", "wget", "chmod", "chown", "sudo", "kill", "pkill", "killall", "open", "touch",
        "tar", "zip", "unzip", "docker", "ssh", "scp", "rsync", "launchctl", "defaults", "osascript", "echo", "sed",
    ]

    /// Whether a line is a shell command someone typed, rather than words.
    public static func looksLikeCommand(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.split(separator: " ").first.map(String.init), starts.contains(first) else { return false }
        // "open the report" is words; a command has a flag, a path or a joiner.
        return t.contains(" -") || t.contains("/") || t.contains("~") || t.contains("&&") || t.contains("|")
    }

    /// A chat or result named by a command it began with is named for what the command does instead.
    public static func readableTitle(_ s: String) -> String {
        guard looksLikeCommand(s) else { return s }
        let words = summary(s)
        return words.isEmpty ? s : words
    }

    /// One line, for an alert: "List files in jobsearch, then run a short Python script".
    public static func summary(_ command: String) -> String {
        if let s = screen(command) { return s }
        if isLabel(command) { return "" }
        let steps = explain(command)
        guard let first = steps.first else { return "" }
        var said = [first.text]
        for s in steps.dropFirst().prefix(2) {
            var t = s.text
            // "Restart the web server on example.com, then clear its cache": the place and the thing are said once.
            if !s.place.isEmpty, said.contains(where: { $0.contains(" on \(s.place)") }),
                let r = t.range(of: " on \(s.place)")
            {
                t.removeSubrange(r)
            }
            for name in Set(services.values)
            where t.contains("\(name)’s") && said.contains(where: { $0.contains(name) }) {
                t = t.replacingOccurrences(of: "\(name)’s", with: "its")
            }
            said.append(t.prefix(1).lowercased() + t.dropFirst())
        }
        let more = steps.count > 3 ? ", and \(steps.count - 3) more" : ""
        return said.joined(separator: ", then ") + more
    }

    /// Hermes writes "<terminal> (plugin approval rule)" where the command would be when a plugin is what asks. It says
    /// nothing about what would run; the plugin's own words are in the reason.
    static func isLabel(_ s: String) -> Bool {
        s.wholeMatch(of: /\s*<[\w.:\-]+> \(plugin approval rule\)\s*/) != nil
    }

    /// What Hermes asks to do on the Mac's own screen, from the line its computer_use tool writes for the approval
    /// ("computer_use: scroll down x4", "Allow computer_use to perform `type`?").
    public static func screen(_ line: String) -> String? {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let ask = "Allow computer_use to perform `"
        if s.hasPrefix(ask) {
            s = String(s.dropFirst(ask.count)).replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "? "))
        } else if s.hasPrefix("computer_use:") {
            s = String(s.dropFirst("computer_use:".count)).trimmingCharacters(in: .whitespaces)
        } else if s.hasPrefix("computer_use ") {
            s = String(s.dropFirst("computer_use ".count))
        } else {
            return nil
        }
        s = s.replacingOccurrences(of: " [FOREGROUND — briefly raises the window / changes focus]", with: "")
        let words = s.split(separator: " ", maxSplits: 1).map(String.init)
        let action = words.first ?? ""
        let rest = words.count > 1 ? words[1] : ""
        func quoted(_ x: String) -> String {
            var t = x.trimmingCharacters(in: .whitespaces)
            if t.hasSuffix("...") { t = String(t.dropLast(3)) + "…" }
            for q in ["'", "\""] where t.hasPrefix(q) {
                t.removeFirst()
                if let e = t.lastIndex(of: Character(q)) { t.removeSubrange(e...) }
            }
            return t
        }
        switch action {
        case "scroll":
            let dir = rest.split(separator: " ").first.map(String.init) ?? ""
            return ["up", "down", "left", "right"].contains(dir)
                ? "Scroll \(dir) on the screen" : "Scroll on the screen"
        case "click": return "Click on the screen"
        case "double_click": return "Double-click on the screen"
        case "right_click": return "Right-click on the screen"
        case "middle_click": return "Click on the screen"
        case "drag": return "Drag on the screen"
        case "type":
            let text = quoted(rest)
            return text.isEmpty ? "Type on the screen" : "Type “\(text)”"
        case "key":
            let keys = quoted(rest)
            return keys.isEmpty ? "Press keys" : "Press \(keys)"
        case "set_value": return "Choose an option on the screen"
        case "focus":
            let app = quoted(rest.replacingOccurrences(of: " (raise)", with: ""))
            return app.isEmpty ? "Switch apps" : "Switch to \(app)"
        case "focus_app": return "Switch apps"
        case "wait": return "Wait for the page"
        case "capture": return "Look at the screen"
        default: return "Use the screen"
        }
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
                case "delete": return [Step(deleting([String(m.2)], deep: false), .removes)]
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
            if let (script, lang) = script(in: raw, words: words) {
                let found = ScriptReader.steps(script, language: lang)
                let steps =
                    found.isEmpty
                    ? [Step("Run a short \(lang) script that only works something out and prints it")] : found
                for s in steps where !out.contains(s) { out.append(s) }
                continue
            }
            if let there = remote(words, raw: raw) {
                for s in there where !out.contains(s) { out.append(s) }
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

    // MARK: Scripts

    /// A script written into the command itself, and its language: after `<<`, or after `-c` or `-e`. Hermes asks about
    /// a script of its own the same way, as `execute_code <<'PY'`.
    private static func script(in raw: String, words: [String]) -> (String, String)? {
        let words = words.drop { ["sudo", "nohup", "time", "exec", "command", "env", "nice"].contains($0) }
        let name = words.first.map { String($0.split(separator: "/").last ?? "") } ?? ""
        let own = ["execute_code", "browser_exec"].contains(name)
        guard own || ["python", "python3", "node", "deno", "bun"].contains(name) else { return nil }
        let lang = own ? "Python" : language(name)
        if let r = raw.range(of: "<<") {
            let after = raw[r.upperBound...]
            guard let start = after.firstIndex(of: "\n") else { return nil }
            let end = after[..<start].trimmingCharacters(in: CharacterSet(charactersIn: " -'\""))
            var lines = after[after.index(after: start)...].split(separator: "\n", omittingEmptySubsequences: false)
            if lines.last.map({ $0.trimmingCharacters(in: .whitespaces) }) == end { lines.removeLast() }
            return (lines.joined(separator: "\n"), lang)
        }
        guard let i = words.firstIndex(where: { ["-c", "-e", "--eval"].contains($0) }), i + 1 < words.endIndex else {
            return nil
        }
        // From the command's own text: splitting it into words dropped the quotes inside the script.
        guard let flag = raw.range(of: #"\s(?:-c|-e|--eval)\s+"#, options: .regularExpression) else { return nil }
        var s = String(raw[flag.upperBound...])
        if let q = s.first, q == "\"" || q == "'", let close = s.lastIndex(of: q), close > s.startIndex {
            s = String(s[s.index(after: s.startIndex)..<close])
        }
        return (s.replacingOccurrences(of: "\\\"", with: "\""), lang)
    }

    /// What Hermes wrote at the top of the script about what it is for.
    public static func purpose(_ command: String) -> String? {
        for raw in segments(command.trimmingCharacters(in: .whitespacesAndNewlines)) {
            if let (s, _) = script(in: raw, words: split(raw)), let p = ScriptReader.purpose(s) { return p }
        }
        return nil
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
            let deep =
                name == "rmdir"
                || words.dropFirst().contains {
                    $0 == "--recursive"
                        || (!$0.hasPrefix("--") && $0.hasPrefix("-") && ($0.contains("r") || $0.contains("R")))
                }
            s = Step(deleting(Array(args), deep: deep), .removes)
        case "mv": s = Step("Move \(first) to \(last)", .changes)
        case "cp", "rsync", "ditto", "scp":
            s = Step("Copy \(args.first.map(copied) ?? "") to \(args.last.map(copied) ?? "")", .changes)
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
        case "systemctl", "service":
            s = service(name, Array(args))
        case "launchctl", "defaults", "crontab", "networksetup", "pmset", "scutil":
            let reads = ["read", "list", "print", "status", "-l"].contains(args.first ?? flags)
            s = Step(
                reads ? "Read a system setting (\(name))" : "Change a system setting (\(name))",
                reads ? .reads : .changes)
        case "ssh", "sftp":
            s = Step(args.first.map { "Connect to \(computer($0))" } ?? "Connect to another computer", .changes)
        case "hermes": s = Step("Run Hermes itself (\(args.prefix(2).joined(separator: " ")))", .changes)
        case "sqlite3", "psql", "mysql":
            let edits = raw.range(of: #"(?i)\b(insert|update|delete|drop|alter)\b"#, options: .regularExpression) != nil
            s = Step(edits ? "Change the database \(first)" : "Read the database \(first)", edits ? .changes : .reads)
        default: s = Step("Run \(name)" + (first.isEmpty ? "" : " on \(first)"), .changes)
        }
        guard var made = s else { return nil }
        // Starting and stopping services always needs the administrator, so saying it adds nothing.
        if admin, !["systemctl", "service"].contains(name) {
            made = Step(made.text + ", as the computer’s administrator", max(made.risk, .changes))
        }
        return made
    }

    // MARK: Another computer

    /// `ssh host 'command'`: what the command does there, with that computer's name on each step.
    private static func remote(_ all: [String], raw: String) -> [Step]? {
        let words = Array(all.drop { ["sudo", "nohup", "time", "exec", "command", "env", "nice"].contains($0) })
        guard let first = words.first, first.split(separator: "/").last == "ssh" else { return nil }
        let valued: Set<String> = [
            "-b", "-c", "-D", "-E", "-e", "-F", "-I", "-i", "-J", "-L", "-l", "-m", "-O", "-o", "-p", "-Q", "-R", "-S",
            "-W", "-w",
        ]
        var i = 1
        while i < words.count, words[i].hasPrefix("-") { i += valued.contains(words[i]) ? 2 : 1 }
        guard i < words.count else { return [Step("Connect to another computer", .changes)] }
        let host = computer(words[i])
        var rest = Array(words[(i + 1)...])
        // A script written inline after `<<` is what runs there.
        if let h = rest.firstIndex(where: { $0.hasPrefix("<<") }) {
            let end = rest[h].trimmingCharacters(in: CharacterSet(charactersIn: "<-'\" "))
            rest = Array(rest[..<h])
            if rest.isEmpty || ["bash", "sh", "zsh"].contains(rest[0]) {
                let body = raw.split(separator: "\n").dropFirst().filter {
                    $0.trimmingCharacters(in: .whitespaces) != end
                }
                rest = [body.joined(separator: "\n")]
            }
        }
        let command = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return [Step("Connect to \(host)", .changes)] }
        let there = explain(command)
        guard !there.isEmpty else { return [Step("Run a command on \(host)", .changes)] }
        return there.map { s in
            var t = s.text
            if let r = t.range(of: ", as the computer’s administrator") {
                t.replaceSubrange(r, with: " on \(host), as its administrator")
            } else if let r = t.range(of: ", saving the result to") {
                t.insert(contentsOf: " on \(host)", at: r.lowerBound)
            } else {
                t += " on \(host)"
            }
            return Step(t, s.risk, place: host)
        }
    }

    /// "deploy@example.com" as "example.com".
    private static func computer(_ w: String) -> String {
        var h = w.split(separator: "@").last.map(String.init) ?? w
        if let colon = h.firstIndex(of: ":") { h = String(h[..<colon]) }
        return h.isEmpty ? "another computer" : clip(h, 40)
    }

    /// One end of a copy, which may be on another computer: "deploy@example.com:/var/www/" as "www on example.com".
    private static func copied(_ w: String) -> String {
        guard !w.hasPrefix("/"), !w.hasPrefix("~"),
            let m = w.wholeMatch(of: /(?:[^@\/\s]+@)?([A-Za-z0-9][A-Za-z0-9.\-]*):(.*)/)
        else { return short(w) }
        let path = String(m.2)
        return "\(path.isEmpty ? "the home folder" : short(path)) on \(clip(String(m.1), 40))"
    }

    // MARK: Services

    /// What a service is for, when its name says: nginx is the web server.
    static let services: [String: String] = [
        "nginx": "the web server", "apache2": "the web server", "httpd": "the web server", "caddy": "the web server",
        "lighttpd": "the web server", "mysql": "the database", "mysqld": "the database", "mariadb": "the database",
        "postgresql": "the database", "postgres": "the database", "mongod": "the database", "mongodb": "the database",
        "redis": "Redis", "redis-server": "Redis", "docker": "Docker", "cron": "the scheduler",
        "crond": "the scheduler",
    ]

    private static func serviceName(_ unit: String) -> String {
        var u = unit
        if u.hasSuffix(".service") { u.removeLast(".service".count) }
        let base = String(u.split(separator: "@").first ?? Substring(u))
        return services[base.lowercased()] ?? clip(u, 40)
    }

    /// `systemctl restart nginx`, or `service nginx restart`.
    private static func service(_ tool: String, _ words: [String]) -> Step {
        var a = words
        if tool == "service", a.count >= 2 { a = [a[1], a[0]] + a.dropFirst(2) }
        let verb = a.first ?? ""
        let names = a.dropFirst().map(serviceName)
        let them = names.isEmpty ? "" : list(names)
        switch verb {
        case "restart", "try-restart", "reload-or-restart", "condrestart", "force-reload":
            return Step(them.isEmpty ? "Restart a system service" : "Restart \(them)", .changes)
        case "reload":
            return Step(
                names.count == 1 ? "Reload \(them)’s settings" : "Reload the settings of \(them.ifEmpty("a service"))",
                .changes)
        case "start": return Step("Start \(them.ifEmpty("a system service"))", .changes)
        case "stop", "kill": return Step("Stop \(them.ifEmpty("a system service"))", .changes)
        case "enable": return Step("Turn on \(them.ifEmpty("a system service")) at startup", .changes)
        case "disable": return Step("Turn off \(them.ifEmpty("a system service")) at startup", .changes)
        case "mask": return Step("Block \(them.ifEmpty("a system service")) from starting", .changes)
        case "status", "is-active", "is-enabled", "is-failed", "show", "cat", "list-units", "list-unit-files",
            "list-timers", "":
            return Step(them.isEmpty ? "Check the system’s services" : "Check \(them)")
        case "daemon-reload": return Step("Reload the list of system services", .changes)
        case "reboot": return Step("Restart the computer", .changes)
        case "poweroff", "halt": return Step("Turn off the computer", .changes)
        default: return Step("Change a system setting (\(tool))", .changes)
        }
    }

    // MARK: Deleting

    /// "Delete the duplicate-pdfs folder in Downloads": what goes, and the folder it is in.
    static func deleting(_ paths: [String], deep: Bool) -> String {
        let all = paths.map { spot($0, deep: deep) }
        guard let one = all.first else { return "Delete files" }
        if all.count == 1 { return one.sentence }
        if let f = one.folder, all.allSatisfy({ $0.folder == f }) {
            return "Delete \(list(all.map(\.name))) in \(f)"
        }
        return "Delete \(list(all.map(\.named)))"
    }

    private struct Spot {
        var name: String, folder: String?, sentence: String
        var named: String { folder.map { "\(name) in \($0)" } ?? name }
    }

    private static func spot(_ path: String, deep: Bool) -> Spot {
        var p = path.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        var contents = false
        if p == "*" {
            return Spot(name: "everything", folder: nil, sentence: "Delete everything in the current folder")
        }
        if p.hasSuffix("/*") {
            contents = true
            p.removeLast(2)
        }
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        let parts = p.split(separator: "/").map(String.init)
        guard let last = parts.last, !["~", "$HOME", "."].contains(p) else {
            let n = short(p.isEmpty ? "/" : p)
            return Spot(name: n, folder: nil, sentence: contents ? "Empty \(n)" : "Delete \(n)")
        }
        let folder = folderName(Array(parts.dropLast()), absolute: p.hasPrefix("/"))
        let place = folder.map { " in \($0)" } ?? ""

        // A cache: what matters is whose it is.
        let caches: Set<String> = ["cache", ".cache", "caches"]
        if contents || deep || caches.contains(last.lowercased()),
            let c = parts.lastIndex(where: { caches.contains($0.lowercased()) })
        {
            let owner = c + 1 < parts.count ? parts[c + 1] : (c > 0 ? parts[c - 1] : "")
            let name: String
            if let s = services[owner.lowercased()] {
                name = "\(s)’s cache"
            } else if owner.isEmpty || ["~", "$HOME", "Library", "var", "private", "tmp"].contains(owner) {
                name = "the cache"
            } else {
                name = "the \(clip(owner, 30)) cache"
            }
            return Spot(name: name, folder: nil, sentence: "Clear \(name)")
        }
        if last.hasPrefix("*."), last.count > 2 {
            let name = "the \(last.dropFirst()) files"
            return Spot(
                name: name, folder: folder,
                sentence: "Delete \(name)" + (place.isEmpty ? " in the current folder" : place))
        }
        let n = clip(last, 40)
        if contents { return Spot(name: n, folder: folder, sentence: "Empty the \(n) folder" + place) }
        if deep, !last.dropFirst().contains(".") {
            return Spot(name: n, folder: folder, sentence: "Delete the \(n) folder" + place)
        }
        return Spot(name: n, folder: folder, sentence: "Delete \(n)" + place)
    }

    /// The folder something is in, as a person would name it. Nil when it says nothing.
    private static func folderName(_ up: [String], absolute: Bool) -> String? {
        guard let parent = up.last, parent != "." else { return nil }
        if up == ["~"] || up == ["$HOME"] { return "the home folder" }
        if absolute, up.count == 2, ["Users", "home"].contains(up[0]) { return "the home folder" }
        if absolute, ["tmp", "private/tmp", "var/tmp", "private/var/tmp"].contains(up.joined(separator: "/")) {
            return "temporary files"
        }
        if absolute, up.count == 1 { return "/" + clip(parent, 30) }
        return clip(parent, 40)
    }

    // MARK: What an approval covers

    /// What "Always allow this" lets through from then on, in words: Hermes remembers the kind of command it
    /// flagged, not this one command. Empty when the kind isn't one this knows.
    public static func covers(_ reason: String) -> String {
        let r = reason.lowercased()
        let kinds: [(String, String)] = [
            ("recursive delete", "deleting folders and everything in them"),
            ("delete in root path", "deleting files anywhere on the disk"),
            ("find -delete", "deleting the files a search finds"),
            ("find -exec", "deleting the files a search finds"),
            ("xargs with rm", "deleting the files a search finds"),
            ("stop/restart system service", "stopping or restarting system services"),
            ("pipe remote content", "running scripts from the internet"),
            ("execute remote", "running scripts from the internet"),
            ("execute_code script", "running scripts it writes"),
            ("browser_exec script", "running scripts it writes"),
            ("script execution via", "running scripts written into a command"),
            ("shell execution via heredoc", "running scripts written into a command"),
            ("git force push", "overwriting history on a Git server"),
            ("git reset --hard", "throwing away unsaved changes in Git"),
            ("git clean", "deleting files Git doesn’t keep track of"),
            ("git branch force delete", "deleting Git branches"),
            ("package manager uninstall", "uninstalling software"),
            ("force kill", "force stopping programs"),
            ("kill all processes", "stopping every program"),
            ("container lifecycle", "stopping or restarting containers"),
            ("container destruction", "deleting containers"),
            ("volume data destruction", "deleting the data containers keep"),
            ("writable", "letting anyone change files"),
            ("shutdown/reboot", "shutting down or restarting the computer"),
            ("poweroff/reboot", "shutting down or restarting the computer"),
            ("overwrite system", "changing system files"),
            ("system config", "changing system files"),
            ("sensitive credential", "changing sign-in keys and shell settings"),
            ("project env/config", "changing a project’s settings file"),
            ("hermes config", "changing Hermes’s own settings"),
            ("hermes update", "updating Hermes, which stops its running work"),
            ("hermes gateway", "restarting Hermes, which stops its running work"),
            ("format", "erasing a disk"),
            ("block device", "writing straight to a disk"),
        ]
        guard !r.isEmpty else { return "" }
        var found: [String] = []
        for (key, words) in kinds where r.contains(key) && !found.contains(words) { found.append(words) }
        return found.prefix(2).joined(separator: " and ")
    }

    /// The line under the steps: why Hermes stopped to ask.
    public static func askedBecause(_ reason: String) -> String {
        if reason.hasPrefix("execute_code") || reason.hasPrefix("browser_exec") {
            return "Hermes asks before running a script it wrote, because a script can change files and start programs."
        }
        let c = covers(reason)
        if !c.isEmpty { return "Hermes asks before \(c)." }
        return reason.isEmpty ? "" : "Hermes stopped to ask because: \(reason)"
    }

    private static func kind(_ reason: String) -> String {
        let c = covers(reason)
        if !c.isEmpty { return c }
        return reason.isEmpty ? "commands like this one" : "anything it flags as “\(clip(reason, 60))”"
    }

    /// What "Always allow this" covers, said before it is chosen.
    public static func alwaysAllows(_ reason: String) -> String {
        "Hermes won’t ask again before \(kind(reason)), in any chat or automation."
    }

    /// What "Allow for this chat" covers.
    public static func allowsInChat(_ reason: String) -> String {
        "Hermes won’t ask again in this chat before \(kind(reason))."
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

    private var reason: String? {
        guard case .approval(_, let reason, _) = kind else { return nil }
        return reason
    }

    /// Why Hermes stopped to ask, in words.
    public var reasonWords: String { reason.map(CommandExplainer.askedBecause) ?? "" }
    /// What "Always allow this" would let through from then on.
    public var alwaysWords: String { reason.map(CommandExplainer.alwaysAllows) ?? "" }
    /// What "Allow for this chat" would let through.
    public var chatWords: String { reason.map(CommandExplainer.allowsInChat) ?? "" }
}

extension String {
    /// This text, or another when there is none.
    public func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
