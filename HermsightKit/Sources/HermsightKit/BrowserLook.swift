import Foundation

/// The calls the plugin on the computer answers for the browser view. They travel on the app's own signed-in
/// connection to Hermes and nowhere else.
public enum BrowserCall: String, Sendable {
    case status, frame, take, give, act
    public var method: String { "plugin.hermsight-push.browser." + rawValue }
}

/// Hermes's own browser as the phone sees it: whether it is open, who has it, and its tabs by title and site.
public struct BrowserStatus: Sendable, Equatable {
    public struct Tab: Identifiable, Hashable, Sendable {
        public var id: String, title: String, site: String
        public init(id: String, title: String, site: String) {
            self.id = id
            self.title = title
            self.site = site
        }
        /// What to call the tab in a list. A page that hasn't loaded has neither a title nor a site.
        public var name: String { title.isEmpty ? (site.isEmpty ? "New tab" : site) : title }
    }

    public var isOpen = false
    public var youHaveIt = false
    public var tabs: [Tab] = []
    /// Why there is no view at all, in words from the computer.
    public var why: String?
    /// The chat Hermes last used the browser in, and how long ago.
    public var chat: String?
    public var secondsAgo: Int?
    /// The chat whose browser steps were turned away while the person had it, and how many of them.
    public var waitingChat: String?
    public var turnedAway = 0
    /// Seconds until control goes back by itself if the page isn't touched.
    public var idleLeft: Int?

    public init() {}

    public init(_ v: JSONValue) {
        isOpen = v["open"].bool ?? false
        youHaveIt = v["control"].string == "you"
        tabs = (v["tabs"].array ?? []).compactMap { t in
            t["id"].string.map { Tab(id: $0, title: t["title"].string ?? "", site: t["site"].string ?? "") }
        }
        why = v["why"].string.flatMap { $0.isEmpty ? nil : $0 }
        chat = v["doing"]["session"].string.flatMap { $0.isEmpty ? nil : $0 }
        secondsAgo = v["doing"]["seconds_ago"].int
        waitingChat = v["waiting"]["session"].string.flatMap { $0.isEmpty ? nil : $0 }
        turnedAway = v["waiting"]["count"].int ?? 0
        idleLeft = v["idle_left"].int
    }

    /// Worth showing without being asked: someone is in the browser now, or Hermes was a moment ago.
    public var isInUse: Bool { isOpen && (youHaveIt || (secondsAgo ?? .max) < 120) }
}

/// One picture of a page, with what is needed to show it and to turn a touch into a place on it.
public struct BrowserShot: Sendable, Equatable {
    public var jpeg: Data
    public var width: Int, height: Int
    /// The page's own size in its own points, which is what a scroll is measured in.
    public var viewWidth: Int, viewHeight: Int
    public var tab: String, title: String, site: String
    /// What Hermes is doing in this tab right now, as the label drawn on the page says it.
    public var doing: String?
    public var youHaveIt: Bool
    public var idleLeft: Int?

    public init?(_ v: JSONValue) {
        guard let text = v["jpeg"].string, let data = Data(base64Encoded: text), data.count > 100,
            let w = v["width"].int, let h = v["height"].int, w > 0, h > 0, let tab = v["tab"].string
        else { return nil }
        jpeg = data
        doing = v["doing"].string.flatMap { $0.isEmpty ? nil : $0 }
        width = w
        height = h
        viewWidth = max(v["view_width"].int ?? w, 1)
        viewHeight = max(v["view_height"].int ?? h, 1)
        self.tab = tab
        title = v["title"].string ?? ""
        site = v["site"].string ?? ""
        youHaveIt = v["control"].string == "you"
        idleLeft = v["idle_left"].int
    }
}

/// What went wrong asking the computer, sorted by what the person can do about it.
public enum BrowserProblem: Equatable, Sendable {
    /// The phone can't reach the computer at all.
    case offline
    /// Hermes answered, but its plugin is older than the browser view or isn't there.
    case noPlugin
    /// The computer said why, in words meant for the person.
    case words(String)

    public init(_ error: Error) {
        switch error as? HermesError {
        case .closed, .unreachable, .signInRequired, .signInDown: self = .offline
        case .timeout: self = .words("Your computer took too long to answer.")
        case .rpc(let code, let reason, let message):
            let said = (reason + " " + message).lowercased()
            if code == -32601 || said.contains("unknown method") || said.contains("method not found")
                || said.contains("not found")
            {
                self = .noPlugin
            } else {
                self = .words(message.isEmpty ? "Hermes refused that." : message)
            }
        default: self = .words("Something went wrong asking your computer.")
        }
    }
}

