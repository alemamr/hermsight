import HermsightKit
import Observation
import SwiftUI
import UIKit

/// Hermes's own browser on the phone: a picture of the page a few times a second and, once the person takes it,
/// their touches passed on to the page.
///
/// Nothing is kept. The picture lives in memory until the next one replaces it, and is dropped when the view
/// closes or the app is put away. Everything travels on the app's own signed-in connection to Hermes.
@Observable final class BrowserModel {
    @ObservationIgnored weak var app: AppModel?

    private(set) var status: BrowserStatus?
    private(set) var picture: UIImage?
    private(set) var shot: BrowserShot?
    private(set) var pictureAt: Date?
    private(set) var problem: BrowserProblem?
    /// True while this phone holds the browser. The key that proves it stays out of anything drawn.
    private(set) var mine = false
    /// Taking or handing back is under way.
    private(set) var changing = false
    /// The chat has been told to carry on since the browser was last taken, so there is no need to offer it again.
    private(set) var told = false
    /// One line for the person about something that just happened, shown over the picture for a moment.
    private(set) var notice: String?
    /// The full view is on screen.
    var showing = false
    /// The tab being looked at. Nil is whichever the browser has in front.
    private(set) var tab: String?
    /// Counts taps on the page, so the typing bar knows the field may have changed.
    private(set) var taps = 0
    /// What the last tap landed in, and a count of answers about it, so the keyboard can follow each one.
    private(set) var field: BrowserField = .text
    private(set) var fieldAnswers = 0
    /// How wide a picture the full view wants, in pixels.
    @ObservationIgnored var wanted = 900

    @ObservationIgnored private var token: String?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var wasAway = false
    @ObservationIgnored private var statusAt = Date.distantPast
    @ObservationIgnored private var askedAt = Date.distantPast
    /// When control last changed hands from this phone. Answers that set out before it are old news about that.
    @ObservationIgnored private var controlAt = Date.distantPast
    @ObservationIgnored private var acts: Task<Void, Never>?
    @ObservationIgnored private var swipe: (x: Double, y: Double, dy: Double)?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var demo = DemoBrowser()

    private struct Said: Error { let words: String }

    // MARK: What the screen shows

    func screen(now: Date = .now) -> BrowserScreen {
        let online = app?.isDemo == true || app?.connection == .online
        return BrowserScreen(.init(online: online, status: status, pictureAt: pictureAt, problem: problem), now: now)
    }

    /// The chat Hermes was using the browser for, when the computer knows.
    var chat: String? { status?.waitingChat ?? status?.chat }

    func open() {
        notice = nil
        showing = true
    }

