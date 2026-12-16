import HermsightKit
import SwiftUI

/// The controls for a reply that is being read aloud. They stay in reach while the reply scrolls.
struct ReadingBar: View {
    private var speaker: Speaker { .shared }

    var body: some View {
        HStack(spacing: 2) {
            Button("Previous paragraph", systemImage: "backward.end.fill") { speaker.skip(-1) }
            Button(
                speaker.isPaused ? "Carry on reading" : "Pause reading",
                systemImage: speaker.isPaused ? "play.fill" : "pause.fill"
            ) {
                Haptics.tap()
                speaker.toggle()
            }
            .contentTransition(.symbolEffect(.replace))
            Button("Next paragraph", systemImage: "forward.end.fill") { speaker.skip(1) }
            VStack(alignment: .leading, spacing: 1) {
                Text(speaker.isLoading ? "Getting the voice…" : speaker.isPaused ? "Paused" : "Reading aloud")
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.opacity)
                Text("Tap a paragraph to read from there").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.leading, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Menu {
                Picker("Speed", selection: Binding(get: { speaker.speed }, set: { speaker.setSpeed($0) })) {
                    ForEach(ReadingSpeed.choices, id: \.self) {
                        Text(ReadingSpeed.label($0)).accessibilityLabel(ReadingSpeed.spoken($0)).tag($0)
                    }
                }
            } label: {
                Text(ReadingSpeed.label(speaker.speed))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Speed")
            .accessibilityValue(ReadingSpeed.spoken(speaker.speed))
            Button("Stop reading", systemImage: "xmark") { speaker.stop() }
                .buttonStyle(IconTap(style: AnyShapeStyle(.secondary)))
        }
        .buttonStyle(IconTap(width: 40))
        .font(.body.weight(.medium))
        .padding(.horizontal, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 10)
        .readable()
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Takes the place of the message box during a spoken conversation.
struct TalkBar: View {
    let store: ChatStore
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var still
    private var talk: Talk { .shared }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(talk.phase == .listening ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                .symbolEffect(.variableColor.iterative, isActive: talk.phase != .thinking && !still)
                .symbolEffect(.pulse, isActive: talk.phase == .thinking && !still)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).contentTransition(.opacity)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            switch talk.phase {
            case .listening:
                Button("Send now", systemImage: "arrow.up.circle.fill") { talk.sendNow() }
                    .buttonStyle(IconTap())
                    .font(.title)
            case .thinking where store.transcript.isRunning:
                StopButton(store: store, title: "Stop Hermes")
            case .speaking:
                Button("Speak now", systemImage: "mic.circle.fill") { talk.interrupt() }
                    .buttonStyle(IconTap())
                    .font(.title)
            default: EmptyView()
            }
            Button("End") {
                Haptics.tap()
                talk.stop()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding(.horizontal, 10).padding(.bottom, 8)
        .readable()
        .animation(.easeOut(duration: 0.2), value: talk.phase)
        // The microphone can't stay on behind another app, so the conversation ends when this one leaves the screen.
        .onChange(of: scene) { _, s in if s == .background { talk.stop() } }
        .onDisappear { talk.stop() }
    }

    private var symbol: String {
        switch talk.phase {
        case .listening: "waveform"
        case .speaking: "speaker.wave.3.fill"
        default: "ellipsis"
        }
    }

    private var title: String {
        switch talk.phase {
        case .listening: "Listening"
        case .speaking: "Hermes is speaking"
        default: store.transcript.prompts.isEmpty ? "Hermes is working" : "Hermes needs your answer"
        }
    }

    private var detail: String {
        switch talk.phase {
        case .listening: talk.heard.isEmpty ? "Say something. It’s sent when you pause." : talk.heard
        case .speaking: "Tap the microphone to speak over it."
        default: talk.heard.isEmpty ? "The answer is read to you when it’s ready." : "“\(talk.heard)”"
        }
    }
}
