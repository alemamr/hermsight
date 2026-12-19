import Foundation

/// A page Hermes made on the computer usually points at pictures beside it. The phone can't follow those paths, so
/// the pictures are fetched and written into the page itself before it is shown.
public enum PageInline {
    /// The local pictures a page points at, as written. Web addresses and pictures already inside the page are left out.
    public static func pictures(in html: String) -> [String] {
        var found: [String] = []
        let kinds = "png|jpe?g|gif|webp|svg|avif|heic"
        let patterns = [
            "(?i)\\b(?:src|href|poster)\\s*=\\s*[\"']([^\"']+\\.(?:\(kinds)))(?:\\?[^\"']*)?[\"']",
            "(?i)url\\(\\s*[\"']?([^\"')]+\\.(?:\(kinds)))(?:\\?[^\"')]*)?[\"']?\\s*\\)",
        ]
        for p in patterns {
            guard let r = try? NSRegularExpression(pattern: p) else { continue }
            let all = NSRange(html.startIndex..., in: html)
            for m in r.matches(in: html, range: all) {
                guard let g = Range(m.range(at: 1), in: html) else { continue }
                let ref = String(html[g])
                let low = ref.lowercased()
                if low.hasPrefix("http:") || low.hasPrefix("https:") || low.hasPrefix("data:") || low.hasPrefix("//") {
                    continue
                }
                if !found.contains(ref) { found.append(ref) }
            }
        }
        return found
    }

    /// Where a picture named in a page lives on the computer, given where the page is.
    public static func resolve(_ ref: String, beside page: String) -> String {
        var r = ref.removingPercentEncoding ?? ref
        if r.hasPrefix("file://") { r = String(r.dropFirst(7)) }
        if r.hasPrefix("/") || r.hasPrefix("~") { return r }
        var parts = page.split(separator: "/", omittingEmptySubsequences: true).dropLast().map(String.init)
        for piece in r.split(separator: "/") {
            switch piece {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(piece))
            }
        }
        return (page.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
    }

    public static func type(of name: String) -> String {
        switch name.split(separator: ".").last?.lowercased() ?? "" {
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "svg": "image/svg+xml"
        case "avif": "image/avif"
        case "heic": "image/heic"
        default: "image/png"
        }
    }

    /// The page with each fetched picture written into it. Anything that couldn't be fetched is left as it was.
    public static func page(_ html: String, with pictures: [String: Data]) -> String {
        var out = html
        for (ref, data) in pictures {
            out = out.replacingOccurrences(of: ref, with: "data:\(type(of: ref));base64,\(data.base64EncodedString())")
        }
        return out
    }

    /// One part of a page, in reading order.
    public enum Piece: Hashable, Sendable {
        case heading(String), text(String), picture(String)
    }

    /// A page as words and pictures in the order they appear, for showing without a web view. Layout, colours and
    /// anything a script would have drawn are lost; what the page says and shows is kept.
    public static func pieces(of html: String) -> [Piece] {
        var s = html
        for junk in [
            "<script\\b[^>]*>[\\s\\S]*?</script>", "<style\\b[^>]*>[\\s\\S]*?</style>", "<!--[\\s\\S]*?-->",
            "<head\\b[^>]*>[\\s\\S]*?</head>",
        ] {
            s = s.replacingOccurrences(of: junk, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        var out: [Piece] = []
        var text = ""
        var heading = false
        func flush() {
            let t = unescape(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !t.isEmpty { out.append(heading ? .heading(t) : .text(t)) }
            text = ""
        }
        let blocks: Set<String> = [
            "p", "div", "li", "tr", "br", "section", "article", "figure", "figcaption", "table", "ul", "ol", "header",
            "footer", "main", "blockquote", "pre", "hr", "td", "th", "title", "summary", "details",
        ]
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "<") {
            text += rest[..<open]
            guard let close = rest[open...].firstIndex(of: ">") else {
                rest = rest[rest.endIndex...]
                break
            }
            let tag = rest[rest.index(after: open)..<close]
            let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            if name == "img" {
                flush()
                if let m = String(tag).firstMatch(of: /(?i)\bsrc\s*=\s*["']([^"']+)["']/) {
                    out.append(.picture(String(m.1)))
                }
            } else if name.count == 2, name.hasPrefix("h"), name.last?.isNumber == true {
                flush()
                heading = !tag.hasPrefix("/")
            } else if blocks.contains(name) {
                flush()
            } else if name == "td" || name == "th" {
                text += " "
            }
            rest = rest[rest.index(after: close)...]
        }
        text += rest
        flush()
        return out
    }

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (a, b) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"), ("&amp;", "&"),
        ] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t
    }
}
