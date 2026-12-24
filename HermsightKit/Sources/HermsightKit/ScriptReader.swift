import Foundation

/// Reads a short script the way someone who codes would skim it: which sites it talks to, what it opens, changes and
/// deletes, and which programs it starts. For a person deciding whether to allow it, "Run a short Python script" says
/// nothing they can decide on.
///
/// It sees only what is written out. A name built while the script runs, or code hidden in a string, is said to be
/// unknown and never guessed.
enum ScriptReader {
    typealias Step = CommandExplainer.Step

    static func steps(_ script: String, language: String) -> [Step] {
        let code = withoutComments(script)
        let names = names(code)
        var reads: [String] = []
        var writes: [String] = []
        var removes: [String] = []
        var gets: [String] = []
        var sends: [String] = []
        var out: [Step] = []
        var unknown = false

        func add(_ s: String, to list: inout [String]) { if !s.isEmpty, !list.contains(s) { list.append(s) } }
        func file(_ args: String) -> String {
            guard let p = literal(args, names) else { return "" }
            return p.contains("://") ? "" : CommandExplainer.short(p)
        }
        func each(_ pattern: String, _ body: (_ args: String, _ whole: String, _ before: String) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            for m in re.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                guard let r = Range(m.range, in: code) else { continue }
                let line = code[..<r.lowerBound].split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
                body(arguments(code[r.upperBound...]), String(code[r]), String(line))
            }
        }