    /// From a sheet: the sheet has to be gone before something can cover the whole screen.
    func open(after seconds: Double) {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            open()
        }
    }

    func say(_ words: String) {
        notice = words
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: Asking the computer

    private func call(
        _ c: BrowserCall, _ params: [String: JSONValue] = [:], timeout: TimeInterval = 10
    ) async throws
        -> JSONValue
    {
        let v: JSONValue
        if app?.isDemo == true {
            // An older plugin doesn't know these calls, and Hermes says so the way it does for any unknown call.
            if DemoBrowser.stage == "old" {
                throw HermesError.rpc(code: -32601, reason: "", message: "Method not found")
            }
            v = demo.answer(c, params)
        } else {
            guard let socket = app?.socket else { throw HermesError.closed }
            v = try await socket.call(c.method, .object(params), timeout: timeout)
        }
        if let words = v["error"].string { throw Said(words: words) }
        return v
    }

    private func failed(_ error: Error) {
        if let s = error as? Said { problem = .words(s.words) } else { problem = BrowserProblem(error) }
    }

    /// Keeps the view current for as long as something on screen wants it. Several watchers cost no more than one.
    func watch(full: Bool) async {
        while !Task.isCancelled {
            await tick(full: full)
            try? await Task.sleep(for: full ? .milliseconds(90) : .seconds(1))
        }
        if full { closed() }
    }

    /// Looks now instead of at the next turn: Hermes has just started on a page, or a sheet wants to offer the view.
    func nudge() {
        statusAt = .distantPast
        Task { await tick(full: false) }
    }

    private func tick(full: Bool) async {
        guard let app, app.isActive || app.isDemo, !busy else { return }
        guard app.isDemo || app.connection == .online else { return }
        busy = true
        defer { busy = false }
        let now = Date.now
        // An older plugin won't grow the view while we watch. Ask again now and then, and when the view is opened.
        if problem == .noPlugin, now.timeIntervalSince(statusAt) < (full ? 10 : 300) { return }
        let inUse = status?.isInUse == true
        if now.timeIntervalSince(statusAt) >= (full ? 2 : inUse ? 4 : 20) { await refreshStatus() }
        guard status?.isOpen == true else { return }
        let every = full ? 0.25 : 3.0
        guard full || (status?.isInUse == true && !showing), now.timeIntervalSince(askedAt) >= every else { return }
        await refreshPicture(width: full ? wanted : 420)
    }

    func refreshStatus() async {
        statusAt = .now
        let asked = Date.now
        do {
            var s = BrowserStatus(try await call(.status))
            if problem == .noPlugin || problem == .offline { problem = nil }
            if s.tabs.isEmpty || !s.tabs.contains(where: { $0.id == tab }) { tab = nil }
            if !s.isOpen { drop() }
            // An answer that set out before control last changed hands says who had it then, not now.
            if asked >= controlAt { noteControl(s.youHaveIt) } else { s.youHaveIt = status?.youHaveIt ?? mine }
            status = s
        } catch {
            failed(error)
        }
    }

    private func refreshPicture(width: Int) async {
        askedAt = .now
        let asked = Date.now
        var p: [String: JSONValue] = ["width": .number(Double(width)), "quality": 55]
        if let tab { p["tab"] = .string(tab) }
        if let token { p["token"] = .string(token) }
        do {
            guard let s = BrowserShot(try await call(.frame, p, timeout: 8)), let image = UIImage(data: s.jpeg) else {
                throw Said(words: "The picture from your computer couldn’t be read.")
            }
            let ready = await image.byPreparingForDisplay() ?? image
            guard app?.isActive == true || app?.isDemo == true else { return }
            var meta = s
            meta.jpeg = Data()
            picture = ready
            shot = meta
            pictureAt = .now
            if case .words = problem { problem = nil }
            if asked >= controlAt {
                noteControl(s.youHaveIt)
                status?.youHaveIt = s.youHaveIt
                status?.idleLeft = s.idleLeft
            }
        } catch let s as Said {
            problem = .words(s.words)
            // "Isn't open" and "that tab has closed" are news about the browser, not about the picture.
            statusAt = .distantPast
        } catch {
            failed(error)
        }
    }

    /// Control can go back without this phone handing it over: nothing was touched for a while, or another of
    /// the person's screens took it. Say so, once.
    private func noteControl(_ you: Bool) {
        guard mine, !you, !changing else { return }
        mine = false
        token = nil
        say("Hermes has the browser again. Control goes back by itself when the page isn’t touched for 3 minutes.")
    }

    // MARK: Taking it and handing it back

    func take() async {
        guard !changing else { return }
        changing = true
        defer { changing = false }
        do {
            let v = try await call(.take)
            guard let t = v["token"].string else { throw Said(words: "Your computer didn’t hand the browser over.") }
            token = t
            mine = true
            told = false
            controlAt = .now
            status?.youHaveIt = true
            status?.turnedAway = 0
            status?.waitingChat = nil
            Haptics.success()
            say("You have the browser. Hermes’s own browser steps wait until you hand it back.")
        } catch let s as Said {
            say(s.words)
        } catch {
            say(error.friendly)
        }
    }

    /// Hands the browser back. `tell` sends the chat a line so Hermes knows it may go on.
    func give(tell: Bool, note: String = "") async {
        guard !changing else { return }
        changing = true
        defer { changing = false }
        await acts?.value
        let to = chat
        var p: [String: JSONValue] = [:]
        if let token { p["token"] = .string(token) }
        let answer = try? await call(.give, p)
        // Whatever the computer said, this phone lets go: the key is forgotten, and without the app asking the
        // computer takes the browser back by itself within the minute.
        token = nil
        mine = false
        controlAt = .now
        status?.youHaveIt = false
        Haptics.tap()
        let waiting = answer?["waiting"]["session"].string.flatMap { $0.isEmpty ? nil : $0 } ?? to
        if tell, let waiting, let app {
            let root = app.isDemo ? waiting : await app.rootSession(of: waiting)
            app.chat(root).send(text: BrowserHint.handedBack(note: note))
            told = true
            say("Hermes has the browser again, and the chat has been told.")
        } else {
            say("Hermes has the browser again.")
        }
        statusAt = .distantPast
    }

    /// The app was put away or the phone locked. Control never stays with a phone nobody is looking at, and no
    /// picture of a page is left for iOS to keep in its app switcher.
    func leftApp() {
        picture = nil
        pictureAt = nil
        guard mine else { return }
        let key = token
        token = nil
        mine = false
        controlAt = .now
        status?.youHaveIt = false
        wasAway = true
        if let key { Task { _ = try? await self.call(.give, ["token": .string(key)], timeout: 4) } }
    }

    /// Back in the app. If leaving it handed the browser back, that is said now, when there is someone to read it.
    func returned() {
        guard wasAway else { return }
        wasAway = false
        say("Control went back to Hermes when you left the app.")
    }

    /// Something is briefly over the app, such as Notification Centre. The page is not left on show under it.
    func cover() {
        picture = nil
        pictureAt = nil
    }

    private func closed() {
        showing = false
        if mine { Task { await give(tell: false) } }
        if status?.isInUse != true { drop() }
    }

    private func drop() {
        picture = nil
        shot = nil
        pictureAt = nil
    }

    /// Signed out, or a different computer: nothing of the old one stays.
    func reset() {
        acts?.cancel()
        status = nil
        problem = nil
        token = nil
        mine = false
        tab = nil
        notice = nil
        showing = false
        statusAt = .distantPast
        demo = DemoBrowser()
        drop()
    }

    // MARK: Touching the page

    /// One thing after another, in the order the person did them.
    private func act(_ params: [String: JSONValue], then: ((JSONValue) -> Void)? = nil) {
        guard mine, let token else { return }
        var p = params
        p["token"] = .string(token)
        if let tab { p["tab"] = .string(tab) }
        let before = acts
        acts = Task {
            await before?.value
            do {
                let answer = try await self.call(.act, p, timeout: 8)
                then?(answer)
            } catch let s as Said {
                self.say(s.words)
                if s.words.contains("Take control") {
                    self.mine = false
                    self.token = nil
                }
            } catch {
                self.say(
                    BrowserProblem(error) == .offline
                        ? "Can’t reach your computer. That didn’t go through." : error.friendly)
            }
            self.askedAt = .distantPast
        }
    }

    func tap(x: Double, y: Double) {
        Haptics.tap()
        taps += 1
        act(["do": "tap", "x": .number(x), "y": .number(y)]) { answer in
            self.field = BrowserField.after(tap: answer, asked: self.asked)
            self.fieldAnswers += 1
        }
    }

    /// What Hermes said it needs in the chat that uses the browser, and the page's own title. When the computer
    /// doesn't say what a tap landed in, this tells a field for a code from any other.
    private var asked: String {
        var parts = [shot?.title ?? ""]
        if let c = chat, let t = app?.openStore(c)?.transcript {
            for p in t.prompts {
                switch p.kind {
                case .questions(let q): parts += q.map(\.text)
                case .secret(let prompt, _): parts.append(prompt)
                case .approval: break
                }
            }
            for i in t.items.reversed() {
                if case .user = i.content { break }
                if case .assistant(let text, _) = i.content { parts.append(text) }
            }
        }
        parts += app?.inbox.unread.filter(\.couldUseTheBrowser).map { $0.title + " " + $0.body } ?? []
        return parts.joined(separator: "\n")
    }

    /// Swipes arrive many times a second. Whatever has built up goes as one scroll when the last one has landed.
    func scroll(x: Double, y: Double, dy: Double) {
        guard mine, dy != 0 else { return }
        if swipe != nil {
            swipe?.dy += dy
            return
        }
        swipe = (x, y, dy)
        let before = acts
        acts = Task {
            await before?.value
            guard let s = self.swipe, let token = self.token else { return }
            self.swipe = nil
            var p: [String: JSONValue] = [
                "do": "scroll", "x": .number(s.x), "y": .number(s.y), "dy": .number(s.dy), "token": .string(token),
            ]
            if let tab = self.tab { p["tab"] = .string(tab) }
            _ = try? await self.call(.act, p, timeout: 8)
            self.askedAt = .distantPast
        }
    }

    func typed(from old: String, to new: String) {
        for step in BrowserTyping.steps(from: old, to: new) {
            switch step {
            case .text(let t): act(["do": "text", "text": .string(t)])
            case .backspace(let n): for _ in 0..<min(n, 200) { act(["do": "key", "key": "Backspace"]) }
            }
        }
    }

    func key(_ name: String) { act(["do": "key", "key": .string(name)]) }
    func go(_ where_: String) { act(["do": .string(where_)]) }

    /// Looks at another tab. With control it is also brought to the front in the browser, as a tap on it would.
    func choose(_ t: BrowserStatus.Tab) {
        tab = t.id
        drop()
        askedAt = .distantPast
        if mine { act(["do": "switch"]) }
    }

    func close(_ t: BrowserStatus.Tab) {
        guard mine, let token else { return }
        let before = acts
        acts = Task {
            await before?.value
            do {
                _ = try await self.call(.act, ["do": "close", "tab": .string(t.id), "token": .string(token)])
                if self.tab == t.id { self.tab = nil }
            } catch let s as Said {
                self.say(s.words)
            } catch {
                self.say(error.friendly)
            }
            self.statusAt = .distantPast
        }
    }
}

