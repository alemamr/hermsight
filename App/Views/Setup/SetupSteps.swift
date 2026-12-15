import AVFoundation
import HermsightKit
import SwiftUI
import UIKit

/// Said before anything is sent, and agreed to rather than assumed.
struct ConsentStep: View {
    let agree: () -> Void

    var body: some View {
        StepPage(number: nil, title: "Where what you send goes", text: "") {
            VStack(alignment: .leading, spacing: 20) {
                Point(
                    icon: "desktopcomputer", title: "To your computer",
                    text:
                        "Messages, photos and files go straight to the Hermes on it. Hermsight has no servers in between."
                )
                Point(
                    icon: "brain", title: "From there, to your AI model",
                    text:
                        "Hermes sends what it needs to the AI provider you chose in Hermes, under that provider’s terms. If you run a model on your own computer, it stays there."
                )
                Point(
                    icon: "hand.raised", title: "Not to us",
                    text:
                        "The makers of Hermsight receive none of it. You can erase everything on this iPhone in Settings."
                )
                Point(
                    icon: "checkmark.shield", title: "AI makes mistakes",
                    text: "Check what matters, and read a command before you allow it.")
            }
        } actions: {
            BigButton("Agree and continue", action: agree)
            if let u = Links.privacy { Link("Privacy policy", destination: u).controlSize(.large) }
        }
    }

    private struct Point: View {
        let icon: String, title: String, text: String

