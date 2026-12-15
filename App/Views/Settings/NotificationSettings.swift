import HermsightKit
import SwiftUI

struct NotificationSettings: View {
    @Environment(PushModel.self) private var push
    @Environment(InboxModel.self) private var inbox
    @Environment(AutomationsModel.self) private var automations
    @AppStorage(Prefs.previews) private var previews = true

    var body: some View {
        @Bindable var push = push
        List {
            Section {
                switch push.permission {
                case .notAsked, .unknown: Button("Turn on alerts") { Task { await push.ask() } }
                case .quiet:
                    Label("On, quietly", systemImage: "bell.badge").foregroundStyle(.secondary)
                    Button("Let alerts make a sound and show on the Lock Screen") { Task { await push.ask() } }
                case .denied:
                    Button("Allow in iOS Settings") {
                        if let u = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(u)
                        }
                    }
                case .allowed:
                    Label("Allowed on this iPhone", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            Section {
                Delivery(title: "While the app is open", detail: "Instant", ok: push.permission == .allowed)
                Delivery(
                    title: "Instant alerts", detail: pushDetail,
                    ok: push.bridgeVersion != nil && (push.ntfyEnabled || push.hasApplePush))
                Delivery(
                    title: "Background check", detail: "iOS decides when, usually a few times a day",
                    ok: push.permission == .allowed)
            } header: {
                Text("How alerts reach you")
            } footer: {
                Text(
                    "Every event is written down on your computer before it’s sent, so a missed alert still shows up under Today."
                )
            }

            Section {
                if push.bridgeVersion == nil {
                    Text("Run  hermes hermsight  on your computer to turn on instant alerts.").font(.subheadline)
                    Button("Check again") { Task { await push.checkBridge() } }
                } else if push.hasApplePush {
                    Label("On. Sealed by your computer, opened on this iPhone.", systemImage: "lock.fill")
                        .foregroundStyle(.green)
                } else if push.permission != .allowed {
                    Text("Turn on alerts above and they arrive the moment something happens.").font(.subheadline)
                } else {
                    Text("Getting this iPhone ready for instant alerts.").font(.subheadline)
                }
                Button("Send a test") { Task { await push.sendTest() } }
                if let r = push.testResult { Text(r).font(.subheadline).foregroundStyle(.secondary) }
            } header: {
                Text("Instant alerts")
            }
            Section {
                DisclosureGroup("Advanced") {
                    if let v = push.bridgeVersion { LabeledContent("Add-on on your computer", value: "Version \(v)") }
                    Toggle(
                        push.hasApplePush ? "Also send through the ntfy app" : "Send through the ntfy app",
                        isOn: $push.ntfyEnabled)
                    if push.ntfyEnabled {
                        Toggle("Include message contents", isOn: $push.ntfyContents)
                        LabeledContent("Topic") {
                            Text(push.topic).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                        Button("Subscribe in ntfy") { push.subscribe() }
                    }
                }
            } footer: {
                if push.ntfyEnabled {
                    Text(
                        "ntfy is a separate free app with its own server. It’s only told that something happened. Including contents lets that server read them."
                    )
                }
            }
            Section("Tell me when") {
                Toggle("A task finishes", isOn: $push.onDone)
                Toggle("Hermes needs an answer or approval", isOn: $push.onApproval)
                Toggle("Something fails", isOn: $push.onFailure)
                Toggle("An automation has something to report", isOn: $push.onCron)
                Toggle("A board alert goes off", isOn: $push.onBoard)
                Picker("Only for tasks longer than", selection: $push.minSeconds) {
                    Text("Any length")
                        .tag(0)
                    Text("30 seconds")
                        .tag(30)
                    Text("2 minutes")
                        .tag(120)
                    Text("10 minutes")
                        .tag(600)
                }
            }
            if push.onCron, !automations.jobs.isEmpty {
                Section {
                    ForEach(automations.jobs) { j in
                        Toggle(isOn: Binding(get: { push.alerts(for: j) }, set: { push.setAlerts($0, for: j) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(j.name).lineLimit(2)
                                Text(j.isPaused ? "Paused" : j.scheduleText).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Automations")
                } footer: {
                    Text(
                        "You hear from an automation only when a run has something to say or fails. Quiet runs never alert. One that keeps its results on your computer stays off until you turn it on here."
                    )
                }
            }
            Section {
                Toggle("Show message previews", isOn: $previews).onChange(of: previews) { push.save() }
                Toggle("Quiet hours", isOn: $push.quiet)
                if push.quiet {
                    Picker("From", selection: $push.quietFrom) { hours }
                    Picker("To", selection: $push.quietTo) { hours }
                }
            } footer: {
                Text("Approvals and questions always come through, even in quiet hours.")
            }
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .task {
            push.refreshPermission()
            await push.checkBridge()
        }
    }

    private var pushDetail: String {
        push.bridgeVersion == nil
            ? "Not set up yet"
            : push.hasApplePush
                ? "Through Apple, locked end to end" : push.ntfyEnabled ? "Through ntfy" : "Getting ready"
    }

    private var hours: some View {
        ForEach(0..<24, id: \.self) { h in
            Text(Calendar.current.date(from: DateComponents(hour: h))!.formatted(date: .omitted, time: .shortened)).tag(
                h)
        }
    }

    private struct Delivery: View {
        let title: String, detail: String, ok: Bool
        var body: some View {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(
                    ok ? .green : .secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
