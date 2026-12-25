import Foundation

/// What a stretch of code is, so the app can colour it.
public enum CodeTint: Sendable, Equatable {
    case keyword, string, comment, number, type, added, removed, section
}

/// A small colouring pass for the code in a reply. It never fails: what it doesn't know stays plain.
public enum Highlight {
    public struct Span: Sendable, Equatable {
        public let range: Range<String.Index>
        public let tint: CodeTint
    }

    /// Long listings stay plain: colouring them on every streamed word would cost more than it gives.
    public static let limit = 24_000

    public static func spans(_ code: String, language: String) -> [Span] {
        guard code.utf8.count <= limit else { return [] }
        let name = language.lowercased()
        if name == "diff" || name == "patch" { return diff(code) }
        guard let g = grammar(name) else { return [] }
        return scan(code, g)
    }

    // MARK: Languages

    struct Grammar {
        var line: [String] = []
        var block: (open: String, close: String)?
        var quotes: Set<Character> = ["\"", "'"]
        var triple = false
        var keywords: Set<String> = []
        var typesByCapital = false
        var foldCase = false
    }

    static func grammar(_ name: String) -> Grammar? {
        switch name {
        case "swift":
            return c(swift, capital: true)
        case "js", "javascript", "jsx", "ts", "typescript", "tsx", "mjs":
            return c(script, capital: true, quotes: ["\"", "'", "`"])
        case "java", "kotlin", "kt", "c", "h", "cpp", "c++", "cc", "hpp", "cs", "csharp", "objc", "objective-c", "dart",
            "scala", "php":
            return c(curly, capital: true)
        case "go", "golang":
            return c(go, capital: true, quotes: ["\"", "'", "`"])
        case "rust", "rs":
            // A lone quote is a lifetime far more often than a character.
            return c(rust, capital: true, quotes: ["\""])
        case "py", "python":
            return Grammar(line: ["#"], triple: true, keywords: python, typesByCapital: true)
        case "sh", "bash", "zsh", "shell", "console", "fish":
            return Grammar(line: ["#"], keywords: shell)
        case "rb", "ruby":
            return Grammar(line: ["#"], keywords: ruby, typesByCapital: true)
        case "yaml", "yml", "toml", "ini", "conf", "dockerfile", "makefile", "env", "properties":
            return Grammar(line: ["#"], keywords: ["true", "false", "null", "yes", "no", "on", "off"])
        case "json", "jsonc", "json5":
            return Grammar(line: ["//"], block: ("/*", "*/"), quotes: ["\""], keywords: ["true", "false", "null"])
        case "sql", "sqlite", "postgres", "postgresql", "mysql":
            return Grammar(line: ["--"], block: ("/*", "*/"), keywords: sql, foldCase: true)
        case "lua":
            return Grammar(line: ["--"], keywords: lua)
        default:
            return nil
        }
    }

    private static func c(_ words: Set<String>, capital: Bool, quotes: Set<Character> = ["\"", "'"]) -> Grammar {
        Grammar(line: ["//"], block: ("/*", "*/"), quotes: quotes, keywords: words, typesByCapital: capital)
    }

