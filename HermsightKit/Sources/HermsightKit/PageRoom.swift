import Foundation
import Observation
import WebKit

/// Runs a page Hermes made, sealed off. This is the only web view the app runs itself, and the privacy check holds it to that.
///
/// The page's files are fetched from the person's own computer, over the connection the app already has. The engine is
/// given no other way out: every file carries a policy that names what may load, a second list drops any request that
/// is not for one of those files, and links leave the app only after a question. What a page saves, such as the progress
/// in a game, stays on the phone in a place of its own that no other page can read.
@MainActor @Observable public final class PageRoom: NSObject {
    public enum Question {
        case say(String)
        case confirm(String)
        case ask(String, String)
        /// The page wants to open an address in the browser.
        case leave(URL)
        /// A widget's button wants this said to Hermes.
        case send(String)
    }
    /// Something the page wants to ask the person. It waits until `answer` is called.
    public struct Asking: Identifiable {
        public let id = UUID()
        public let question: Question
        let reply: @MainActor (String?) -> Void
    }

    public private(set) var asking: Asking?
    /// Sites the page wanted things from and didn't get.
    public private(set) var refused: [String] = []
    public private(set) var isReady = false
    /// What the page calls itself. Its file is usually index.html.
    public private(set) var title = ""
    public private(set) var stopped = false
    public private(set) var usesLibraries = false
    /// Libraries the page would load if the person agrees.
    public var wanted: [String] { usesLibraries ? [] : refused.filter(PageRules.libraries.contains) }
    /// Goes up each time the page is started afresh.
    public private(set) var run = 0
    @ObservationIgnored public private(set) var view: WKWebView?

    private let path: String
    private let accent: String
    private let html: String
    private let fetch: @Sendable (String) async throws -> Data
    @ObservationIgnored private var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored private var kept: [String: Data] = [:]
    @ObservationIgnored private var naming: NSKeyValueObservation?
    @ObservationIgnored private var fetched = 0
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private let engine = Engine()

    /// `html` is the page itself; `fetch` brings one of its files from the computer.
    public init(
        path: String, html: String, accent: String = "#0a84ff",
        fetch: @escaping @Sendable (String) async throws -> Data
    ) {
        self.path = path
        self.html = html
        self.accent = accent
        self.fetch = fetch
        super.init()
        engine.room = self
    }

