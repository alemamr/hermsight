import Foundation

/// Which pages open full screen inside the app: only those on the computer the app is connected to. Everything else
/// opens in Apple's browser view, with the site's name on screen.
public enum OwnPage {
    public static func isOwn(_ url: URL, server: URL?) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil,
            let host = url.host()?.lowercased(), !host.isEmpty
        else { return false }
        return host == server?.host()?.lowercased()
    }

    /// The same address and the same port. Another port on that computer is another program, such as Hermes itself.
    public static func stays(_ url: URL, on page: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.lowercased() == page.host()?.lowercased()
            && (url.port ?? 443) == (page.port ?? 443)
    }

    /// The engine drops every request that isn't to that address.
    public static func blocking(to page: URL) -> String {
        let host = (page.host() ?? "").lowercased().replacingOccurrences(of: ".", with: #"\\."#)
        let at = page.port.map { "\(host):\($0)" } ?? host
        let open = ["^https://\(at)/", "^wss://\(at)/", "^data:", "^blob:", "^about:"]
        let rules =
            [#"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#]
            + open.map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"ignore-previous-rules"}}"# }
        return "[" + rules.joined(separator: ",") + "]"
    }
}
