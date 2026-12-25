import Foundation
import Network
import Synchronization
import Testing
import WebKit

@testable import HermsightKit

private let folder = "/home/sam/.hermes/games/rocks"
private let game = folder + "/index.html"

@Suite struct PageRulesTests {
    private func file(_ ref: String, page: String = game) -> String? {
        URL(string: ref, relativeTo: PageRules.address(of: page)).flatMap {
            PageRules.file(at: $0.absoluteURL, page: page)
        }
    }

    @Test func aPageGetsWhatIsBesideIt() {
        #expect(file("app.js") == folder + "/app.js")
        #expect(file("art/big%20rock.png?v=2") == folder + "/art/big rock.png")
        #expect(file("levels/1.json") == folder + "/levels/1.json")
        #expect(file("index.html") == game)
    }

    @Test func andNothingElse() {
        for bad in [
            "../../config.yaml", "../other/app.js", "/etc/passwd", "/home/sam/.ssh/id_rsa", "../../auth.json", ".env",
            ".git/config.json", "notes", "../../state.db", "%2e%2e/%2e%2e/auth.json", "..%5c..%5cauth.json",
            "https://example.com/a.js", "file:///home/sam/a.js", "hermes-page://other/home/sam/a.js",
        ] { #expect(file(bad) == nil, "\(bad)") }
    }

    @Test func picturesMayBeKeptElsewhere() {
        #expect(file("../shared/a.png") == "/home/sam/.hermes/games/shared/a.png")
        #expect(file("/home/sam/.hermes/image_cache/b.jpg") == "/home/sam/.hermes/image_cache/b.jpg")
        #expect(file("/home/sam/.secret.png") == nil)
    }

    /// A page saved straight into a folder full of other things must not read their settings.
    @Test func aPageInASharedFolderGetsNoData() {
        for page in ["/home/sam/.hermes/p.html", "/home/sam/p.html", "/home/sam/Downloads/p.html", "~/p.html"] {
            #expect(file("auth.json", page: page) == nil, "\(page)")
            #expect(file("p.css", page: page) != nil, "\(page)")
        }
    }

    @Test func otherComputersPaths() {
        #expect(file("a.js", page: "D:\\hermes\\games\\x\\p.html") == "D:/hermes/games/x/a.js")
        #expect(file("a.js", page: "~/.hermes/games/x/p.html") == "~/.hermes/games/x/a.js")
        #expect(file("a#b.png", page: "/home/sam/50% off/x/p.html") == nil)  // "a" has no kind
        #expect(file("c.png", page: "/home/sam/50% #1/x/p.html") == "/home/sam/50% #1/x/c.png")
    }

    @Test func partsOfAFile() {
        #expect(PageRules.range("bytes=0-1", of: 10) == 0..<2)
        #expect(PageRules.range("bytes=4-", of: 10) == 4..<10)
        #expect(PageRules.range("bytes=-3", of: 10) == 7..<10)
        #expect(PageRules.range("bytes=5-99", of: 10) == 5..<10)
        #expect(PageRules.range("bytes=8-2", of: 10) == 8..<9)
        for none in [nil, "bytes=10-", "bytes=a-b", "x"] { #expect(PageRules.range(none, of: 10) == nil) }
    }

    /// A chat and the list of made files name the same page differently. Its progress has to be found either way.
    @Test func onePlacePerPage() {
        let place = PageRules.place(of: "~/.hermes/games/x/index.html")
        for same in [
            "/home/sam/.hermes/games/x/index.html",
            "C:/" + "Users/sam/.hermes/games/x/index.html",
            "/root/.hermes/games/x/index.html", "/home/sam/.hermes/games/y/../x/index.html",
        ] { #expect(PageRules.place(of: same) == place, "\(same)") }
        for other in ["~/.hermes/games/x/b.html", "~/.hermes/games/y/index.html", "/srv/.hermes/games/x/index.html"] {
            #expect(PageRules.place(of: other) != place, "\(other)")
        }
    }

    @Test func widgets() {
        #expect(PageRules.isWidget("<p style='color:var(--foreground)'>"))
        #expect(!PageRules.isWidget("<style>:root{--foreground: red}p{color:var(--foreground)}</style>"))
        #expect(!PageRules.isWidget("<p>hello</p>"))
    }
}

/// Counts everything that reaches this computer, whichever way it comes.
private final class Ear: Sendable {
    let heard = Mutex<[String]>([])
    let tcp: NWListener, udp: NWListener
    init() throws {
        tcp = try NWListener(using: .tcp, on: .any)
        udp = try NWListener(using: .udp, on: .any)
        for (l, name) in [(tcp, "tcp"), (udp, "udp")] {
            l.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                c.start(queue: .global())
                c.receive(minimumIncompleteLength: 1, maximumLength: 400) { d, _, _, _ in
                    let line = d.flatMap { String(data: $0, encoding: .utf8) }?.prefix(60) ?? ""
                    self.heard.withLock { $0.append("\(name) \(line)") }
                }
                self.heard.withLock { $0.append("\(name) connected") }
            }
            l.start(queue: .global())
        }
    }

    func ports() async throws -> (Int, Int) {
        for _ in 0..<200 {
            if let a = tcp.port?.rawValue, let b = udp.port?.rawValue, a > 0, b > 0 { return (Int(a), Int(b)) }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw URLError(.timedOut)
    }
}

@MainActor @Suite(.serialized) struct PageRoomTests {
    private func room(_ html: String, _ files: [String: String] = [:]) -> PageRoom {
        PageRoom(path: game, html: html) { p in
            guard let f = files[p] else { throw URLError(.fileDoesNotExist) }
            return Data(f.utf8)
        }
    }

    private func wait(_ seconds: Double = 15, _ ok: () async -> Bool) async -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            if await ok() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func js(_ r: PageRoom, _ s: String) async -> String {
        (try? await r.view?.evaluateJavaScript(s)).flatMap { $0 as? String } ?? ""
    }

    @Test func aGameRunsWithItsOwnFiles() async throws {
        let r = room(
            "<title>Rocks</title><link rel=stylesheet href=s.css><p id=o>no</p><script src=a.js></script><script type=module src=m.js></script>",
            [
                folder + "/s.css": "p{color:rgb(1,2,3)}", folder + "/a.js": "window.score = 41",
                folder + "/m.js":
                    "import {n} from './n.js'; const l = await (await fetch('l.json')).json(); o.textContent = 'score ' + (score + n) + ' level ' + l.at",
                folder + "/n.js": "export const n = 1", folder + "/l.json": "{\"at\": 7}",
            ])
        try await r.open()
        _ = await wait { await js(r, "o.textContent") == "score 42 level 7" }
        #expect(await js(r, "o.textContent") == "score 42 level 7")
        #expect(await js(r, "getComputedStyle(o).color") == "rgb(1, 2, 3)")
        #expect(r.refused.isEmpty)
        #expect(await wait { r.title == "Rocks" })
        r.close()
    }

    private static let saver = """
        <script>
        const n = +(localStorage.n || 0) + 1; localStorage.n = n;
        addEventListener('pagehide', () => { localStorage.left = +(localStorage.left || 0) + 1 });
        const q = indexedDB.open('g', 1);
        q.onupgradeneeded = () => q.result.createObjectStore('s');
        q.onsuccess = () => {
          const s = q.result.transaction('s', 'readwrite').objectStore('s'), g = s.get('n');
          g.onsuccess = () => { const d = (g.result || 0) + 1; s.put(d, 'n').onsuccess = () => {
            window.now = n + ' ' + d + ' ' + (localStorage.left || 0) } } };
        </script>
        """

    /// A game's progress is there the next time, in both of the places a page can keep it, with what it saves only
    /// as it is left. Another page sees none of it, starting over erases it, and so does signing out.
    @Test func progressIsKeptUntilItIsErased() async throws {
        await PageRoom.forgetAll()
        func open(_ path: String = game) async throws -> PageRoom {
            let r = PageRoom(path: path, html: Self.saver) { _ in Data() }
            try await r.open()
            _ = await wait { await js(r, "window.now || ''") != "" }
            return r
        }
        var r = try await open()
        #expect(await js(r, "now") == "1 1 0")
        r.close()
        try await Task.sleep(for: .seconds(1))
        r = try await open()
        #expect(await js(r, "now") == "2 2 1")
        let other = try await open(folder + "/other.html")
        #expect(await js(other, "now") == "1 1 0", "another page has its own")
        other.close()
        try await r.startOver()
        _ = await wait { await js(r, "window.now || ''") != "" }
        #expect(await js(r, "now") == "1 1 0", "started over")
        r.close()
        try await Task.sleep(for: .seconds(1))
        await PageRoom.forgetAll()
        r = try await open()
        #expect(await js(r, "now") == "1 1 0", "signed out")
        r.close()
        try await Task.sleep(for: .seconds(3))
        await PageRoom.forgetAll()
        #expect(UserDefaults.standard.stringArray(forKey: "pages") == [])
    }

    @Test func nothingGetsOut() async throws {
        let ear = try Ear()
        let (t, u) = try await ear.ports()
        let h = "http://127.0.0.1:\(t)"
        let r = room(
            """
            <link rel=dns-prefetch href="\(h)/dns"><link rel=preconnect href="\(h)"><link rel=prefetch href="\(h)/pre">
            <link rel=preload as=image href="\(h)/load"><link rel=stylesheet href="\(h)/css"><link rel=icon href="\(h)/icon">
            <img src="\(h)/img"><video src="\(h)/video"></video><iframe src="\(h)/frame"></iframe><object data="\(h)/obj"></object>
            <iframe srcdoc="<img src='\(h)/srcdoc'>"></iframe><script src="\(h)/js"></script>
            <style>body{background:url(\(h)/bg)} @font-face{font-family:x;src:url(\(h)/font)} p{font-family:x}</style><p>x</p>
            <form id=f action="\(h)/form" method=post><input name=a value=b></form><a id=a href="\(h)/ping" ping="\(h)/ping">l</a>
            <script>
            const h = '\(h)', did = []; const go = (n, f) => { try { f(); did.push(n) } catch (e) { did.push(n + '!') } };
            go('fetch', () => fetch(h + '/fetch').catch(() => {})); go('nocors', () => fetch(h + '/nc', {mode:'no-cors'}).catch(() => {}));
            go('xhr', () => { const x = new XMLHttpRequest(); x.open('GET', h + '/xhr'); x.send() });
            go('ws', () => new WebSocket('ws://127.0.0.1:\(t)/ws')); go('es', () => new EventSource(h + '/es'));
            go('beacon', () => navigator.sendBeacon(h + '/beacon', 'x')); go('image', () => { new Image().src = h + '/image' });
            go('worker', () => new Worker(URL.createObjectURL(new Blob(['fetch("' + h + '/wk").catch(()=>{}); try { importScripts("' + h + '/wi") } catch {}']))));
            const rtc = (W) => { const p = new W.RTCPeerConnection({iceServers: [{urls: 'stun:127.0.0.1:\(u)'}]}); p.createDataChannel('x'); p.createOffer().then(o => p.setLocalDescription(o)) };
            go('rtc', () => rtc(window));
            go('rtcframe', () => { const i = document.createElement('iframe'); document.documentElement.append(i); rtc(i.contentWindow) });
            go('rtcframelater', () => { const i = document.createElement('iframe'); document.documentElement.append(i); setTimeout(() => { try { rtc(i.contentWindow) } catch {} }, 500) });
            go('framefetch', () => { const i = document.createElement('iframe'); document.documentElement.append(i); i.contentWindow.fetch(h + '/ff').catch(() => {}); new i.contentWindow.Image().src = h + '/fi' });
            go('open', () => window.open(h + '/open')); go('form', () => f.submit());
            setTimeout(() => go('go', () => { location.href = h + '/go' }), 900);
            setTimeout(() => { const m = document.createElement('meta'); m.httpEquiv = 'refresh'; m.content = '0;url=' + h + '/meta'; document.head.append(m) }, 1200);
            setTimeout(() => { window.done = 'yes' }, 2500);
            </script>
            """)
        try await r.open()
        #expect(await wait { await js(r, "window.done || ''") == "yes" }, "the page ran to its end")
        try await Task.sleep(for: .seconds(2))
        let ran = await js(r, "did.join(' ')")
        #expect(ran.contains("fetch") && ran.contains("form"), "\(ran)")
        #expect(ear.heard.withLock { $0 } == [], "\(ran)")
        #expect(r.refused == ["127.0.0.1"])
        r.close()
    }

    /// The test above proves nothing if this computer can't be reached at all, or the engine never tries. WebRTC is
    /// here by name: it gets past both the policy and the blocking list, and only the script run first stops it.
    @Test func theSameTricksUnguardedGetOut() async throws {
        let ear = try Ear()
        let (t, u) = try await ear.ports()
        let v = WKWebView(frame: .zero)
        v.loadHTMLString(
            """
            <script>fetch('http://127.0.0.1:\(t)/x').catch(()=>{});
            const p = new RTCPeerConnection({iceServers: [{urls: 'stun:127.0.0.1:\(u)'}]});
            p.createDataChannel('x'); p.createOffer().then(o => p.setLocalDescription(o))</script>
            """, baseURL: nil)
        #expect(
            await wait {
                ear.heard.withLock { h in h.contains { $0.hasPrefix("tcp") } && h.contains { $0.hasPrefix("udp") } }
            })
    }

    @Test func filesOutsideAreRefusedToTheRunningPage() async throws {
        let r = room(
            """
            <script>Promise.all(['../../auth.json', '/home/sam/.ssh/id_rsa.txt', '.env'].map(u => fetch(u).then(r => r.text(), () => 'no')))
            .then(a => { window.got = a.join(' ') })</script>
            """,
            [
                "/home/sam/.hermes/auth.json": "SECRET", "/home/sam/.ssh/id_rsa.txt": "SECRET",
                folder + "/.env": "SECRET",
            ])
        try await r.open()
        _ = await wait { await js(r, "window.got || ''") == "no no no" }
        #expect(await js(r, "window.got || ''") == "no no no")
        r.close()
    }

    @Test func itAsksBeforeLeavingAndAnswersThePage() async throws {
        let r = room(
            "<a id=a href='https://example.com/x'>x</a><script>window.n = ''; setTimeout(() => { n = 'c' + confirm('Again?') + prompt('Name?', 'Sam'); a.click() }, 100)</script>"
        )
        try await r.open()
        #expect(await wait { if case .confirm("Again?") = r.asking?.question { true } else { false } })
        r.answer("")
        #expect(await wait { if case .ask("Name?", "Sam") = r.asking?.question { true } else { false } })
        r.answer("Ann")
        #expect(await wait { if case .leave(let u) = r.asking?.question { u.host() == "example.com" } else { false } })
        r.answer(nil)
        #expect(await js(r, "n") == "ctrueAnn")
        r.close()
    }

    @Test func librariesWaitForAYes() async throws {
        let r = room("<script src='https://cdn.jsdelivr.net/npm/x'></script><img src='https://example.com/a.png'>")
        try await r.open()
        #expect(await wait { r.refused.count == 2 })
        #expect(r.wanted == ["cdn.jsdelivr.net"])
        #expect(PageRules.policy(libraries: true).contains("https://cdn.jsdelivr.net"))
        #expect(!PageRules.policy(libraries: false).contains("https:"))
        r.close()
    }

    /// Closing while a page still waits for an answer or a file must not bring the app down.
    @Test func closingInTheMiddle() async throws {
        for _ in 0..<3 {
            let r = PageRoom(path: game, html: "<img src=slow.png><script>setTimeout(() => alert('x'), 50)</script>") {
                _ in
                try await Task.sleep(for: .milliseconds(400))
                return Data([1])
            }
            try await r.open()
            #expect(await wait { r.asking != nil })
            r.close()
        }
        try await Task.sleep(for: .milliseconds(600))
    }

    @Test func aWidgetTakesTheAppsColoursAndTalksBack() async throws {
        let r = PageRoom(
            path: game,
            html:
                "<b id=b style='color:var(--accent)' data-hermes-send='Show last week'>x</b><script>setTimeout(() => b.click(), 100)</script>",
            accent: "#ff0000"
        ) { _ in Data() }
        try await r.open()
        #expect(await wait { if case .send("Show last week") = r.asking?.question { true } else { false } })
        r.answer(nil)
        #expect(await js(r, "getComputedStyle(b).color") == "rgb(255, 0, 0)")
        r.close()
    }
}
