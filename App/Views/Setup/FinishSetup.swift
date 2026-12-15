import HermsightKit
import SwiftUI
import UIKit

/// Two last things, both skippable: alerts, and something to try.
struct FinishSetup: View {
    @Environment(AppModel.self) private var app
    @Environment(PushModel.self) private var push
    @State private var page = 0
    var body: some View {
        NavigationStack {
            if page == 0 { AlertsStep { withAnimation { page = 1 } } } else { TryStep() }
        }
        .interactiveDismissDisabled()
    }
}

private struct AlertsStep: View {
    let next: () -> Void
    @Environment(PushModel.self) private var push
    private var native: Bool { push.hasApplePush && push.bridgeVersion != nil }
    private var viaNtfy: Bool { !push.hasApplePush && push.bridgeVersion != nil }
    private var allowed: Bool { push.permission == .allowed }

    var body: some View {
        StepPage(
            number: nil, title: allowed && push.test == .arrived ? "Alerts work" : "Get told when it’s done",
            text: allowed ? "" : "When a task finishes, or Hermes needs your OK."
        ) {
            if push.permission == .denied {
                Text("Alerts are turned off for Hermsight in iOS Settings.").foregroundStyle(.secondary)
            } else if !allowed {
                Row(
                    icon: "checkmark.circle.fill", tint: .green, title: "Already on, quietly",
                    text:
                        "Alerts collect in Notification Center. One tap lets them make a sound and show on your Lock Screen."
                )
                Row(
                    icon: "lock.fill", tint: .green, title: "Only you can read them",
                    text: "Your computer locks each alert and this iPhone unlocks it. Nobody in between can read it.")
            } else if native {
                switch push.test {
                case .arrived:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 72))
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                        .accessibilityHidden(true)
                    Text("A test alert just made the whole trip from your computer to this iPhone.")
                        .foregroundStyle(.secondary)
                case .failed(let why):
                    Row(
                        icon: "exclamationmark.triangle.fill", tint: .orange, title: "The test didn’t arrive", text: why
                    )
                default:
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Sending yourself a test alert").foregroundStyle(.secondary)
                    }
                }
            } else {
                Row(
                    icon: "checkmark.circle.fill", tint: .green, title: "Alerts are on",
                    text: "When Hermsight is open or refreshes.")
                if viaNtfy {
                    Row(
                        icon: push.ntfyEnabled && push.test == .sent ? "checkmark.circle.fill" : "circle",
                        tint: push.ntfyEnabled && push.test == .sent ? .green : .secondary,
                        title: "Instant alerts, even when Hermsight is closed",
                        text: "Optional. These come through ntfy, a free app.")
                    if push.ntfyEnabled {
                        VStack(alignment: .leading, spacing: 14) {
                            Numbered(items: [
                                "Get **ntfy** from the App Store and open it once. Allow its notifications.",
                                "Come back and tap **Subscribe**.", "Tap **Send a test**. A message should pop up.",
                            ])
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) { ntfy }
                                VStack(alignment: .leading, spacing: 10) { ntfy }
                            }
                            if let r = push.testResult { Text(r).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                        Text("ntfy’s server is only told that something happened, never what.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } actions: {
            if push.permission == .denied {
                BigButton("Open Settings") {
                    if let u = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(u)
                    }
                }
                Button("Not now", action: next).controlSize(.large)
            } else if !allowed {
                BigButton("Turn on alerts") { Task { await push.ask() } }
                Button("Keep them quiet", action: next).controlSize(.large)
            } else if native, case .failed = push.test {
                BigButton("Try again") { Task { await push.sendTest() } }
                Button("Continue", action: next).controlSize(.large)
            } else if viaNtfy && !push.ntfyEnabled {
                BigButton("Set up instant alerts") { withAnimation { push.ntfyEnabled = true } }
                Button("Not now", action: next).controlSize(.large)
            } else {
                BigButton("Continue", action: next).disabled(native && push.test == .sending)
            }
        }
        .task {
            push.refreshPermission()
            await push.checkBridge()
        }
        .task(id: allowed && native) { if allowed && native && push.test == .idle { await push.sendTest() } }
    }

    @ViewBuilder private var ntfy: some View {
        Link("Get ntfy", destination: SetupGuide.ntfyStore).buttonStyle(.bordered)
        Button("Subscribe") { push.subscribe() }.buttonStyle(.bordered)
        Button("Send a test") { Task { await push.sendTest() } }.buttonStyle(.bordered)
    }

    private struct Row: View {
        let icon: String, tint: Color, title: String, text: String
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: icon).foregroundStyle(tint).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct TryStep: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let ideas: [(String, String, String)] = [
        ("hand.wave.fill", "Say hello", "Say hello and tell me three useful things you can do for me, in plain words."),
        ("calendar", "Plan my day", "Help me plan today. Ask me what I need to get done, one question at a time."),
        (
            "magnifyingglass", "Look something up",
            "Find three good, recent articles about something I choose. Ask me the topic first."
        ),
    ]
    var body: some View {
        StepPage(
            number: nil, title: "You’re connected",
            text: "Try one of these. Hermes does the work on your computer, so you can put the phone away."
        ) {
            VStack(spacing: 12) {
                ForEach(ideas, id: \.1) { i in
                    Button {
                        app.finishing = false
                        app.newChat(draft: i.2, send: true)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: i.0)
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: 34)
                            Text(i.1)
                                .font(.headline)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(18)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        } actions: {
            Button("Look around on my own") { app.finishing = false }.controlSize(.large)
        }
    }
}
