import HermsightKit
import SafariServices
import SwiftUI

/// A web address Hermes put on a line of its own. It opens here, only when tapped, so nobody has to leave the app. A
/// page on the person's own computer fills the screen. Any other opens in Apple's own browser view, which the app can't
/// see into. A reply can quote an untrusted page, so the card always says where it leads.
struct LinkCard: View {
    let title: String, url: URL
    @State private var showing = false
    @Environment(AppModel.self) private var app: AppModel?
    private var isOwn: Bool { OwnPage.isOwn(url, server: app?.server?.url ?? DemoData.page) }
    private var host: String { isOwn ? "your computer" : url.host() ?? url.absoluteString }

    var body: some View {
        Button {
            ConnectionLedger.shared.note(url, "A link you opened")
            showing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isOwn ? "desktopcomputer" : "safari").font(.title3).foregroundStyle(.tint).frame(
                    width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? (isOwn ? "A page on your computer" : host) : title).font(
                        .subheadline.weight(.semibold)
                    ).foregroundStyle(.primary)
                        .lineLimit(3)
                    if !title.isEmpty {
                        Text(isOwn ? "On your computer" : host).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text("Open").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
            ShareLink(item: url)
        }
        .accessibilityLabel(title.isEmpty ? "Open \(host)" : "Open \(title), on \(host)")
        // The whole screen, not a sheet: a careless swipe down must not end what is going on in the page.
        .fullScreenCover(isPresented: $showing) {
            if isOwn {
                OwnPageView(url: url) { showing = false }
            } else {
                SafariPage(url: url) { showing = false }.ignoresSafeArea()
            }
        }
    }
}

private struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(close) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let c = SFSafariViewController.Configuration()
        c.barCollapsingEnabled = false  // the site's name stays on screen
        let v = SFSafariViewController(url: url, configuration: c)
        v.dismissButtonStyle = .close
        v.delegate = context.coordinator
        return v
    }

    func updateUIViewController(_ v: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let close: () -> Void
        init(_ close: @escaping () -> Void) { self.close = close }
        func safariViewControllerDidFinish(_ c: SFSafariViewController) { close() }
    }
}
