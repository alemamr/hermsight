import CryptoKit
import Foundation

/// What a page Hermes made may reach while it runs on the phone: the files that belong to it, on the computer, and
/// nothing on the internet. See PageRoom, which keeps to these.
public enum PageRules {
    public static let scheme = "hermes-page"

    /// Well-known public libraries many pages are drawn with. Nobody can read what is asked of them but the companies
    /// that run them, so a page can't use one to send something to whoever wrote it. Loaded only when the person says so.
    public static let libraries = [
        "cdn.jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com", "cdn.tailwindcss.com", "code.jquery.com",
        "cdn.plot.ly", "d3js.org", "fonts.googleapis.com", "fonts.gstatic.com",
    ]

    static let types: [String: String] = [
        "html": "text/html", "htm": "text/html", "xhtml": "application/xhtml+xml", "css": "text/css",
        "js": "text/javascript", "mjs": "text/javascript", "wasm": "application/wasm", "svg": "image/svg+xml",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "avif": "image/avif", "heic": "image/heic", "ico": "image/x-icon", "bmp": "image/bmp",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "aac": "audio/aac", "wav": "audio/wav", "ogg": "audio/ogg",
        "opus": "audio/ogg", "flac": "audio/flac", "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime",
        "webm": "video/webm", "glb": "model/gltf-binary", "gltf": "model/gltf+json", "obj": "text/plain",
        "mtl": "text/plain", "glsl": "text/plain", "frag": "text/plain", "vert": "text/plain",
        "json": "application/json", "geojson": "application/json", "csv": "text/csv",
        "tsv": "text/tab-separated-values",
        "txt": "text/plain", "xml": "application/xml", "md": "text/markdown",
    ]
    /// Can hold settings and sign-ins as easily as a game's levels.
    static let data: Set<String> = ["json", "geojson", "csv", "tsv", "txt", "xml", "md"]

    public static func isPage(_ name: String) -> Bool {
        ["html", "htm", "xhtml", "svg"].contains((name as NSString).pathExtension.lowercased())
    }

    /// The address a file on the computer has inside the room. Windows paths and `~` work too.
    public static func address(of path: String) -> URL? {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        if !p.hasPrefix("/") { p = "/" + p }
        var c = URLComponents()
        c.scheme = scheme
        c.host = "page"
        c.path = p
        return c.url
    }

    /// Names the place on the phone where a page keeps what it saves. The same page has the same one whether a chat
    /// calls it "~/games/x.html" or a list gives its whole path, and no two pages share one.
    static func place(of path: String) -> UUID {
        var p = address(of: path)?.standardized.path(percentEncoded: false) ?? path
        p.replace(/^\/([A-Za-z]:\/Users\/[^\/]+|Users\/[^\/]+|home\/[^\/]+|root|~)\//, with: "~/")
        let h = Array(SHA256.hash(data: Data(p.utf8)))
        return UUID(
            uuid: (
                h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]
            ))
    }

    /// The file on the computer an address stands for, or nothing if this page may not have it.
    public static func file(at url: URL, page: String) -> String? {
        guard url.scheme == scheme, url.host() == "page", let start = address(of: page) else { return nil }
        let path = url.standardized.path(percentEncoded: false)
        let own = start.path(percentEncoded: false)
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last, !parts.contains(".."), !path.contains("\0"), !path.contains("\\") else {
            return nil
        }
        let ext = (name as NSString).pathExtension.lowercased()
        guard let type = types[ext] else { return nil }
        if path != own {
            let folder = Array(own.split(separator: "/").map(String.init).dropLast())
            if parts.starts(with: folder) {
                if parts.dropFirst(folder.count).contains(where: { $0.hasPrefix(".") }) { return nil }
                if data.contains(ext), isShared(folder) { return nil }
            } else if !type.hasPrefix("image/") || name.hasPrefix(".") {
                return nil  // pictures are often kept elsewhere; anything else belongs beside the page
            }
        }
        let bare = String(path.dropFirst())
        return bare.hasPrefix("~") || bare.dropFirst().hasPrefix(":/") ? bare : path
    }

    /// A folder that holds much more than one page: Hermes's own, a home folder, the desktop.
    static func isShared(_ folder: [String]) -> Bool {
        guard let last = folder.last else { return true }
        if folder.count < 3 || last.hasPrefix(".") || last == "~" { return true }
        return ["Desktop", "Documents", "Downloads"].contains(last)
    }

    public static func type(of path: String) -> String {
        let t = types[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
        return t.hasPrefix("text/") || t.hasSuffix("xml") || t.hasSuffix("json") ? t + "; charset=utf-8" : t
    }

    /// Sent with every file: what the page may load, enforced by the system's own web engine.
    public static func policy(libraries on: Bool) -> String {
        let own = "\(scheme): data: blob:"
        let far = on ? libraries.map { " https://\($0)" }.joined() : ""
        return [
            "default-src 'none'", "script-src 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval' \(own)\(far)",
            "style-src 'unsafe-inline' \(own)\(far)", "img-src \(own)", "font-src \(own)\(far)", "media-src \(own)",
            "connect-src \(own)", "worker-src blob:", "frame-src 'none'", "object-src 'none'", "form-action 'none'",
            "base-uri 'none'",
        ].joined(separator: "; ")
    }

    /// The same again, one layer further down: the engine drops every request these don't let through.
    public static func blocking(libraries on: Bool) -> String {
        var open = ["^\(scheme):", "^data:", "^blob:", "^about:"]
        if on { open += libraries.map { "^https://\($0.replacingOccurrences(of: ".", with: "\\\\."))/" } }
        let rules =
            [#"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#]
            + open.map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"ignore-previous-rules"}}"# }
        return "[" + rules.joined(separator: ",") + "]"
    }

    /// Small widgets are written to take their colours from whatever shows them, under these five names.
    public static func isWidget(_ html: String) -> Bool {
        ["foreground", "muted-foreground", "accent", "border", "card"].contains { html.contains("var(--\($0)") }
            && !html.contains(/--foreground\s*:/)
    }

    public static func theme(accent: String) -> String {
        """
        :root{color-scheme:light dark;--foreground:light-dark(#1c1c1e,#f2f2f7);\
        --muted-foreground:light-dark(#6c6c70,#aeaeb2);--accent:\(accent);--border:light-dark(#d1d1d6,#3a3a3c);\
        --card:light-dark(#f2f2f7,#1c1c1e)}\
        html{background:light-dark(#fff,#000)}body{margin:16px;color:var(--foreground);font:17px -apple-system}
        """
    }

    /// The part of a file a player asked for, as "bytes=0-1023".
    public static func range(_ header: String?, of size: Int) -> Range<Int>? {
        guard size > 0, let m = header?.wholeMatch(of: /bytes=(\d*)-(\d*)/) else { return nil }
        let a = Int(m.1)
        let b = Int(m.2)
        guard let a else { return b.map { max(0, size - $0)..<size } }
        guard a < size else { return nil }
        return a..<(max(a, min(b ?? size - 1, size - 1)) + 1)
    }
}
