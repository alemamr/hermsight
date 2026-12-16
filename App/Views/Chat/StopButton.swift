import SwiftUI

/// How much it takes to stop Hermes from the button that sits where Send does.
enum StopGuard: String, CaseIterable, Identifiable {
    case ask, hold, now

    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .ask: "Ask first"
        case .hold: "Touch and hold"
        case .now: "Right away"
        }
    }
    var footer: LocalizedStringKey {
        switch self {
        case .ask: "A tap on Stop asks before it ends what Hermes is doing."
        case .hold: "A tap on Stop does nothing. Touch and hold it to end what Hermes is doing."
        case .now: "A tap on Stop ends what Hermes is doing at once."
        }
    }
}

/// Stops the task in hand. A stray thumb lands here easily, so unless told otherwise it asks first.
struct StopButton: View {
    let store: ChatStore
    var title: LocalizedStringKey = "Stop"
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.stopGuard) private var choice = StopGuard.ask.rawValue
    @State private var asking = false

    private var how: StopGuard { StopGuard(rawValue: choice) ?? .ask }

    var body: some View {
        Group {
            if how == .hold {
                Image(systemName: "stop.circle.fill")
                    .foregroundStyle(.red)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .onTapGesture { app.toast("Touch and hold to stop") }
                    .onLongPressGesture(minimumDuration: 0.6) { stop() }
                    .accessibilityLabel(title)
                    .accessibilityHint("Touch and hold to stop")
                    .accessibilityAddTraits(.isButton)
                    // A double tap with VoiceOver can't be held, so it asks instead.
                    .accessibilityAction { asking = true }
            } else {
                Button(title, systemImage: "stop.circle.fill") {
                    Haptics.tap()
                    if how == .ask { asking = true } else { stop() }
                }
                .buttonStyle(IconTap(style: AnyShapeStyle(.red)))
            }
        }
        .font(.title)
        .confirmationDialog("Stop what Hermes is doing?", isPresented: $asking, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { stop() }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("What it has done so far stays in the chat.")
        }
    }

    private func stop() {
        Haptics.warning()
        Task { await store.stop() }
    }
}
