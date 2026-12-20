import HermsightKit
import SwiftUI
import UIKit

/// Finds the computer, checks it's Hermes, signs in. When something is wrong it says what, and carries on by itself once it's fixed.
struct ConnectingView: View {
    let link: PairLink
    let again: () -> Void
    @Environment(AppModel.self) private var app
    @State private var stage = 0
    @State private var problem: Diagnosis?
    @State private var error: String?
    private let names = ["Finding your computer", "Checking Hermes", "Signing in"]

    var body: some View {
        StepPage(number: nil, title: error != nil ? "Almost" : problem?.title ?? "Connecting", text: link.hostName) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(0..<3, id: \.self) { n in
                    HStack(spacing: 12) {
                        Group {
                            if n < stage {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if n == stage && error == nil {
                                if problem == nil {
                                    ProgressView()
                                } else {
                                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                                }
                            } else {
                                Image(systemName: "circle").foregroundStyle(.tertiary)
                            }
                        }
                        .frame(width: 28)
                        Text(names[n]).foregroundStyle(n <= stage ? .primary : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            if let problem { FixCard(diagnosis: problem) }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        } actions: {
            if problem?.needsTailscale == true { BigButton("Open Tailscale") { SetupGuide.openTailscale() } }
            if error != nil {
                BigButton("Scan again", action: again)
            } else if problem != nil {
                Button("Use a different code", action: again).controlSize(.large)
            }
        }
        .task { await go() }
    }

    private func go() async {
        // Keep looking until it answers, so fixing the problem is all the person has to do.
        while !Task.isCancelled {
            stage = 0
            let d = await Doctor.examine(link.base)
            if Task.isCancelled { return }
            if case .ok = d { break }
            withAnimation {
                problem = d
                if d == .notHermes || d == .hermesStopped { stage = 1 }
            }
            try? await Task.sleep(for: .seconds(3))
        }
        guard !Task.isCancelled else { return }
        withAnimation {
            problem = nil
            stage = 2
        }
        do {
            try await app.pair(link)
            Haptics.success()
        } catch { if !error.isCancellation { withAnimation { self.error = error.friendly } } }
    }
}

struct FixCard: View {
    let diagnosis: Diagnosis
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How to fix it").font(.headline).accessibilityAddTraits(.isHeader)
            Numbered(items: diagnosis.steps)
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking again by itself").foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }
}

/// Opened from the "Can't reach your computer" bar at any time.
struct DoctorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var d: Diagnosis?
    @State private var reporting = false
    private var waiting: Bool { app.connection == .signInDown }

    var body: some View {
        NavigationStack {
            StepPage(
                number: nil, title: waiting ? "Hermes isn’t taking sign-ins yet" : d?.title ?? "Checking",
                text: app.server?.url.host() ?? ""
            ) {
                if waiting {
                    // Hermes answers, but its own sign-in hasn't loaded, as after an update or under heavy load.
                    VStack(alignment: .leading, spacing: 16) {
                        Text(HermesError.signInDown.friendly)
                        Text(
                            "You don’t need to sign in again or type a password. Your sign-in is still saved on this iPhone."
                        )
                        .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Checking again by itself").foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        Text(
                            "If this lasts more than a few minutes, open Terminal on your computer and type  hermes hermsight check"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                    .accessibilityIdentifier("doctor.signInDown")
                } else if let d {
                    if d.isOK {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 72))
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity)
                            .padding(20)
                            .accessibilityHidden(true)
                    } else {
                        FixCard(diagnosis: d)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
                if let d, !d.isOK, !waiting {
                    Text("Messages you send meanwhile are kept and go out when it’s back.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Report a problem", systemImage: "exclamationmark.bubble") { reporting = true }
                        .font(.subheadline)
                }
            } actions: {
                if d?.needsTailscale == true { BigButton("Open Tailscale") { SetupGuide.openTailscale() } }
                if d?.isOK == true, !waiting { BigButton("Done") { dismiss() } }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(isPresented: $reporting) { ReportView(report: .init(kind: .bug)) }
        }
        .task {
            guard let u = app.server?.url else { return }
            while !Task.isCancelled {
                let x = await Doctor.examine(u)
                if Task.isCancelled { return }
                withAnimation { d = x }
                if x.isOK {
                    await app.socket?.retryNow()
                    if app.connection == .signInRequired { app.needsSignIn = true }
                    return
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// A code opened from the Camera app, or while already connected somewhere. Nothing happens until the person agrees.
struct PairConfirm: View {
    let link: PairLink
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var going = false
    var body: some View {
        NavigationStack {
            if going {
                ConnectingView(link: link) { dismiss() }.toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                }
            } else {
                StepPage(number: nil, title: "Connect to this computer?", text: "") {
                    Label(link.hostName, systemImage: "desktopcomputer").font(.headline)
                    Text(
                        "Only continue if you just ran  hermes hermsight  on your own computer. Everything you send goes to it, and Hermes there passes what it needs to the AI provider you chose in Hermes."
                    )
                    .foregroundStyle(.secondary)
                    if let s = app.server, s.url != link.base {
                        Label(
                            "This replaces your connection to \(s.url.host() ?? s.name).",
                            systemImage: "arrow.left.arrow.right"
                        ).foregroundStyle(.orange)
                    }
                } actions: {
                    BigButton("Agree and connect") {
                        UserDefaults.standard.set(true, forKey: Prefs.agreed)
                        going = true
                    }
                    Button("Cancel", role: .cancel) { dismiss() }.controlSize(.large)
                }
            }
        }
        .onChange(of: app.finishing) { _, f in if f { dismiss() } }
    }
}