/// What the live view says and offers, worked out from what is known. The view never shows a spinner without
/// words, and never a picture without saying how old it is once it is old.
public struct BrowserScreen: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case connecting, live, stale, unreachable, closed, noView, needsPlugin }

    public struct Facts: Sendable {
        public var online: Bool
        public var status: BrowserStatus?
        public var pictureAt: Date?
        public var problem: BrowserProblem?
        public init(online: Bool, status: BrowserStatus? = nil, pictureAt: Date? = nil, problem: BrowserProblem? = nil)
        {
            self.online = online
            self.status = status
            self.pictureAt = pictureAt
            self.problem = problem
        }
    }

    /// A picture older than this is no longer "now".
    public static let staleAfter: TimeInterval = 4

    public var phase: Phase
    public var headline: String
    public var detail: String
    /// How old the picture on screen is, when that is worth saying.
    public var age: Int?
    /// Whether the picture, if there is one, should still be shown (dimmed when it isn't current).
    public var keepsPicture: Bool
    public var canTakeControl: Bool

    /// "12 sec", "3 min": short, and never a number without its unit.
    public static func span(_ seconds: Int) -> String {
        seconds < 60 ? "\(max(seconds, 0)) sec" : seconds < 3600 ? "\(seconds / 60) min" : "\(seconds / 3600) hr"
    }

    public init(_ f: Facts, now: Date = .now) {
        let old = f.pictureAt.map { max(0, Int(now.timeIntervalSince($0))) }
        age = nil
        keepsPicture = false
        canTakeControl = false
        if f.problem == .noPlugin {
            phase = .needsPlugin
            headline = "Your computer needs the newer plugin"
            detail =
                "The browser view came with version 1.12 of the Hermsight plugin. Update it on your computer and it shows up here."
        } else if !f.online || f.problem == .offline {
            phase = .unreachable
            headline = "Can’t reach your computer"
            detail =
                old == nil
                ? "The picture comes by itself when the connection is back."
                : "This is the last picture that arrived. A new one comes by itself when the connection is back."
            age = old
            keepsPicture = old != nil
        } else if let why = f.status?.why {
            phase = .noView
            headline = "No view of this browser"
            detail = why
        } else if let s = f.status, !s.isOpen {
            phase = .closed
            headline = "Hermes’s browser isn’t open"
            detail = "It opens when Hermes next uses the browser, and you can watch it work from here."
        } else if let old, old >= Int(Self.staleAfter) {
            phase = .stale
            headline = "Picture from \(Self.span(old)) ago"
            detail =
                if case .words(let w) = f.problem { w } else { "The browser hasn’t sent a newer one. It may be busy." }
            age = old
            keepsPicture = true
        } else if old != nil {
            phase = .live
            headline = f.status?.youHaveIt == true ? "You have control" : "Hermes has control"
            detail = ""
            keepsPicture = true
            canTakeControl = f.status?.youHaveIt != true
        } else if case .words(let w) = f.problem {
            // Hermes's browser is there but no picture of it could be had.
            phase = .stale
            headline = "No picture yet"
            detail = w
        } else {
            phase = .connecting
            headline = "Connecting to the browser"
            detail = "Asking your computer for a picture of the page."
        }
    }
}

/// Turning what a finger did on the picture into what the page should feel.
public enum BrowserTouch {
    /// A place on the shown picture as shares of the page, or nil when the touch was outside it.
    public static func share(x: Double, y: Double, width: Double, height: Double) -> (x: Double, y: Double)? {
        guard width > 1, height > 1, x >= 0, y >= 0, x <= width, y <= height else { return nil }
        return (x / width, y / height)
    }

    /// A swipe on the picture, in screen points, as a scroll in the page's own points. The page follows the
    /// finger, as it does everywhere else on the phone: swiping up moves down the page.
    public static func scroll(swipe: Double, shownHeight: Double, viewHeight: Int) -> Double {
        guard shownHeight > 1 else { return 0 }
        return max(-3000, min(3000, -swipe / shownHeight * Double(viewHeight)))
    }

    /// How large to draw the picture. Fitted to the width it is whole but small on a phone held upright, since
    /// the browser's window is wide. Zoomed, it fills the height and is moved sideways.
    public static func size(
        picture: (width: Double, height: Double), room: (width: Double, height: Double), zoomed: Bool
    ) -> (width: Double, height: Double) {
        guard picture.width > 0, picture.height > 0, room.width > 0, room.height > 0 else { return (0, 0) }
        let fit = min(room.width / picture.width, room.height / picture.height)
        let fill = max(room.width / picture.width, room.height / picture.height)
        let scale = zoomed ? min(fill, fit * 3) : fit
        return (picture.width * scale, picture.height * scale)
    }

    /// Whether zooming would make anything bigger. On an iPad or a phone on its side the fitted picture already
    /// fills the room.
    public static func canZoom(picture: (width: Double, height: Double), room: (width: Double, height: Double)) -> Bool
    {
        let a = size(picture: picture, room: room, zoomed: false)
        let b = size(picture: picture, room: room, zoomed: true)
        return a.width > 0 && b.width / a.width > 1.25
    }
}

