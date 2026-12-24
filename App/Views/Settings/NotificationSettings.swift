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
                Status(title: status.title, detail: status.detail, symbol: status.symbol, good: status.good)
                switch status.step {
                case .ask: Button("Turn on alerts") { Task { await push.ask() } }
                case .loud:
                    Button("Let alerts make a sound and show on the Lock Screen") { Task { await push.ask() } }
                case .settings:
                    Button("Open iOS Settings") {
                        if let u = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(u)
                        }
                    }
                case .computer: Button("Check again") { Task { await push.checkBridge() } }
                case .ready: Button("Try again") { Task { await push.getReady() } }.disabled(push.reach == .getting)
                case .none: EmptyView()
                }
                NavigationLink("Alert answers: what happened") { AlertAnswersView() }
                if status.canTest {
                    Button("Send a test alert") { Task { await push.sendTest() } }
                    if let r = push.testResult { Text(r).font(.subheadline).foregroundStyle(.secondary) }
                }
            } footer: {
                if status.good {
                    Text(
                        "Alerts are locked on your computer and only this iPhone can open them. Each one is also kept under Today."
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
                        AlertModePicker(job: j) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(j.displayName).lineLimit(2)
                                Text(j.isPaused ? "Paused" : j.scheduleText).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Automations")
                } footer: {
                    Text(
                        "Quiet runs never alert. An automation that runs more than four times a day tells you only when its result changes, unless you choose otherwise. A board that keeps itself up to date changes the board, not your phone. You can also touch and hold an alert and choose Fewer alerts like this."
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
                Text(
                    quietFooter
                )
            }
            Section {
                DisclosureGroup("Advanced") {
                    if let v = push.bridgeVersion { LabeledContent("Add-on on your computer", value: "Version \(v)") }
                    if push.bridgeVersion != nil {
                        LabeledContent(
                            "Sent through", value: push.hasApplePush ? "Apple" : push.ntfyEnabled ? "ntfy" : "Not yet")
                    }
                    Toggle("Also send through the ntfy app", isOn: $push.ntfyEnabled)
                    if push.ntfyEnabled {
                        Link("Get ntfy from the App Store", destination: SetupGuide.ntfyStore)
                        Button("Subscribe in ntfy") { push.subscribe() }
                        LabeledContent("Topic") {
                            Text(push.topic).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                        Toggle("Include message contents", isOn: $push.ntfyContents)
                    }
                }
            } footer: {
                Text(
                    push.ntfyEnabled
                        ? "ntfy is a separate free app with its own server. It’s only told that something happened. Including contents lets that server read them."
                        : "You don’t need ntfy. Alerts already come through Apple, even when Hermsight is closed."
                )
            }
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .task {
            push.refreshPermission()
            await push.checkBridge()
            if push.permission == .allowed || push.permission == .quiet, !push.hasApplePush { await push.getReady() }
        }
    }

    private var quietFooter: String {
        push.quiet
            ? "During quiet hours, results wait in Today instead of alerting, and one line in the morning says what came in. Approvals and questions still come through, and so does the end of a task in a chat you used in the last two hours. The hours follow this iPhone’s time zone."
            : "Approvals and questions always come through. Turn on quiet hours to keep results from alerting at night."
    }

    private enum Step { case none, ask, loud, settings, computer, ready }

    /// One answer to "will I hear about it?", and the one thing to do when the answer is no.
    private var status: (title: String, detail: String, symbol: String, good: Bool, step: Step, canTest: Bool) {
        let route = push.hasApplePush || push.ntfyEnabled
        switch push.permission {
        case .notAsked, .unknown:
            return (
                "Alerts are off", "Turn them on to hear when a task finishes or Hermes needs an answer.", "bell.slash",
                false, .ask, false
            )
        case .denied:
            return (
                "Alerts are off", "They are turned off for Hermsight in iOS Settings.", "bell.slash", false, .settings,
                false
            )
        case .quiet, .allowed:
            if push.bridgeVersion == nil {
                return (
                    "One step left", "Run  hermes hermsight  on your computer to finish turning alerts on.",
                    "desktopcomputer", false, .computer, false
                )
            }
            if !route {
                return (
                    "Almost ready",
                    {
                        if case .failed(let why) = push.reach {
                            why
                        } else {
                            "Getting this iPhone ready. This takes a few seconds."
                        }
                    }(),
                    "hourglass", false, .ready, false
                )
            }
            if push.permission == .quiet {
                return (
                    "Alerts are on, quietly", "They arrive within seconds, without a sound and off the Lock Screen.",
                    "bell.badge", true, .loud, true
                )
            }
            var detail = "They arrive within seconds, whether this iPhone is locked or Hermsight is closed."
            if let last = inbox.events.map(\.date).max() {
                detail += " The last one came \(last.formatted(.relative(presentation: .named)))."
            }
            return ("Alerts are on", detail, "checkmark.circle.fill", true, .none, true)
        }
    }

    private var hours: some View {
        ForEach(0..<24, id: \.self) { h in
            Text(Calendar.current.date(from: DateComponents(hour: h))!.formatted(date: .omitted, time: .shortened)).tag(
                h)
        }
    }

    private struct Status: View {
        let title: String, detail: String, symbol: String, good: Bool
        var body: some View {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: symbol).font(.title3).foregroundStyle(good ? .green : .secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }
}

/// How often one automation may alert. Shown in Notifications and on the automation's own page.
struct AlertModePicker<Label: View>: View {
    let job: CronJob
    @ViewBuilder var label: Label
    @Environment(PushModel.self) private var push
    var body: some View {
        Picker(selection: Binding(get: { push.mode(for: job) }, set: { push.setMode($0, for: job) })) {
            ForEach(AlertMode.allCases) { Text($0.title).tag($0) }
        } label: {
            label
        }
        .accessibilityIdentifier("alerts.\(job.id)")
    }
}
