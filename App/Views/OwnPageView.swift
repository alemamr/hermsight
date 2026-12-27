import HermsightKit
import SwiftUI
import WebKit

/// A page from the person's own computer, filling the screen like an app of its own. It can reach the address it came
/// from and nothing else, learns nothing about the app, and keeps nothing once it is closed.
struct OwnPageView: View {
    let url: URL
    let close: () -> Void
    @State private var page = OwnPageEngine()
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 10)
            ZStack {
                if let v = page.view { WebPageHost(view: v).ignoresSafeArea(edges: .bottom) }
                if page.failed {
                    ContentUnavailableView {
                        Label("Can’t reach your computer", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                    } description: {
                        Text(
                            "Check that it’s awake and that your iPhone is on the same private network, then try again."
                        )
                    } actions: {
                        Button("Try Again") { Task { await page.open(url) } }.buttonStyle(.borderedProminent)
                    }
                    .background(Color(.systemBackground))
                } else if !page.isReady {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { (page.color ?? Color(.systemBackground)).ignoresSafeArea() }
        .task { await page.open(url) }
        .onDisappear { page.end() }
        .onChange(of: page.leaving) { _, to in
            guard let to else { return }
            page.leaving = nil
            openURL(to)
        }
        .alert("Let this page use the microphone?", isPresented: .constant(page.asksForMicrophone)) {
            Button("Allow") { page.microphone(true) }
            Button("Don’t Allow", role: .cancel) { page.microphone(false) }
        } message: {
            Text("It comes from your own computer. It listens only while the page is open, and you’re asked once.")
        }
    }
}

private struct WebPageHost: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

@MainActor @Observable final class OwnPageEngine: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var view: WKWebView?
    private(set) var isReady = false
    private(set) var failed = false
    private(set) var color: Color?
    private(set) var asksForMicrophone = false
    /// A link the person tapped that leads somewhere else. It opens in Safari.
    var leaving: URL?
    @ObservationIgnored private var page: URL?
    @ObservationIgnored private var reply: (@MainActor (WKPermissionDecision) -> Void)?
    @ObservationIgnored private var watching: NSKeyValueObservation?

    /// Nothing is loaded unless the blocking is in place first.
    func open(_ url: URL) async {
        end()
        page = url
        isReady = false
        failed = false
        let rules = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "own-page", encodedContentRuleList: OwnPage.blocking(to: url))
        guard let rules else {
            failed = true
            return
        }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.add(rules)
        c.applicationNameForUserAgent = "Hermsight"
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []  // the tap that opened the page counts
        c.dataDetectorTypes = []
        let v = WKWebView(frame: .zero, configuration: c)
        v.navigationDelegate = self
        v.uiDelegate = self
        v.allowsLinkPreview = false
        v.allowsBackForwardNavigationGestures = false
        v.isOpaque = false
        v.backgroundColor = .clear
        v.scrollView.contentInsetAdjustmentBehavior = .never
        watching = v.observe(\.themeColor, options: [.initial, .new]) { [weak self] v, _ in
            MainActor.assumeIsolated { self?.color = v.themeColor.map(Color.init(uiColor:)) }
        }
        view = v
        v.load(URLRequest(url: url, timeoutInterval: 20))
    }

    /// Stops the page's sound and microphone at once, whatever still holds on to the view.
    func end() {
        microphone(false, remember: false)
        watching = nil
        view?.stopLoading()
        view?.setMicrophoneCaptureState(.none)
        view?.load(URLRequest(url: URL(string: "about:blank")!))
        view?.navigationDelegate = nil
        view = nil
    }

    // MARK: Where it may go

    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let to = a.request.url, let page else { return .cancel }
        if OwnPage.stays(to, on: page) { return .allow }
        if a.navigationType == .linkActivated, ["https", "http"].contains(to.scheme?.lowercased()) { leaving = to }
        return .cancel
    }

    func webView(_ v: WKWebView, didFinish n: WKNavigation!) { isReady = true }
    func webView(_ v: WKWebView, didFail n: WKNavigation!, withError e: any Error) { lost(e) }
    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: any Error) { lost(e) }
    func webViewWebContentProcessDidTerminate(_ v: WKWebView) { v.reload() }
    private func lost(_ e: any Error) { if (e as? URLError)?.code != .cancelled { failed = true } }

    // MARK: The microphone

    private static let allowedKey = "microphonePages"
    private var place: String { "\(page?.host()?.lowercased() ?? ""):\(page?.port ?? 443)" }

    func webView(
        _ v: WKWebView, decideMediaCapturePermissionsFor o: WKSecurityOrigin, initiatedBy f: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        guard type == .microphone, f.isMainFrame, "\(o.host.lowercased()):\(o.port == 0 ? 443 : o.port)" == place
        else { return .deny }
        if (UserDefaults.standard.stringArray(forKey: Self.allowedKey) ?? []).contains(place) { return .grant }
        microphone(false, remember: false)
        return await withCheckedContinuation { c in
            reply = { c.resume(returning: $0) }
            asksForMicrophone = true
        }
    }

    func microphone(_ yes: Bool, remember: Bool = true) {
        if yes, remember {
            let known = UserDefaults.standard.stringArray(forKey: Self.allowedKey) ?? []
            UserDefaults.standard.set(Array(Set(known + [place])).sorted(), forKey: Self.allowedKey)
        }
        let r = reply
        reply = nil
        asksForMicrophone = false
        r?(yes ? .grant : .deny)
    }
}