/// The phone's keyboard types into a field of the app's own. This says what to send so the page's field follows:
/// what was added, and how many presses of the delete key came before it.
public enum BrowserTyping {
    public enum Step: Equatable, Sendable { case text(String), backspace(Int) }
    public static let most = 2000

    public static func steps(from old: String, to new: String) -> [Step] {
        let a = Array(old)
        let b = Array(new)
        var same = 0
        while same < a.count, same < b.count, a[same] == b[same] { same += 1 }
        var out: [Step] = []
        if a.count > same { out.append(.backspace(a.count - same)) }
        var added = b[same...]
        while !added.isEmpty {
            out.append(.text(String(added.prefix(most))))
            added = added.dropFirst(most)
        }
        return out
    }
}

/// What a tap on the page landed in, so the phone can raise the keyboard that fits: letters, digits, the number pad
/// with a paste button for a code, or hidden typing for a password.
public enum BrowserField: Equatable, Sendable {
    case none, text, number, code, secret

    /// From the computer's answer to a tap, which says what field it landed in, if any. Most taps are on buttons and
    /// links, so an answer that doesn't say (an older plugin) raises nothing: the keyboard has a button of its own.
    public static func after(tap answer: JSONValue) -> BrowserField {
        let focus = answer["focus"]
        guard answer["error"].isNull, focus.object != nil else { return .none }
        let type = (focus["type"].string ?? "text").lowercased()
        if type == "password" { return .secret }
        if ["email", "url", "search"].contains(type) { return .text }
        let auto = (focus["autocomplete"].string ?? "").lowercased()
        let mode = (focus["inputmode"].string ?? "").lowercased()
        let digits = ["numeric", "decimal"].contains(mode) || ["number", "tel"].contains(type)
        let words = ["name", "id", "label", "placeholder"].map { focus[$0].string ?? "" }.joined(separator: " ")
        // A box for a single digit is one of the row a code is typed into.
        if auto == "one-time-code" || asksForCode(words) || digits && focus["maxlength"].int == 1 { return .code }
        return digits ? .number : .text
    }

    /// Words that ask for a code someone was sent. A zip code or a promo code is typed like anything else.
    static func asksForCode(_ text: String) -> Bool {
        // "verificationCode" and "otp_code" are how pages name such a field.
        let t = text.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }.replacing(/[_\-]+/, with: " ").lowercased()
        if t.firstMatch(
            of:
                /\b(zip|postal|post|promo|promotion|discount|coupon|gift|referral|invite|country|area|dial|source|color|game|qr|product|item|order)\s?code\b/
        )
            != nil
        {
            return false
        }
        return t.contains("digit code") || t.contains("verification") || t.contains("passcode")
            || t.contains("one time") || t.firstMatch(of: /\b(code|otp|pin|2fa|mfa|totp)\b/) != nil
    }

    /// The code in something pasted: the whole of it when it is one short code, or the one run of digits in a message
    /// like "Your code is 482913". Nil when there isn't exactly one.
    public static func code(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let joined = t.filter { !$0.isWhitespace }
        if (4...10).contains(joined.count), joined.allSatisfy(\.isASCIIDigit) { return joined }
        if (4...10).contains(t.count), t.allSatisfy({ $0.isASCIILetterOrDigit }), t.contains(where: \.isASCIIDigit) {
            return t
        }
        let runs = t.matches(of: #/\d{3,}/#).map { String($0.output) }
        guard runs.count == 1, let one = runs.first, (4...10).contains(one.count) else { return nil }
        return one
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
    fileprivate var isASCIILetterOrDigit: Bool { isASCII && (isLetter || isNumber) }
}

/// When something Hermes asks for is easier done by hand in its browser: a sign-in, a code, a "prove you're human".
public enum BrowserHint {
    private static let signs = [
        "sign in", "sign-in", "signin", "log in", "log-in", "login", "password", "passcode", "captcha", "verification",
        "verify", "two-factor", "2fa", "one-time", "not a robot", "authenticator", "-digit",
    ]
    public static func fits(_ text: String) -> Bool {
        let t = text.lowercased()
        return signs.contains { t.contains($0) } || t.firstMatch(of: #/\bcode\b/#) != nil
    }

    /// What the chat is told when the browser is handed back, so Hermes knows it may go on.
    public static func handedBack(note: String) -> String {
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = "I used the browser myself and have handed it back. You can carry on from where the page is now."
        return n.isEmpty ? base : base + " What I did: " + n
    }
}

extension InboxEvent {
    /// True when this could be settled by the person doing it themselves in Hermes's browser.
    public var couldUseTheBrowser: Bool { BrowserHint.fits(title + " " + body) }
}