        var body: some View {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct ComputerStep: View {
    @Binding var path: [SetupStep]
    @AppStorage("setupComputer") private var kind = "mac"
    @State private var reporting = false
    var body: some View {
        StepPage(number: 2, title: "On your computer", text: "The one Hermes runs on. This takes about a minute.") {
            Picker("Computer", selection: $kind) {
                Text("Mac").tag("mac")
                Text("Windows").tag("win")
                Text("Linux").tag("linux")
            }
            .pickerStyle(.segmented)
            Numbered(
                items: kind == "mac"
                    ? [
                        "Press **⌘ Space**, type **Terminal**, and press **Return**.",
                        "Type this and press **Return**:",
                    ]
                    : kind == "win"
                        ? [
                            "Open **Start**, type **PowerShell**, and press **Enter**.",
                            "Type this and press **Enter**:",
                        ] : ["Open a **terminal** window.", "Type this and press **Enter**:"])
            CommandCard(command: SetupGuide.command(windows: kind == "win"))
            Text(
                "It sets up what’s missing, then shows a square code. If it opens Tailscale on the computer, sign in with **the same account** you used on this iPhone. On a server, the code appears in the terminal."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            DisclosureGroup("It didn’t work") {
                VStack(alignment: .leading, spacing: 14) {
                    Help(
                        says: "“command not found”",
                        means:
                            "Hermes isn’t on that computer, or the Terminal window was open before Hermes was installed. Open a new window and try again."
                    )
                    Help(
                        says: "“invalid choice: hermsight”",
                        means: SetupGuide.published == nil
                            ? "The Hermsight add-on isn’t there yet. Double-click “Set up Hermsight” in the bridge folder that came with the app."
                            : "Copy the whole line above. It installs the add-on first.")
                    Help(
                        says: "It asks for a password",
                        means:
                            "It’s the one for the Hermes web app. Don’t remember it? Press Return and it makes a new one."
                    )
                    Help(
                        says: "It’s waiting for Tailscale",
                        means:
                            "Finish signing in to Tailscale in the window that opened on the computer. Use the same account as on this iPhone."
                    )
                    Help(
                        says: "“already exists”",
                        means: "The add-on is there already. Type  hermes hermsight  on its own and press Return."
                    )
                    Button("Report a problem", systemImage: "exclamationmark.bubble") { reporting = true }
                }
                .padding(.top, 12)
            }
            .font(.subheadline.weight(.medium))
        } actions: {
            BigButton("I see the code") { path.append(.scan) }
            Button("I don’t have Hermes yet") { path.append(.install) }.controlSize(.large)
        }
        .sheet(isPresented: $reporting) { ReportView(report: .init(kind: .bug)) }
    }
}

struct InstallStep: View {
    @AppStorage("setupComputer") private var kind = "mac"
    var body: some View {
        StepPage(
            number: nil, title: "Get Hermes first",
            text: "Hermes is a free AI agent that runs on your own computer. Hermsight is the remote for it."
        ) {
            Numbered(items: [
                kind == "win" ? "Open **Start**, type **PowerShell**, and press **Enter**." : "Open **Terminal**.",
                "Type this and press **Return**, then answer its questions:",
            ])
            CommandCard(command: kind == "win" ? SetupGuide.getHermesOnWindows : SetupGuide.getHermes)
            Text("Docker and other systems are on the Hermes website. When Hermes answers you, come back here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } actions: {
            Link(destination: SetupGuide.hermesSite) { Text("Open the Hermes website").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

struct TailscaleStep: View {
    @Binding var path: [SetupStep]
    @State private var on = Doctor.tailscaleIsOn()
    @State private var otherVPN = Doctor.otherVPNIsOn()
    var body: some View {
        StepPage(
            number: 1, title: on ? "Tailscale is on" : "First, get Tailscale",
            text:
                "Hermes lives on your computer. Tailscale is a free app that lets this iPhone reach it privately, from anywhere, without opening your computer to the internet."
        ) {
            if on {
                Label("This iPhone is ready.", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text(
                    "Remember which account you signed in to Tailscale with: Apple, Google or another. You’ll use **the same one** on your computer in the next step."
                )
                .foregroundStyle(.secondary)
            } else {
                Numbered(items: [
                    "Get **Tailscale** from the App Store. The button below opens it.",
                    "Open it and sign in. Any account works. You’ll use **the same one** on your computer.",
                    "Turn on the switch at the top. When iOS asks to add a VPN, tap **Allow**.",
                    "Come back here. This page notices by itself.",
                ])
                if otherVPN {
                    Label {
                        Text(
                            "Another VPN is on. An iPhone runs one at a time, and ad blockers such as AdGuard count. Turning Tailscale on switches the other one off, and switching it back on turns Tailscale off."
                        )
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.subheadline)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                }
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Waiting for Tailscale").foregroundStyle(.secondary)
                }
            }
        } actions: {
            if on {
                BigButton("Continue") { path.append(.computer) }
            } else {
                BigButton("Open Tailscale") { SetupGuide.openTailscale() }
                Button("I reach Hermes another way") { path.append(.computer) }.controlSize(.large)
            }
        }
        .task {
            while !Task.isCancelled {
                let v = Doctor.tailscaleIsOn()
                let other = Doctor.otherVPNIsOn()
                if other != otherVPN { withAnimation { otherVPN = other } }
                if v != on {
                    withAnimation { on = v }
                    if v { Haptics.success() }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct ScanStep: View {
    @Binding var path: [SetupStep]
    var step: Int? = 3
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var problem: String?
    @State private var found = false
    private var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }

    var body: some View {
        StepPage(
            number: step, title: "Scan the code",
            text: "Point the camera at the square on your computer, or paste the code, or type the address."
        ) {
            ZStack {
                if hasCamera && camera == .authorized {
                    Scanner { read($0) }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "qrcode.viewfinder").font(.system(size: 56)).foregroundStyle(.secondary)
                        if hasCamera && camera == .notDetermined {
                            Text("The camera is used only to read this code. Nothing is recorded or kept.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                            Button("Scan with the camera") {
                                Task {
                                    _ = await AVCaptureDevice.requestAccess(for: .video)
                                    camera = AVCaptureDevice.authorizationStatus(for: .video)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        } else if hasCamera && camera == .denied {
                            Text("Hermsight can’t use the camera.").font(.headline)
                            Button("Open Settings") {
                                if let u = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(u)
                                }
                            }
                            .buttonStyle(.bordered)
                        } else if !hasCamera {
                            Text("No camera here. Use “Copy the code” on the computer, then paste it below.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(20)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 330)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 24))
            .accessibilityLabel("Camera")
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            Text(
                "No page with a code? Run  \(SetupGuide.command)  on your computer. The code changes every couple of minutes and works once."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } actions: {
            PasteButton(payloadType: String.self) { s in Task { @MainActor in read(s.first ?? "") } }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
            if step != nil { Button("Type the address instead") { path.append(.manual) }.controlSize(.large) }
        }
        .onAppear { found = false }
    }

    private func read(_ s: String) {
        guard !found else { return }
        guard let l = PairLink(s) else {
            problem = "That isn’t a Hermsight code. Look for the one on the “Connect your iPhone” page."
            return
        }
        found = true
        problem = nil
        Haptics.success()
        path.append(.connecting(l))
    }
}

/// Signing in again without a password.
struct RescanSheet: View {
    @State private var path: [SetupStep] = []
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack(path: $path) {
            ScanStep(path: $path, step: nil)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                .navigationDestination(for: SetupStep.self) { s in
                    if case .connecting(let l) = s {
                        ConnectingView(link: l) { path = [] }
                    } else {
                        SignInForm(existing: nil)
                    }
                }
        }
    }
}