    private static let swift: Set<String> = [
        "actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch", "class", "continue",
        "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "final",
        "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "let", "mutating", "nil",
        "nonisolated", "open", "operator", "override", "private", "protocol", "public", "repeat", "rethrows", "return",
        "self", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true", "try",
        "typealias", "var", "weak", "where", "while",
    ]
    private static let script: Set<String> = [
        "abstract", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
        "declare", "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for", "from",
        "function", "if", "implements", "import", "in", "instanceof", "interface", "let", "new", "null", "of",
        "private", "protected", "public", "readonly", "return", "static", "super", "switch", "this", "throw", "true",
        "try", "type", "typeof", "undefined", "var", "void", "while", "yield",
    ]
    private static let curly: Set<String> = [
        "abstract", "auto", "bool", "boolean", "break", "byte", "case", "catch", "char", "class", "const", "continue",
        "default", "delete", "do", "double", "echo", "else", "enum", "extends", "extern", "false", "final", "finally",
        "float", "for", "fun", "function", "if", "implements", "import", "include", "inline", "int", "interface",
        "internal", "long", "namespace", "new", "null", "nullptr", "object", "override", "package", "private",
        "protected", "public", "return", "short", "signed", "sizeof", "static", "struct", "super", "switch",
        "template", "this", "throw", "throws", "true", "try", "typedef", "union", "unsigned", "using", "val", "var",
        "virtual", "void", "volatile", "when", "while",
    ]
    private static let go: Set<String> = [
        "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "false", "for",
        "func", "go", "goto", "if", "import", "interface", "map", "nil", "package", "range", "return", "select",
        "struct", "switch", "true", "type", "var",
    ]
    private static let rust: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false", "fn",
        "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self",
        "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while",
    ]
    private static let python: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del",
        "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "match",
        "nonlocal", "not", "or", "pass", "raise", "return", "self", "try", "while", "with", "yield",
    ]
    private static let shell: Set<String> = [
        "case", "do", "done", "elif", "else", "esac", "exit", "export", "fi", "for", "function", "if", "in", "local",
        "return", "set", "then", "unset", "until", "while",
    ]
    private static let ruby: Set<String> = [
        "begin", "break", "case", "class", "def", "do", "else", "elsif", "end", "ensure", "false", "for", "if", "in",
        "module", "next", "nil", "not", "or", "require", "rescue", "return", "self", "super", "then", "true", "unless",
        "until", "when", "while", "yield",
    ]
    private static let sql: Set<String> = [
        "add", "all", "alter", "and", "as", "asc", "begin", "between", "by", "case", "commit", "create", "delete",
        "desc", "distinct", "drop", "else", "end", "exists", "from", "group", "having", "in", "index", "inner",
        "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null", "on", "or", "order", "outer",
        "primary", "right", "rollback", "select", "set", "table", "then", "union", "update", "values", "when", "where",
        "with",
    ]
    private static let lua: Set<String> = [
        "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "if", "in", "local", "nil", "not",
        "or", "repeat", "return", "then", "true", "until", "while",
    ]

    // MARK: Reading

    static func scan(_ code: String, _ g: Grammar) -> [Span] {
        var out: [Span] = []
        var i = code.startIndex
        let end = code.endIndex
        func starts(_ s: String, at i: String.Index) -> Bool { code[i...].hasPrefix(s) }

        while i < end {
            let ch = code[i]
            if let b = g.block, starts(b.open, at: i) {
                let from = code.index(i, offsetBy: b.open.count)
                let stop = code.range(of: b.close, range: from..<end)?.upperBound ?? end
                out.append(Span(range: i..<stop, tint: .comment))
                i = stop
            } else if g.line.contains(where: { starts($0, at: i) }) {
                let stop = code[i...].firstIndex(where: \.isNewline) ?? end
                out.append(Span(range: i..<stop, tint: .comment))
                i = stop
            } else if g.quotes.contains(ch) {
                let stop = closing(code, ch, i, triple: g.triple)
                out.append(Span(range: i..<stop, tint: .string))
                i = stop
            } else if ch.isNumber, ch.isASCII {
                var j = code.index(after: i)
                while j < end, code[j].isASCII, code[j].isLetter || code[j].isNumber || code[j] == "." || code[j] == "_"
                {
                    j = code.index(after: j)
                }
                out.append(Span(range: i..<j, tint: .number))
                i = j
            } else if ch.isLetter || ch == "_" {
                var j = code.index(after: i)
                while j < end, code[j].isLetter || code[j].isNumber || code[j] == "_" { j = code.index(after: j) }
                let word = String(code[i..<j])
                if g.keywords.contains(g.foldCase ? word.lowercased() : word) {
                    out.append(Span(range: i..<j, tint: .keyword))
                } else if g.typesByCapital, ch.isUppercase, word.contains(where: \.isLowercase) {
                    out.append(Span(range: i..<j, tint: .type))
                }
                i = j
            } else {
                i = code.index(after: i)
            }
        }
        return out
    }

    /// Where a piece of quoted text ends. One left open ends with its line, so a stray quote can't swallow the rest.
    private static func closing(_ code: String, _ q: Character, _ start: String.Index, triple: Bool) -> String.Index {
        let end = code.endIndex
        let three = String(repeating: q, count: 3)
        if triple, code[start...].hasPrefix(three) {
            let from = code.index(start, offsetBy: 3)
            return code.range(of: three, range: from..<end)?.upperBound ?? end
        }
        let multiline = q == "`"
        var i = code.index(after: start)
        while i < end {
            let c = code[i]
            if c == "\\" {
                i = code.index(after: i)
                if i < end { i = code.index(after: i) }
            } else if c == q {
                return code.index(after: i)
            } else if c.isNewline, !multiline {
                return i
            } else {
                i = code.index(after: i)
            }
        }
        return end
    }

    static func diff(_ code: String) -> [Span] {
        var out: [Span] = []
        var i = code.startIndex
        while i < code.endIndex {
            let stop = code[i...].firstIndex(where: \.isNewline) ?? code.endIndex
            let line = code[i..<stop]
            if line.hasPrefix("@@") {
                out.append(Span(range: i..<stop, tint: .section))
            } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ")
                || line.hasPrefix("index ")
            {
                out.append(Span(range: i..<stop, tint: .comment))
            } else if line.hasPrefix("+") {
                out.append(Span(range: i..<stop, tint: .added))
            } else if line.hasPrefix("-") {
                out.append(Span(range: i..<stop, tint: .removed))
            }
            i = stop < code.endIndex ? code.index(after: stop) : stop
        }
        return out
    }
}

/// Which way the app can show a file Hermes made.
public enum FileKind: Sendable, Equatable {
    case image, text, document

    /// Pages can load pictures and scripts from the web when shown, so they open only in PageRoom, which is sealed.
    static let pages: Set<String> = ["html", "htm", "xhtml", "svg", "webarchive", "mht", "mhtml"]
    static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

    /// What to try first for this name. Anything that turns out not to be text is handed to the system's viewer.
    public static func of(_ name: String) -> FileKind {
        let ext = (name as NSString).pathExtension.lowercased()
        return images.contains(ext) ? .image : .text
    }

    /// Whether the system's viewer may open it. Pages never go there.
    public static func mayPreview(_ name: String) -> Bool {
        !pages.contains((name as NSString).pathExtension.lowercased())
    }

    /// A name that is safe to use for a file on the phone.
    public static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let clean = last.filter { !$0.isNewline && $0 != "/" && $0 != ":" && $0 != "\0" }
        let trimmed = clean.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? "file" : String(clean.suffix(120))
    }
}
