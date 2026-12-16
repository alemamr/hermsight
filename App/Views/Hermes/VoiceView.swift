import AVFoundation
import HermsightKit
import SwiftUI

struct VoiceView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.dictation) private var dictation = false
    @AppStorage(Prefs.hermesVoice) private var hermes = false
    @AppStorage(Prefs.phoneVoice) private var phoneVoice = ""
    @State private var voices: [HermesVoice] = []
    @State private var loaded = false
    @State private var choosing: String?

    private var speaker: Speaker { .shared }

    var body: some View {
        List {
            Section {
                Picker("Dictation", selection: $dictation) {
                    Text("This iPhone").tag(false)
                    Text("Hermes").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Dictation")
            } footer: {
                Text(
                    dictation
                        ? "What you say is sent to your computer and written down by the speech recognition you set up in Hermes."
                        : "What you say becomes text on this iPhone and never leaves it as sound.")
            }
            Section {
                Picker("Reading aloud", selection: $hermes) {
                    Text("This iPhone").tag(false)
                    Text("Hermes").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Reading aloud")
            } footer: {
                Text(
                    hermes
                        ? "Your computer makes the sound and sends it here. Depending on the voice, the text may go on to the voice’s provider."
                        : "The text is spoken on this iPhone.")
            }
            if hermes { computerVoices } else { phoneVoices }
            Section {
                Picker("Speed", selection: Binding(get: { speaker.speed }, set: { speaker.setSpeed($0) })) {
                    ForEach(ReadingSpeed.choices, id: \.self) {
                        Text(ReadingSpeed.label($0)).accessibilityLabel(ReadingSpeed.spoken($0)).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(.init())
            } header: {
                Text("Speed")
            } footer: {
                Text("The same speeds are on the bar that shows while a reply is being read.")
            }
            Section {
                Button(
                    speaker.isSpeaking ? "Stop" : "Try it", systemImage: speaker.isSpeaking ? "stop.fill" : "play.fill"
                ) {
                    if speaker.isSpeaking {
                        speaker.stop()
                    } else {
                        speaker.speak(
                            "This is how I sound when I read to you. Change the voice or the speed and try again.", app)
                    }
                }
            } footer: {
                if speaker.isLoading {
                    Text("Getting the voice. The first time with a new voice can take a little while.")
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.connection) { await load() }
        .onChange(of: hermes) { speaker.stop() }
        .onDisappear { speaker.stop() }
    }

    private var phoneVoices: some View {
        Section {
            Picker("Voice", selection: $phoneVoice) {
                Text("The one in iOS Settings").tag("")
                ForEach(PhoneVoice.all) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.navigationLink)
            .onChange(of: phoneVoice) { speaker.stop() }
        } footer: {
            Text("Better-sounding voices can be downloaded in iOS Settings, under Accessibility.")
        }
    }

    private var computerVoices: some View {
        Section {
            if voices.isEmpty {
                if loaded {
                    Text("Connect to your computer to see its voices.").foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            ForEach(voices) { v in
                Button {
                    Task { await choose(v) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(v.title).foregroundStyle(Color.primary)
                            if !v.detail.isEmpty {
                                Text(v.detail).font(.caption).foregroundStyle(Color.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if choosing == v.id {
                            ProgressView()
                        } else if v.isCurrent {
                            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                        }
                    }
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .disabled(choosing != nil)
                .accessibilityAddTraits(v.isCurrent ? .isSelected : [])
            }
        } header: {
            Text("Voice")
        } footer: {
            Text(
                voices.count > 1
                    ? "These are the voices set up in Hermes on your computer. Choosing one changes how Hermes sounds everywhere it speaks."
                    : "Voices you add to Hermes on your computer appear here.")
        }
    }

    private func load() async {
        if app.isDemo {
            if voices.isEmpty { voices = PhoneVoice.samples }
        } else if let api = app.api, let v = try? await api.voices() {
            voices = v
        }
        loaded = true
    }

    private func choose(_ v: HermesVoice) async {
        guard !v.isCurrent, choosing == nil else { return }
        speaker.stop()
        if app.isDemo {
            for i in voices.indices { voices[i].isCurrent = voices[i].id == v.id }
            return
        }
        guard let api = app.api else { return }
        choosing = v.id
        defer { choosing = nil }
        do {
            try await api.chooseVoice(v.id)
            Haptics.tap()
            await load()
        } catch { app.toast(error.friendly) }
    }
}

/// A voice that is on this iPhone, for the language the phone is set to.
struct PhoneVoice: Identifiable {
    let id: String, title: String

    static var all: [PhoneVoice] {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name, $1.language) > ($1.quality.rawValue, $0.name, $0.language) }
            .map { v in
                let region = Locale(identifier: v.language).region.flatMap {
                    Locale.current.localizedString(forRegionCode: $0.identifier)
                }
                let quality: String? =
                    switch v.quality {
                    case .premium: String(localized: "Premium")
                    case .enhanced: String(localized: "Enhanced")
                    default: nil
                    }
                return PhoneVoice(
                    id: v.identifier, title: ([v.name] + [region, quality].compactMap { $0 }).joined(separator: " · "))
            }
    }

    /// What the list looks like with a few voices set up, for the demo.
    static let samples = [
        HermesVoice(id: "piper", title: "Piper", detail: "Amy", isCurrent: true, isLocal: false),
        HermesVoice(id: "casual", title: "Casual", detail: "Runs on your computer", isCurrent: false, isLocal: true),
        HermesVoice(
            id: "storyteller", title: "Storyteller", detail: "Runs on your computer", isCurrent: false, isLocal: true),
    ]
}