// MARK: Sample browser

/// A browser that exists only in the sample data, so the view can be tried, tested and shown without a computer.
/// It answers the same calls the plugin does. Each kind of trouble can be asked for by name when testing.
private struct DemoBrowser {
    static let stage = ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_BROWSER"] ?? ""
    var you = false
    var touched = Date.now
    var typed = ""
    var focused = false
    var done = false
    var scrolled = 0.0
    var second = true
    var looking = "d1"
    var frames = 0
    var turnedAway = 0
    let started = Date.now

    mutating func answer(_ c: BrowserCall, _ asked: [String: JSONValue]) -> JSONValue {
        let p = JSONValue.object(asked)
        let stage = Self.stage
        if you, Date.now.timeIntervalSince(touched) > (stage == "idle" ? 6 : 180) { you = false }
        // Hermes goes on trying while the person has it, as a real run would.
        if you, stage == "away" { turnedAway = max(turnedAway, 2) }
        switch c {
        case .status:
            if stage == "real" {
                return [
                    "open": false, "control": "hermes", "tabs": [],
                    "why":
                        "Hermes is set to use your own Chrome profile, so there is no view of it here. The view only ever shows the browser Hermes keeps for itself.",
                ]
            }
            if stage == "closed" { return ["open": false, "control": "hermes", "tabs": []] }
            var tabs: [JSONValue] = [
                [
                    "id": "d1", "title": .string(done ? "You’re signed in" : "Confirm it’s you"),
                    "site": "air.example.com",
                ]
            ]
            if second { tabs.append(["id": "d2", "title": "Fares from Cleveland", "site": "fares.example.com"]) }
            return [
                "open": true, "control": you ? "you" : "hermes", "tabs": .array(tabs),
                "doing": [
                    "session": "demo-live",
                    "seconds_ago": .number(Date.now.timeIntervalSince(started).truncatingRemainder(dividingBy: 20)),
                ],
                "waiting": turnedAway > 0 ? ["session": "demo-live", "count": .number(Double(turnedAway))] : .null,
                "idle_left": you
                    ? .number(max(0, (stage == "idle" ? 6 : 180) - Date.now.timeIntervalSince(touched))) : .null,
            ]
        case .frame:
            if stage == "closed" || stage == "real" { return ["error": "Hermes’s browser isn’t open right now."] }
            frames += 1
            if stage == "frozen", frames > 3 {
                return ["error": "The browser didn’t answer. It may be busy, or the tab may have closed."]
            }
            let tab = p["tab"].string ?? looking
            let jpeg = Self.draw(self, tab: tab).jpegData(compressionQuality: 0.6) ?? Data()
            return [
                "jpeg": .string(jpeg.base64EncodedString()), "width": 960, "height": 600, "view_width": 1280,
                "view_height": 800, "tab": .string(tab),
                "title": .string(tab == "d2" ? "Fares from Cleveland" : done ? "You’re signed in" : "Confirm it’s you"),
                "site": .string(tab == "d2" ? "fares.example.com" : "air.example.com"),
                "control": you ? "you" : "hermes",
            ]
        case .take:
            you = true
            touched = .now
            turnedAway = 0
            return ["control": "you", "token": "demo", "seconds": 45]
        case .give:
            you = false
            let waited: JSONValue =
                turnedAway > 0 ? ["session": "demo-live", "count": .number(Double(turnedAway))] : .null
            if p["token"].isNull { turnedAway = 0 }
            return ["control": "hermes", "waiting": waited]
        case .act:
            guard you else { return ["error": "Hermes has the browser. Tap Take control to use it yourself."] }
            touched = .now
            let tab = p["tab"].string ?? looking
            switch p["do"].string {
            case "tap":
                guard tab == "d1", let x = p["x"].number, let y = p["y"].number else {
                    return ["ok": true, "focus": nil]
                }
                let at = CGPoint(x: x * 1280, y: y * 800 + scrolled)
                focused = Self.field.contains(at) && !done
                if Self.button.contains(at), !typed.isEmpty { done = true }
                // As a newer plugin answers: what has focus after the tap, or null for nothing to type into.
                return [
                    "ok": true,
                    "focus": focused
                        ? [
                            "type": "text", "inputmode": "numeric", "autocomplete": "one-time-code", "maxlength": 6,
                            "placeholder": "Code",
                        ] : nil,
                ]
            case "text": if focused, !done { typed += p["text"].string ?? "" }
            case "key":
                if p["key"].string == "Backspace", focused, !typed.isEmpty { typed.removeLast() }
                if p["key"].string == "Enter", focused, !typed.isEmpty { done = true }
            case "scroll": scrolled = max(0, min(700, scrolled + (p["dy"].number ?? 0)))
            case "back": done = false
            case "reload":
                typed = ""
                focused = false
            case "switch": looking = tab
            case "close":
                if tab == "d1" {
                    return ["error": "That is the browser’s last tab. It stays, so the browser keeps a window."]
                }
                second = false
                looking = "d1"
            default: break
            }
            return ["ok": true]
        }
    }