        // Files.
        each(#"(?<![\w.])open\("#) { args, _, _ in
            let parts = top(args)
            let mode =
                parts.dropFirst().compactMap { p -> String? in
                    let t = p.replacingOccurrences(of: "mode=", with: "").trimmingCharacters(in: .whitespaces)
                    return t.wholeMatch(of: /['"]([rwaxbt+]{1,3})['"]/).map { String($0.1) }
                }.first ?? "r"
            let f = file(parts.first ?? "")
            let changes = mode.contains { "wax+".contains($0) }
            if f.isEmpty {
                unknown = true
                if changes { add("a file", to: &writes) }
            } else if changes {
                add(f, to: &writes)
            } else {
                add(f, to: &reads)
            }
        }
        each(#"\.(?:write_text|write_bytes|touch)\("#) { _, _, before in
            add(owner(before, names).ifEmpty("a file"), to: &writes)
        }
        each(#"\.(?:read_text|read_bytes)\("#) { _, _, before in add(owner(before, names), to: &reads) }
        each(#"\bread_(?:csv|json|excel|parquet)\("#) { args, _, _ in add(file(args), to: &reads) }
        each(#"\.to_(?:csv|json|excel|parquet)\("#) { args, _, _ in add(file(args).ifEmpty("a file"), to: &writes) }
        each(#"\b(?:readFileSync|readFile)\("#) { args, _, _ in add(file(args), to: &reads) }
        each(#"\b(?:writeFileSync|writeFile|appendFileSync|appendFile)\("#) { args, _, _ in
            add(file(args).ifEmpty("a file"), to: &writes)
        }
        each(#"\bos\.(?:listdir|walk|scandir)\(|\bglob\.i?glob\("#) { args, _, _ in
            let f = file(args)
            if !f.isEmpty { out.append(Step("Look through \(f.contains("*") ? "files named \(f)" : f)")) }
        }
        each(#"\bshutil\.(?:copy|copy2|copyfile|copytree|move)\(|\bos\.(?:rename|replace)\("#) { args, whole, _ in
            let p = top(args).map(file)
            let moving = !whole.contains("copy")
            let from = (p.first ?? "").ifEmpty("a file")
            let to = (p.dropFirst().first ?? "").ifEmpty("another place")
            out.append(Step("\(moving ? "Move" : "Copy") \(from) to \(to)", .changes))
        }
        each(#"\bos\.(?:makedirs|mkdir)\("#) { args, _, _ in
            let f = file(args)
            out.append(Step(f.isEmpty ? "Create a folder" : "Create the folder \(f)", .changes))
        }

        // Deleting.
        each(#"\bos\.(?:remove|unlink|rmdir|removedirs)\(|\b(?:unlinkSync|rmSync|rmdirSync)\("#) { args, _, _ in
            add(file(args).ifEmpty("files it picks while it runs"), to: &removes)
        }
        each(#"\brmtree\("#) { args, _, _ in
            let f = file(args)
            add(f.isEmpty ? "a folder it picks while it runs" : "the folder \(f) and everything in it", to: &removes)
        }
        each(#"\.(?:unlink|rmdir)\("#) { _, _, before in
            guard !before.hasSuffix("os") else { return }
            add(owner(before, names).ifEmpty("files it picks while it runs"), to: &removes)
        }

        // The internet.
        each(
            #"\b(?:requests|httpx|session|client|s)\.(?:post|put|patch|delete)\(|\baxios\.(?:post|put|patch|delete)\("#
        ) {
            args, _, _ in
            add(host(args, names).ifEmpty("a site it picks while it runs"), to: &sends)
        }
        each(
            #"\b(?:requests|httpx|session|client|axios)\.(?:get|head)\(|\burlopen\(|\burlretrieve\(|\bRequest\(|(?<![\w.])fetch\("#
        ) { args, _, _ in
            let h = host(args, names).ifEmpty(
                args.contains("://") || !args.isEmpty ? "sites it picks while it runs" : "")
            if args.range(of: #"method\s*[:=]\s*['"](?:POST|PUT|PATCH|DELETE)"#, options: .regularExpression) != nil
                || args.contains("data=")
            {
                add(h, to: &sends)
            } else {
                add(h, to: &gets)
            }
        }
        // `urlopen(req)` after `Request("https://…")` is the same visit.
        if gets.count + sends.count > 1 { gets.removeAll { $0 == "sites it picks while it runs" } }
        // A list of addresses gone through in a loop: they are written out, so they can be named.
        if gets == ["sites it picks while it runs"] {
            let all = code.matches(of: /https?:\/\/([A-Za-z0-9.-]+)/).map { site(String($0.1)) }
            if !all.isEmpty { gets = all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        }
        if code.contains("smtplib") { out.append(Step("Send email", .changes)) }

        // Hermes's own tools, called from a script.
        each(#"(?<![\w.])web_search\("#) { args, _, _ in
            out.append(Step(literal(args, names).map { "Search the web for “\(clip($0, 50))”" } ?? "Search the web"))
        }
        each(#"(?<![\w.])web_extract\("#) { args, _, _ in add(host(args, names).ifEmpty("web pages"), to: &gets) }
        each(#"(?<![\w.])read_file\("#) { args, _, _ in add(file(args), to: &reads) }
        each(#"(?<![\w.])(?:write_file|patch)\("#) { args, _, _ in add(file(args).ifEmpty("a file"), to: &writes) }

        // Other programs. A command written out is explained like any other.
        each(
            #"\bsubprocess\.(?:run|call|check_call|check_output|Popen)\(|\bos\.(?:system|popen)\(|(?<![\w.])terminal\(|\b(?:execSync|exec|spawn|spawnSync)\("#
        ) { args, whole, before in
            // JavaScript's `pattern.exec(text)` runs nothing.
            if whole.hasPrefix("exec("), language != "JavaScript" || before.hasSuffix(".") { return }
            let inner = command(args, names)
            let s = inner.isEmpty ? [] : CommandExplainer.explain(inner)
            if s.isEmpty {
                let name = inner.split(separator: " ").first.map { CommandExplainer.short(String($0)) } ?? ""
                out.append(Step(name.isEmpty ? "Start other programs" : "Run \(name)", .changes))
            } else {
                out += s
            }
        }
        if code.contains("sqlite3.connect(") {
            let edits =
                code.range(
                    of: #"(?i)\b(insert into|update \w+ set|delete from|drop table|alter table)\b"#,
                    options: .regularExpression)
                != nil
            each(#"\bsqlite3\.connect\("#) { args, _, _ in
                let f = file(args)
                let what = f.isEmpty ? "a database" : "the database \(f)"
                out.append(Step(edits ? "Change \(what)" : "Read \(what)", edits ? .changes : .reads))
            }
        }

        var all: [Step] = []
        if !gets.isEmpty { all.append(Step("Get pages from \(list(gets))")) }
        if !sends.isEmpty { all.append(Step("Send information to \(list(sends))", .changes)) }
        // A file it also writes is said once, as a change.
        let only = reads.filter { !writes.contains($0) }
        if !only.isEmpty { all.append(Step("Read \(list(only))")) }
        all += out
        if !writes.isEmpty { all.append(Step("Write to \(list(writes))", .changes)) }
        if !removes.isEmpty { all.append(Step("Delete \(list(removes))", .removes)) }
        if hidden(code, language) {
            all.append(Step("Run code that is hidden inside the script, so what it does can’t be told", .removes))
        } else if unknown, all.isEmpty {
            all.append(Step("Open files it picks while it runs"))
        }
        return all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// What the script says it is for, in the words of whoever wrote it: its opening comment or description.
    static func purpose(_ script: String) -> String? {
        for raw in script.split(separator: "\n").prefix(12) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            var said: Substring?
            for mark in ["\"\"\"", "'''", "# ", "// "] where line.hasPrefix(mark) { said = line.dropFirst(mark.count) }
            guard var s = said.map(String.init) else { continue }
            s = s.replacingOccurrences(of: "\"\"\"", with: "").replacingOccurrences(of: "'''", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -=*#:"))
            // Words, not a divider, a switched-off line of code or a note to an editor.
            guard s.count >= 8, s.contains(" "), !s.contains("("), !s.contains(" = "), !s.hasPrefix("!"),
                !s.lowercased().contains("coding")
            else { continue }
            return s.prefix(1).uppercased() + clip(s, 120).dropFirst()
        }
        return nil
    }

    // MARK: Reading

    /// `eval` of something fetched or decoded: the script's own text no longer says what it does.
    private static func hidden(_ code: String, _ language: String) -> Bool {
        let run = #"(?<![\w.])(?:eval|exec|Function)\("#
        guard code.range(of: run, options: .regularExpression) != nil else { return false }
        return language != "JavaScript" || code.contains("eval(") || code.contains("Function(")
    }

    private static func withoutComments(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false)
            .filter {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("#") && !t.hasPrefix("//")
            }
            .joined(separator: "\n")
    }

    /// Names given a text once, so `open(OUT)` can be read as the file it is.
    private static func names(_ code: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in code.split(whereSeparator: { $0 == "\n" || $0 == ";" }) {
            guard
                let m = line.firstMatch(
                    of: /^\s*(?:const |let |var )?([A-Za-z_]\w*)\s*=\s*(?:[\w.]+\()*[rbf]?['"]([^'"]+)['"]/)
            else { continue }
            // What another program or page gives back isn't the text it was asked with.
            if line.contains(/=\s*(?:open|requests|urllib|subprocess|terminal|web_|re\.|json)/) { continue }
            out[String(m.1)] = String(m.2)
        }
        return out
    }

    /// Everything up to the bracket that closes this call.
    private static func arguments(_ s: Substring) -> String {
        var depth = 1
        var quote: Character?
        var out = ""
        for c in s.prefix(4000) {
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if "([{".contains(c) {
                depth += 1
            } else if ")]}".contains(c) {
                depth -= 1
                if depth == 0 { return out }
            }
            out.append(c)
        }
        return out
    }

    /// The arguments one by one.
    private static func top(_ args: String) -> [String] {
        var out = [""]
        var depth = 0
        var quote: Character?
        for c in args {
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if "([{".contains(c) {
                depth += 1
            } else if ")]}".contains(c) {
                depth -= 1
            } else if c == ",", depth == 0 {
                out.append("")
                continue
            }
            out[out.count - 1].append(c)
        }
        return out
    }

    /// The text an argument stands for: written out, or a name given one earlier.
    private static func literal(_ arg: String, _ names: [String: String]) -> String? {
        let a = top(arg).first ?? arg
        if let m = a.firstMatch(of: /['"]([^'"]+)['"]/) {
            let s = String(m.1)
            // A name filled in while it runs can't be known; the part before it still says where.
            return s.contains("{") ? nil : s
        }
        let id = a.trimmingCharacters(in: .whitespaces)
        if let s = names[id] { return s }
        return a.matches(of: /[A-Za-z_]\w*/).lazy.compactMap { names[String($0.0)] }.first
    }

    /// The file a method is called on: `Path("a.txt").read_text()`, `out.unlink()`.
    private static func owner(_ before: String, _ names: [String: String]) -> String {
        if let m = before.matches(of: /Path\(\s*[rf]?['"]([^'"{]+)['"]\s*\)/).last {
            return CommandExplainer.short(String(m.1))
        }
        guard let m = before.firstMatch(of: /([A-Za-z_]\w*)$/), let p = names[String(m.1)] else { return "" }
        return CommandExplainer.short(p)
    }

    private static func host(_ args: String, _ names: [String: String]) -> String {
        let first = top(args).first ?? args
        let text =
            first.contains("://")
            ? first : names.first { first.contains($0.key) && $0.value.contains("://") }?.value ?? ""
        guard let m = text.firstMatch(of: /https?:\/\/([A-Za-z0-9.-]+)/) else { return "" }
        return site(String(m.1))
    }

    private static func site(_ host: String) -> String {
        if ["localhost", "127.0.0.1", "0.0.0.0"].contains(host) { return "a program on this computer" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// `["git", "push"]` or `"git push"`.
    private static func command(_ args: String, _ names: [String: String]) -> String {
        let first = (top(args).first ?? "").trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("[") {
            return first.matches(of: /['"]([^'"]*)['"]/).map { String($0.1) }.joined(separator: " ")
        }
        return literal(first, names) ?? ""
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

    private static func list(_ n: [String]) -> String {
        switch n.count {
        case 1: n[0]
        case 2: "\(n[0]) and \(n[1])"
        case 3: "\(n[0]), \(n[1]) and \(n[2])"
        default: "\(n[0]), \(n[1]) and \(n.count - 2) more"
        }
    }
}
