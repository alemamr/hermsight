import AppIntents
import SwiftUI
import WidgetKit

/// For Control Center, the Lock Screen and the Action button.
struct AskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ask") {
            ControlWidgetButton(action: AskHermesControlIntent()) {
                Label("Ask Hermes", systemImage: "text.bubble.fill")
            }
        }
        .displayName("Ask Hermes").description("Start a new task.")
    }
}
