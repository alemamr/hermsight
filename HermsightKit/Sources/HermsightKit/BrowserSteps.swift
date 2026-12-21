import Foundation

/// Hermes drives its Chrome with DevTools commands (browser_cdp): Page.navigate, Runtime.evaluate and the like.
/// Each is said as what it does to the page, never as a method name or a line of JavaScript.
public enum BrowserSteps {
    /// (while it runs, once it is done), or nil for a step that isn't a DevTools command.
    public static func words(tool: String, args: JSONValue) -> (now: String, done: String)? {
        guard tool == "browser_cdp", let method = args["method"].string else { return nil }
        let p = args["params"]
        switch method {
        case "Page.navigate":
            let place = p["url"].string.map(readable) ?? ""
            return place.isEmpty ? ("Opening a page", "Opened a page") : ("Opening \(place)", "Opened \(place)")
        case "Page.reload": return ("Reloading the page", "Reloaded the page")
        case "Page.navigateToHistoryEntry", "Page.goBack": return ("Going back", "Went back")
        case "Page.captureScreenshot": return ("Looking at the page", "Looked at the page")
        case "Runtime.evaluate", "Runtime.callFunctionOn":
            let code = (p["expression"].string ?? p["functionDeclaration"].string ?? "").lowercased()
            if code.contains(".click(") { return ("Clicking on the page", "Clicked on the page") }
            if code.contains(".value") && code.contains("=") && !code.contains("==") {
                return ("Typing on the page", "Typed on the page")
            }
            if code.contains("button") || code.contains("a[href") || code.contains("'a'") || code.contains("\"a\"")
                || code.contains("links")
            {
                return ("Checking the page for buttons and links", "Checked the page for buttons and links")
            }
            if code.contains("location.href") && code.contains("=") && !code.contains("==") {
                return ("Opening a page", "Opened a page")
            }
            return ("Reading the page", "Read the page")
        case "Input.dispatchMouseEvent":
            switch p["type"].string {
            case "mouseMoved": return ("Moving the pointer", "Moved the pointer")
            case "mouseWheel": return ("Scrolling the page", "Scrolled the page")
            default: return ("Clicking on the page", "Clicked on the page")
            }
        case "Input.insertText", "Input.imeSetComposition": return ("Typing on the page", "Typed on the page")
        case "Input.dispatchKeyEvent": return ("Pressing a key", "Pressed a key")
        case "Input.dispatchTouchEvent": return ("Tapping the page", "Tapped the page")
        case "Target.createTarget": return ("Opening a new tab", "Opened a new tab")
        case "Target.closeTarget": return ("Closing a tab", "Closed a tab")
        default:
            if method.hasPrefix("Target.") { return ("Switching tab", "Switched tab") }
            if method.hasPrefix("DOM.") || method.hasPrefix("Accessibility.") || method.hasPrefix("CSS.") {
                return ("Reading the page", "Read the page")
            }
            if method.hasPrefix("Network.") || method.hasPrefix("Fetch.") {
                return ("Checking what the page loads", "Checked what the page loads")
            }
            if method.hasPrefix("Emulation.") { return ("Adjusting the page view", "Adjusted the page view") }
            if method.hasPrefix("Storage.") || method.hasPrefix("Browser.") {
                return ("Using the browser", "Used the browser")
            }
            return ("Using the browser", "Used the browser")
        }
    }

    /// A web address the way a person would name the page: the last parts of its path, not the address.
    /// "https://create.roblox.com/dashboard/creations/experiences/123/monetization/passes" is
    /// "Monetization › Passes on create.roblox.com".
    public static func readable(_ url: String) -> String {
        guard let u = URL(string: url), let host = u.host() else { return "" }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let parts = u.path.split(separator: "/").map(String.init).filter {
            !$0.isEmpty && $0.rangeOfCharacter(from: .letters) != nil && $0.count < 40
                && !$0.allSatisfy { $0.isHexDigit || $0 == "-" }
        }
        let named = parts.suffix(2).map { s -> String in
            let w = s.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            return w.prefix(1).uppercased() + w.dropFirst()
        }
        return named.isEmpty ? site : named.joined(separator: " › ") + " on " + site
    }
}
