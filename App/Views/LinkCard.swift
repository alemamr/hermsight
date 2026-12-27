import HermsightKit
import SafariServices
import SwiftUI

/// A web address Hermes put on a line of its own. It opens here, in Apple's own browser view, so nobody has to leave
/// the app. The app can't see into that view, and it opens only when tapped. A reply can quote an untrusted page, so
/// the card always names the site it leads to.
struct LinkCard: View {
    let title: String, url: URL
    @State private var showing = false
    private var host: String { url.host() ?? url.absoluteString }

    var body: some View {
        Button {
            ConnectionLedger.shared.note(url, "A link you opened")
            showing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "safari").font(.title3).foregroundStyle(.tint).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? host : title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(3)
                    if !title.isEmpty { Text(host).font(.caption).foregroundStyle(.secondary) }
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
        .fullScreenCover(isPresented: $showing) { SafariPage(url: url) { showing = false }.ignoresSafeArea() }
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