    /// Nothing is shown unless the blocking is in place first.
    public func open(libraries: Bool = false) async throws {
        close()
        let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: libraries ? "page-libraries" : "page",
            encodedContentRuleList: PageRules.blocking(libraries: libraries))
        guard let rules, let start = PageRules.address(of: path) else { throw URLError(.cannotLoadFromNetwork) }
        let c = WKWebViewConfiguration()
        let place = PageRules.place(of: path)
        Self.places.insert(place)  // written down first, so there is never a place that signing out doesn't know of
        c.websiteDataStore = WKWebsiteDataStore(forIdentifier: place)
        c.setURLSchemeHandler(engine, forURLScheme: PageRules.scheme)
        c.userContentController.add(rules)
        c.userContentController.add(engine, name: "page")
        c.userContentController.addUserScript(
            WKUserScript(source: Self.guardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if PageRules.isWidget(html) {
            let css = PageRules.theme(accent: accent)
            c.userContentController.addUserScript(
                WKUserScript(
                    source:
                        "(()=>{const s=document.createElement('style');s.textContent=`\(css)`;document.documentElement.prepend(s)})()",
                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.isFraudulentWebsiteWarningEnabled = false  // it would look addresses up
        c.mediaTypesRequiringUserActionForPlayback = .audio
        #if os(iOS)
            c.allowsInlineMediaPlayback = true
            c.dataDetectorTypes = []
        #endif
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 760), configuration: c)
        v.navigationDelegate = engine
        v.uiDelegate = engine
        v.allowsLinkPreview = false
        v.allowsBackForwardNavigationGestures = false
        usesLibraries = libraries
        if libraries { for h in refused { Self.note(h) } }
        refused = []
        stopped = false
        // The title can arrive after the page says it has finished.
        naming = v.observe(\.title, options: [.initial, .new]) { [weak self] v, _ in
            MainActor.assumeIsolated { self?.title = String((v.title ?? "").prefix(80)) }
        }
        view = v
        run += 1
        v.load(URLRequest(url: start))
    }

    private static func note(_ host: String) {
        if PageRules.libraries.contains(host), let u = URL(string: "https://" + host) {
            ConnectionLedger.shared.note(u, "Code or fonts for a page you opened")
        }
    }

    // MARK: What pages saved

    /// The places in use. WebKit can list them itself, but that call is known to crash.
    private static var places: Set<UUID> {
        get { Set((UserDefaults.standard.stringArray(forKey: "pages") ?? []).compactMap(UUID.init)) }
        set { UserDefaults.standard.set(newValue.map(\.uuidString).sorted(), forKey: "pages") }
    }

    /// Erases what this page saved and starts it again from the beginning.
    public func startOver() async throws {
        let old = view
        close()
        // Many games save as they are left. That has to happen before the erasing, not after it.
        for _ in 0..<40 where old?.url?.scheme != "about" || old?.isLoading == true {
            try await Task.sleep(for: .milliseconds(50))
        }
        await Self.empty(PageRules.place(of: path))
        try await open(libraries: usesLibraries)
    }

    /// Erases what every page saved, for signing out.
    public static func forgetAll() async {
        for p in places {
            await empty(p)
            try? await WKWebsiteDataStore.remove(forIdentifier: p)  // refused while its page is still closing
            places.remove(p)
        }
    }

    private static func empty(_ place: UUID) async {
        await WKWebsiteDataStore(forIdentifier: place).removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// Stops the page and lets go of everything it had in memory. What it saved stays.
    public func close() {
        answer(nil)
        for t in running.values { t.cancel() }
        running = [:]
        kept = [:]
        fetched = 0
        asked = 0
        isReady = false
        naming = nil
        guard let v = view else { return }
        v.stopLoading()
        v.uiDelegate = nil
        v.configuration.userContentController.removeAllScriptMessageHandlers()
        view = nil
        // Going to an empty page tells this one it is being left, which is when many games save.
        v.load(URLRequest(url: URL(string: "about:blank")!))
        Task { [engine] in
            try? await Task.sleep(for: .seconds(2))
            withExtendedLifetime((v, engine)) {}
        }
    }

    public func answer(_ s: String?) {
        guard let a = asking else { return }
        asking = nil
        a.reply(s)
    }

    /// One question at a time, and not without end: a page that keeps asking stops being heard.
    private func ask(_ q: Question, _ reply: @escaping @MainActor (String?) -> Void) {
        asked += 1
        guard asking == nil, asked <= 40 else { return reply(nil) }
        asking = Asking(question: q, reply: reply)
    }

    private func leave(_ url: URL?) {
        guard let url, ["https", "http", "mailto"].contains(url.scheme ?? ""), url.absoluteString.count < 2000 else {
            return
        }
        ask(.leave(url)) { _ in }
    }

    private func refuse(_ address: String) {
        guard let host = URL(string: address)?.host(), host != "page", !refused.contains(host), refused.count < 20
        else { return }
        refused.append(host)
    }

    private func bytes(_ url: URL) async throws -> Data {
        if url.path(percentEncoded: false) == PageRules.address(of: path)?.path(percentEncoded: false) {
            return Data(html.utf8)
        }
        guard let file = PageRules.file(at: url, page: path) else { throw URLError(.noPermissionsToReadFile) }
        if let d = kept[file] { return d }
        guard fetched < 200_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let d = try await fetch(file)
        fetched += d.count
        if d.count < 40_000_000 { kept[file] = d }
        return d
    }

    fileprivate func start(_ task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running[id] = Task { [weak self] in
            guard let self, let url = task.request.url else { return }
            do {
                let d = try await bytes(url)
                guard running[id] != nil else { return }  // stopped meanwhile: the engine must not hear from it again
                var head = [
                    "Content-Type": PageRules.type(of: url.path(percentEncoded: false)),
                    "Content-Security-Policy": PageRules.policy(libraries: usesLibraries),
                    "X-DNS-Prefetch-Control": "off", "Referrer-Policy": "no-referrer", "Accept-Ranges": "bytes",
                    "X-Content-Type-Options": "nosniff",
                ]
                let part = PageRules.range(task.request.value(forHTTPHeaderField: "Range"), of: d.count)
                let sent = part.map { d.subdata(in: $0) } ?? d
                head["Content-Length"] = "\(sent.count)"
                if let part { head["Content-Range"] = "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(d.count)" }
                guard
                    let r = HTTPURLResponse(
                        url: url, statusCode: part == nil ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: head)
                else { return }
                task.didReceive(r)
                task.didReceive(sent)
                task.didFinish()
            } catch {
                if running[id] != nil { task.didFailWithError(error) }
            }
            running[id] = nil
        }
    }

    fileprivate func stop(_ task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    /// Before any of the page's own code: takes away the one way out the two lists above don't cover, and says which
    /// sites were refused.
    static let guardScript = """
        (() => {
          const tell = (m) => { try { window.webkit.messageHandlers.page.postMessage(m) } catch {} };
          for (const n of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport'])
            try { Object.defineProperty(window, n, { value: undefined, configurable: false }) } catch {}
          document.addEventListener('securitypolicyviolation', (e) => tell({ refused: e.blockedURI }));
          if (window.top !== window) return;
          const send = (t) => tell({ send: String(t).slice(0, 4000) });
          window.hermes = Object.freeze({ send });
          document.addEventListener('click', (e) => {
            const el = e.target.closest?.('[data-hermes-send]');
            if (el) { e.preventDefault(); send(el.getAttribute('data-hermes-send')) }
          });
        })();
        """

    /// What the web engine talks to. It holds the room weakly, so closing the screen lets go of both.
    private final class Engine: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate,
        WKScriptMessageHandler
    {
        weak var room: PageRoom?

        func webView(_ v: WKWebView, start task: any WKURLSchemeTask) { room?.start(task) }
        func webView(_ v: WKWebView, stop task: any WKURLSchemeTask) { room?.stop(task) }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let room, let b = m.body as? [String: Any] else { return }
            if let r = b["refused"] as? String { room.refuse(r) }
            if let s = b["send"] as? String, !s.isEmpty { room.ask(.send(s)) { _ in } }
        }

        func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = a.request.url, !a.shouldPerformDownload else { return .cancel }
            if v !== room?.view { return url.absoluteString == "about:blank" ? .allow : .cancel }  // closed
            if url.scheme == PageRules.scheme { return .allow }
            if let f = a.targetFrame, !f.isMainFrame { return url.scheme == "about" ? .allow : .cancel }
            if a.navigationType == .linkActivated { room?.leave(url) } else { room?.refuse(url.absoluteString) }
            return .cancel
        }

        func webView(_ v: WKWebView, decidePolicyFor r: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            r.canShowMIMEType ? .allow : .cancel
        }

        func webView(_ v: WKWebView, didFinish n: WKNavigation!) { room?.isReady = true }
        func webView(_ v: WKWebView, didFail n: WKNavigation!, withError e: any Error) { room?.isReady = true }
        func webViewWebContentProcessDidTerminate(_ v: WKWebView) { room?.stopped = true }

        func webView(
            _ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
            windowFeatures w: WKWindowFeatures
        ) -> WKWebView? {
            if a.request.url?.scheme == PageRules.scheme { v.load(a.request) } else { room?.leave(a.request.url) }
            return nil
        }

        func webView(
            _ v: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo
        ) async {
            await withCheckedContinuation { c in hold(.say(m)) { _ in c.resume() } }
        }

        func webView(
            _ v: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo
        ) async -> Bool {
            await withCheckedContinuation { c in hold(.confirm(m)) { c.resume(returning: $0 != nil) } }
        }

        func webView(
            _ v: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText d: String?,
            initiatedByFrame f: WKFrameInfo
        ) async -> String? {
            await withCheckedContinuation { c in hold(.ask(m, d ?? "")) { c.resume(returning: $0) } }
        }

        private func hold(_ q: Question, _ reply: @escaping @MainActor (String?) -> Void) {
            if let room { room.ask(q, reply) } else { reply(nil) }
        }

        func webView(
            _ v: WKWebView, decideMediaCapturePermissionsFor o: WKSecurityOrigin, initiatedBy f: WKFrameInfo,
            type: WKMediaCaptureType
        ) async -> WKPermissionDecision { .deny }

        #if os(iOS)
            func webView(
                _ v: WKWebView, contextMenuConfigurationFor e: WKContextMenuElementInfo
            ) async -> UIContextMenuConfiguration? { nil }
        #endif
    }
}

#if os(iOS)
    import SwiftUI

    /// Shows a room's page. Give it `.id(room.run)`, so a page started afresh is a new view.
    public struct PageRoomView: UIViewRepresentable {
        let room: PageRoom
        public init(_ room: PageRoom) { self.room = room }
        public func makeUIView(context: Context) -> UIView { room.view ?? UIView() }
        public func updateUIView(_ v: UIView, context: Context) {}
    }
#endif
