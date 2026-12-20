import Foundation
import Testing

@testable import HermsightKit

/// The view of Hermes's browser always says what it is showing and how old it is, and a touch lands where the
/// finger was.
@Suite struct BrowserLookTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func screen(
        online: Bool = true, status: BrowserStatus? = nil, age: Double? = nil, problem: BrowserProblem? = nil
    ) -> BrowserScreen {
        BrowserScreen(
            .init(online: online, status: status, pictureAt: age.map { now.addingTimeInterval(-$0) }, problem: problem),
            now: now)
    }
    func open(you: Bool = false) -> BrowserStatus {
        BrowserStatus([
            "open": true, "control": you ? "you" : "hermes",
            "tabs": [["id": "t1", "title": "Checkout", "site": "shop.example.com"]],
        ])
    }

    @Test func itReadsWhatTheComputerSays() {
        let s = BrowserStatus([
            "open": true, "control": "you", "idle_left": 140,
            "tabs": [
                ["id": "t1", "title": "Checkout", "site": "shop.example.com"], ["id": "t2", "title": "", "site": ""],
                ["title": "no id"],
            ],
            "doing": ["session": "s1", "seconds_ago": 12], "waiting": ["session": "s1", "count": 2],
        ])
        #expect(s.isOpen && s.youHaveIt && s.isInUse)
        #expect(
            s.tabs.map(\.name) == ["Checkout", "New tab"], "a tab with no id can't be asked for, so it isn't listed")
        #expect(s.chat == "s1" && s.secondsAgo == 12)
        #expect(s.waitingChat == "s1" && s.turnedAway == 2)
        #expect(s.idleLeft == 140)
        let quiet = BrowserStatus(["open": true, "control": "hermes", "doing": ["session": "s1", "seconds_ago": 500]])
        #expect(!quiet.isInUse, "a browser left open since this morning isn't put in front of anyone")
        #expect(!BrowserStatus(JSONValue.null).isOpen)
        #expect(BrowserStatus(["open": false, "why": "Hermes is set to use your own Chrome profile."]).why != nil)
    }

    @Test func aPictureNeedsToBeAPicture() {
        let jpeg = Data(repeating: 7, count: 400).base64EncodedString()
        let shot = BrowserShot([
            "jpeg": .string(jpeg), "width": 720, "height": 450, "view_width": 1280, "view_height": 800, "tab": "t1",
            "title": "Checkout", "site": "shop.example.com", "control": "you", "idle_left": 60,
        ])
        #expect(shot?.jpeg.count == 400)
        #expect(shot?.viewHeight == 800 && shot?.youHaveIt == true && shot?.idleLeft == 60)
        #expect(BrowserShot(["jpeg": "not base64 !!", "width": 720, "height": 450, "tab": "t1"]) == nil)
        #expect(BrowserShot(["jpeg": .string(jpeg), "width": 0, "height": 450, "tab": "t1"]) == nil)
        #expect(BrowserShot(["error": "Hermes’s browser isn’t open right now."]) == nil)
        // An older plugin doesn't say the page's own size. The picture's stands in.
        #expect(BrowserShot(["jpeg": .string(jpeg), "width": 720, "height": 450, "tab": "t1"])?.viewHeight == 450)
    }

    @Test func whileItWorksItSaysWhoHasIt() {
        let h = screen(status: open(), age: 0.4)
        #expect(h.phase == .live && h.headline == "Hermes has control" && h.canTakeControl && h.keepsPicture)
        let y = screen(status: open(you: true), age: 0.4)
        #expect(y.headline == "You have control" && !y.canTakeControl)
    }

    @Test func beforeTheFirstPictureItSaysItIsConnecting() {
        let s = screen()
        #expect(s.phase == .connecting && !s.headline.isEmpty && !s.detail.isEmpty)
        #expect(!s.canTakeControl, "nothing to take until there is something to see")
    }

    @Test func anOldPictureSaysHowOldItIs() {
        let s = screen(status: open(), age: 12)
        #expect(s.phase == .stale && s.headline == "Picture from 12 sec ago" && s.age == 12 && s.keepsPicture)
        #expect(!s.canTakeControl, "a tap on an old picture could land on something that has moved")
        #expect(screen(status: open(), age: 200).headline == "Picture from 3 min ago")
        let told = screen(status: open(), age: 9, problem: .words("The browser didn’t answer. It may be busy."))
        #expect(told.detail == "The browser didn’t answer. It may be busy.")
    }

    @Test func whenTheComputerCannotBeReachedItSaysSoAndKeepsTheLastPicture() {
        let s = screen(online: false, status: open(you: true), age: 30)
        #expect(s.phase == .unreachable && s.headline == "Can’t reach your computer" && s.keepsPicture && s.age == 30)
        #expect(!s.canTakeControl)
        let none = screen(online: false)
        #expect(none.phase == .unreachable && !none.keepsPicture)
        #expect(screen(status: open(), age: 1, problem: .offline).phase == .unreachable)
    }

    @Test func aClosedBrowserIsNotAnError() {
        let s = screen(status: BrowserStatus(["open": false, "control": "hermes", "tabs": []]))
        #expect(s.phase == .closed && s.headline == "Hermes’s browser isn’t open")
        #expect(s.detail.contains("opens when Hermes next uses"))
        // Even with a picture left over from before it closed.
        #expect(screen(status: BrowserStatus(["open": false]), age: 2).phase == .closed)
    }

    @Test func thePersonsOwnChromeIsNeverShown() {
        let why = "Hermes is set to use your own Chrome profile, so there is no view of it here."
        let s = screen(status: BrowserStatus(["open": false, "why": .string(why)]))
        #expect(s.phase == .noView && s.detail == why && !s.canTakeControl)
    }

    @Test func anOlderPluginIsNamedAsTheCause() {
        let missing = BrowserProblem(HermesError.rpc(code: -32601, reason: "", message: "Method not found"))
        #expect(missing == .noPlugin)
        #expect(
            BrowserProblem(HermesError.rpc(code: 4004, reason: "unknown_method", message: "unknown method"))
                == .noPlugin)
        let s = screen(status: nil, problem: .noPlugin)
        #expect(s.phase == .needsPlugin && s.detail.contains("1.12"))
        #expect(BrowserProblem(HermesError.closed) == .offline)
        #expect(
            BrowserProblem(HermesError.rpc(code: 4003, reason: "forbidden", message: "This sign-in can’t do that."))
                == .words("This sign-in can’t do that."))
        if case .words(let w) = BrowserProblem(HermesError.timeout("plugin.hermsight-push.browser.frame")) {
            #expect(!w.contains("plugin."), "no method names in front of the person")
        } else {
            Issue.record("a slow answer is not a lost connection")
        }
    }

    @Test func aTouchLandsWhereTheFingerWas() {
        let p = BrowserTouch.share(x: 107.5, y: 67, width: 430, height: 268)
        #expect(p?.x == 0.25 && p?.y == 0.25)
        #expect(BrowserTouch.share(x: -1, y: 10, width: 430, height: 268) == nil)
        #expect(BrowserTouch.share(x: 431, y: 10, width: 430, height: 268) == nil)
        #expect(BrowserTouch.share(x: 10, y: 10, width: 0, height: 0) == nil)
    }

    @Test func aSwipeMovesThePageTheWayTheFingerWent() {
        // A finger moving up a quarter of the picture moves a quarter of the page down.
        #expect(BrowserTouch.scroll(swipe: -67, shownHeight: 268, viewHeight: 800) == 200)
        #expect(BrowserTouch.scroll(swipe: 67, shownHeight: 268, viewHeight: 800) == -200)
        #expect(BrowserTouch.scroll(swipe: -5000, shownHeight: 268, viewHeight: 800) == 3000, "one swipe, not a flight")
        #expect(BrowserTouch.scroll(swipe: 10, shownHeight: 0, viewHeight: 800) == 0)
    }

    @Test func aWidePageCanFillTheHeightOfAnUprightPhone() {
        let fitted = BrowserTouch.size(picture: (1280, 800), room: (430, 700), zoomed: false)
        #expect(fitted.width == 430 && abs(fitted.height - 268.75) < 0.01)
        let zoomed = BrowserTouch.size(picture: (1280, 800), room: (430, 700), zoomed: true)
        #expect(abs(zoomed.height - 700) < 0.01 && zoomed.width > 1000)
        #expect(BrowserTouch.canZoom(picture: (1280, 800), room: (430, 700)))
        #expect(!BrowserTouch.canZoom(picture: (1280, 800), room: (932, 600)), "on its side the page already fills it")
        #expect(BrowserTouch.size(picture: (0, 0), room: (430, 700), zoomed: true) == (0, 0))
    }

    @Test func typingOnThePhoneBecomesTypingOnThePage() {
        #expect(BrowserTyping.steps(from: "", to: "4") == [.text("4")])
        #expect(BrowserTyping.steps(from: "48", to: "482") == [.text("2")])
        #expect(BrowserTyping.steps(from: "482", to: "48") == [.backspace(1)])
        #expect(
            BrowserTyping.steps(from: "teh", to: "the") == [.backspace(2), .text("he")], "autocorrect swapped a word")
        #expect(BrowserTyping.steps(from: "same", to: "same") == [])
        #expect(BrowserTyping.steps(from: "a👍🏽", to: "a") == [.backspace(1)], "one press per thing the person sees")
        let pasted = BrowserTyping.steps(from: "", to: String(repeating: "x", count: 4500))
        #expect(pasted.count == 3, "a long paste goes in pieces the computer accepts")
    }

    @Test func aSignInOrACodeCanBeDoneByHand() {
        for ask in [
            "Enter the 6-digit code Sodexo texted you", "The site wants you to sign in", "It is asking for a password",
            "There is a captcha I can’t pass", "Log in to continue", "What is the verification code?",
        ] { #expect(BrowserHint.fits(ask), "\(ask)") }
        for ask in ["Which of these two flights?", "Should I delete the old installers?", "Decode this for me"] {
            #expect(!BrowserHint.fits(ask), "\(ask)")
        }
        #expect(BrowserHint.handedBack(note: "  ").hasSuffix("where the page is now."))
        #expect(BrowserHint.handedBack(note: "signed in").hasSuffix("What I did: signed in"))
    }

    /// A tap on a field raises the keyboard, and a field for a code gets the number pad.
    @Test func aTapOnAFieldRaisesTheRightKeyboard() {
        func f(_ focus: JSONValue, asked: String = "") -> BrowserField {
            BrowserField.after(tap: ["ok": true, "focus": focus], asked: asked)
        }
        #expect(f(nil) == .none, "the computer says the tap didn’t land in a field")
        #expect(f(["type": "text", "name": "email"]) == .text)
        #expect(f(["type": "password"]) == .secret)
        #expect(f(["type": "text", "autocomplete": "one-time-code"]) == .code)
        #expect(f(["type": "text", "inputmode": "numeric"]) == .code)
        #expect(f(["type": "number"]) == .code)
        #expect(f(["type": "text", "maxlength": 6]) == .code, "a short field")
        #expect(f(["type": "tel", "maxlength": 8, "placeholder": "Code"]) == .code)
        #expect(f(["type": "text", "maxlength": 40, "placeholder": "Your name"]) == .text)
        #expect(f(["type": "text", "label": "Verification code"]) == .code)
        #expect(f(["type": "text", "name": "zip", "maxlength": 5], asked: "") == .code, "short and nothing else known")
        #expect(f(["type": "email", "maxlength": 6]) == .text, "an email field is never a code")
        #expect(f(["type": "text", "name": "q"], asked: "Enter the 6-digit code") == .text, "the field says otherwise")
        // A computer that doesn't say what was tapped: raise the keyboard, and go by what Hermes asked for.
        #expect(BrowserField.after(tap: ["ok": true]) == .text)
        #expect(BrowserField.after(tap: ["ok": true], asked: "Enter the 6-digit code Contoso texted you") == .code)
        #expect(
            BrowserField.after(tap: ["ok": true], asked: "Confirm it’s you. What is the verification code?") == .code)
        #expect(BrowserField.after(tap: ["ok": true], asked: "Decode this for me") == .text)
        #expect(BrowserField.after(tap: ["error": "Hermes has the browser."]) == .none)
    }

    @Test func onlyTheCodeIsPasted() {
        #expect(BrowserField.code(in: "Your Contoso code is 482913. It expires in 10 minutes.") == "482913")
        #expect(BrowserField.code(in: " 482 913 ") == "482913")
        #expect(BrowserField.code(in: "G-482913") == "482913")
        #expect(BrowserField.code(in: "4829") == "4829")
        #expect(BrowserField.code(in: "Call 216 555 0100 about 3 things") == nil, "not one code")
        #expect(BrowserField.code(in: "no digits") == nil)
        #expect(BrowserField.code(in: "ABC123") == "ABC123", "letters and digits together are a code too")
    }
}
