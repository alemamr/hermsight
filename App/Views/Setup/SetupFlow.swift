import HermsightKit
import SwiftUI
import UIKit

/// What the person runs on their computer. Once the project is published, the app teaches the full command.
enum SetupGuide {
    static var published: String? { Links.repo.map { $0 + "/bridge/hermsight-push" } }
    static var command: String { command(windows: false) }

    /// The PowerShell that comes with Windows doesn’t know “&&”.
    static func command(windows: Bool) -> String {
        // "--force" installs over a copy that is already there, so the same line works the second time too.
        published.map { "hermes plugins install \($0) --enable --force \(windows ? ";" : "&&") hermes hermsight" }
            ?? "hermes hermsight"
    }
    static let getHermes = "curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash"
    static let getHermesOnWindows = "iex (irm https://hermes-agent.nousresearch.com/install.ps1)"
    static let hermesSite = URL(string: "https://hermes-agent.nousresearch.com")!
    static let tailscaleStore = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
    static let ntfyStore = URL(string: "https://apps.apple.com/app/ntfy/id1625396347")!

    static func openTailscale() {
        UIApplication.shared.open(URL(string: "tailscale://")!) { ok in
            if !ok { UIApplication.shared.open(tailscaleStore) }
        }
    }
}

enum SetupStep: Hashable { case consent, computer, install, tailscale, scan, manual, connecting(PairLink) }

/// One thing per screen, and every screen checks for itself so nobody has to wonder whether it worked.
struct SetupFlow: View {
    @State private var path: [SetupStep] = []
    @AppStorage(Prefs.agreed) private var agreed = false

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeView { path.append(agreed ? .tailscale : .consent) }
                .navigationDestination(for: SetupStep.self) { s in
                    switch s {
                    case .consent:
                        ConsentStep {
                            agreed = true
                            path = [.tailscale]
                        }
                    case .computer: ComputerStep(path: $path)
                    case .install: InstallStep()
                    case .tailscale: TailscaleStep(path: $path)
                    case .scan: ScanStep(path: $path)
                    case .manual: SignInForm(existing: nil)
                    case .connecting(let l): ConnectingView(link: l) { path = [.tailscale, .computer, .scan] }
                    }
                }
        }
    }
}

struct StepPage<C: View, A: View>: View {
    let number: Int?, title: String, text: String
    @ViewBuilder let content: C
    @ViewBuilder let actions: A
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    if let number {
                        Text("Step \(number) of 3")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.tint)
                    }
                    Text(title)
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !text.isEmpty { Text(text).foregroundStyle(.secondary) }
                }
                content
            }
            .padding(24).frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) { actions }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BigButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
    }
}

struct Numbered: View {
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.offset) { n, t in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(n + 1)")
                        .font(.subheadline.bold())
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Circle().fill(.tint))
                        .accessibilityHidden(true)
                    Text(LocalizedStringKey(t))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct CommandCard: View {
    let command: String
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(command)
                .font(.title3.monospaced().weight(.medium))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
        }
        .padding(18).background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }

    @ViewBuilder private var buttons: some View {
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
            UIPasteboard.general.string = command
            Haptics.success()
            copied = true
        }
        .buttonStyle(.bordered)
        ShareLink(item: command) { Label("Send to my computer", systemImage: "square.and.arrow.up") }
            .buttonStyle(.bordered)
    }
}

struct Help: View {
    let says: String, means: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(says)
                .font(.subheadline.weight(.semibold))
            Text(means)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}