    static let field = CGRect(x: 380, y: 330, width: 520, height: 64)
    static let button = CGRect(x: 380, y: 420, width: 520, height: 60)

    /// A plain sign-in page, drawn rather than fetched: the sample makes no connection to anything.
    static func draw(_ b: DemoBrowser, tab: String) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 960, height: 600), format: format).image { c in
            let g = c.cgContext
            g.scaleBy(x: 0.75, y: 0.75)
            UIColor.white.setFill()
            g.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
            g.translateBy(x: 0, y: -b.scrolled)
            func text(
                _ s: String, _ at: CGPoint, _ size: CGFloat, _ weight: UIFont.Weight = .regular,
                _ color: UIColor = .black
            ) {
                (s as NSString).draw(
                    at: at,
                    withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
            }
            UIColor(red: 0.09, green: 0.2, blue: 0.36, alpha: 1).setFill()
            g.fill(CGRect(x: 0, y: 0, width: 1280, height: 84))
            text(tab == "d2" ? "Riverbend Fares" : "Riverbend Air", CGPoint(x: 48, y: 24), 30, .semibold, .white)
            if tab == "d2" {
                text("Fares from Cleveland", CGPoint(x: 48, y: 130), 44, .bold)
                for (i, row) in [
                    "Chicago  ·  Fri 8:10  ·  $118", "Denver  ·  Sat 6:45  ·  $204", "Boston  ·  Sun 9:30  ·  $156",
                    "Austin  ·  Mon 7:05  ·  $231",
                ].enumerated() {
                    UIColor(white: 0.95, alpha: 1).setFill()
                    UIBezierPath(roundedRect: CGRect(x: 48, y: 220 + i * 96, width: 1184, height: 76), cornerRadius: 14)
                        .fill()
                    text(row, CGPoint(x: 76, y: 240 + CGFloat(i) * 96), 28)
                }
                return
            }
            if b.done {
                text("You’re signed in", CGPoint(x: 380, y: 190), 46, .bold)
                text("Thanks. You can close this page or carry on.", CGPoint(x: 380, y: 260), 26, .regular, .darkGray)
            } else {
                text("Confirm it’s you", CGPoint(x: 380, y: 170), 46, .bold)
                text("Enter the 6-digit code we sent to your phone.", CGPoint(x: 380, y: 240), 26, .regular, .darkGray)
                let box = UIBezierPath(roundedRect: field, cornerRadius: 12)
                (b.focused ? UIColor.systemBlue : UIColor.lightGray).setStroke()
                box.lineWidth = b.focused ? 4 : 2
                box.stroke()
                text(
                    b.typed.isEmpty ? "Code" : b.typed, CGPoint(x: 400, y: 344), 30, .regular,
                    b.typed.isEmpty ? .lightGray : .black)
                UIColor(red: 0.09, green: 0.2, blue: 0.36, alpha: b.typed.isEmpty ? 0.4 : 1).setFill()
                UIBezierPath(roundedRect: button, cornerRadius: 12).fill()
                text("Continue", CGPoint(x: 580, y: 434), 28, .semibold, .white)
            }
            for i in 0..<9 {
                UIColor(white: 0.93, alpha: 1).setFill()
                UIBezierPath(
                    roundedRect: CGRect(x: 380, y: 600 + i * 90, width: i % 3 == 2 ? 330 : 520, height: 22),
                    cornerRadius: 11
                ).fill()
            }
        }
    }
}
