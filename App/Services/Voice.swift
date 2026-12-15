@preconcurrency import AVFoundation
import Foundation
import Observation
import Speech

@Observable final class Dictation {
    private(set) var isListening = false
    private(set) var text = ""
    private(set) var error: String?
    @ObservationIgnored private let microphone = Microphone()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var take = 0
    @ObservationIgnored private var interruption: Task<Void, Never>?

    /// Writing down what was said, on the computer.
    private(set) var isWorking = false
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private weak var app: AppModel?

    /// With Hermes's own speech recognition when the person chose it, otherwise on this iPhone.
    func toggle(_ app: AppModel) async {
        self.app = app
        if isWorking { return }
        if isListening {
            if recorder != nil { await finishRecording() } else { stop() }
        } else if UserDefaults.standard.bool(forKey: Prefs.dictation), app.api != nil {
            await record()
        } else {
            await start()
        }
    }

    private var recording: URL { Self.recording }
    private static var recording: URL { FileManager.default.temporaryDirectory.appending(path: "dictation.m4a") }
    /// What an app that was closed in the middle of a sentence left behind.
    static func tidy() { try? FileManager.default.removeItem(at: recording) }

    private func record() async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        error = nil
        text = ""
        take += 1
        let mine = take
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Allow the microphone in Settings to dictate."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .spokenAudio, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            guard session.isInputAvailable, take == mine else {
                error = "The microphone isn’t available right now."
                return
            }
            let r = try AVAudioRecorder(
                url: recording,
                settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 48_000,
                ])
            // Ten minutes is a long message, and keeps the upload small.
            guard r.record(forDuration: 600) else {
                error = "The microphone couldn’t start."
                return
            }
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: recording.path)
            recorder = r
            isListening = true
        } catch {
            self.error = "The microphone isn’t available right now."
        }
    }

    private func finishRecording() async {
        guard let r = recorder else { return }
        let mine = take
        r.stop()
        recorder = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        defer { try? FileManager.default.removeItem(at: recording) }
        guard let api = app?.api, let d = try? Data(contentsOf: recording), d.count > 1000 else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let said = try await api.transcribe(d, mime: "audio/mp4")
            guard take == mine else { return }
            if said.isEmpty { error = "Nothing was heard." } else { text = said }
        } catch {
            if take == mine { self.error = "Hermes couldn’t write that down. \(error.friendly)" }
        }
    }

    func start() async {
        guard !starting, !isListening else { return }
        starting = true
        defer { starting = false }
        error = nil
        text = ""
        take += 1
        let mine = take
        let speech = await Self.speechPermission()
        guard speech == .authorized, await AVAudioApplication.requestRecordPermission() else {
            error = "Allow the microphone and speech recognition in Settings to dictate."
            return
        }
        guard let rec = SFSpeechRecognizer(), rec.isAvailable else {
            error = "Dictation isn’t available right now."
            return
        }
        // What you say is turned into text on this iPhone or not at all.
        guard rec.supportsOnDeviceRecognition else {
            error = "This language can’t be dictated without sending audio to Apple, so it’s turned off."
            return
        }
        guard take == mine else { return }
        do {
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.addsPunctuation = true
            req.requiresOnDeviceRecognition = true
            try await microphone.start(into: req)
            // Cancelled while the microphone was starting.
            guard take == mine else { return microphone.stop() }
            request = req
            isListening = true
            task = Self.recognize(rec, req) { [weak self] t, done in
                Task { @MainActor in
                    guard let self, self.take == mine else { return }
                    if let t { self.text = t }
                    if done { self.stop() }
                }
            }
            interruption = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(
                    named: AVAudioSession.interruptionNotification
                ).map({ _ in () }) { self?.stop() }
            }
        } catch {
            self.error = "The microphone isn’t available right now."
        }
    }

    /// Stops and ignores whatever is still being recognized, so it can't reappear after the message was sent.
    func cancel() {
        take += 1
        task?.cancel()
        if let r = recorder {
            r.stop()
            recorder = nil
            isListening = false
            try? FileManager.default.removeItem(at: recording)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        stop()
        text = ""
    }

    func stop() {
        interruption?.cancel()
        interruption = nil
        guard isListening || task != nil else { return }
        microphone.stop()
        request?.endAudio()
        task?.finish()
        request = nil
        task = nil
        isListening = false
    }

    // Audio and recognition callbacks arrive on their own threads, so these stay off the main actor.
    nonisolated private static func speechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
    }

    nonisolated private static func recognize(
        _ r: SFSpeechRecognizer, _ req: SFSpeechAudioBufferRecognitionRequest,
        _ out: @escaping @Sendable (String?, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        r.recognitionTask(with: req) { res, err in
            out(res?.bestTranscription.formattedString, err != nil || res?.isFinal == true)
        }
    }
}

/// Starting audio can take seconds when the system is busy, so it happens on its own queue and never holds up the screen.
nonisolated private final class Microphone: @unchecked Sendable {
    private struct Unavailable: Error {}
    private let queue = DispatchQueue(label: "app.hermsight.microphone")
    private var engine: AVAudioEngine?

    func start(into request: SFSpeechAudioBufferRecognitionRequest) async throws {
        nonisolated(unsafe) let request = request
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.begin(request)
                    c.resume()
                } catch {
                    self.end()
                    c.resume(throwing: error)
                }
            }
        }
    }

    func stop() { queue.async { self.end() } }

    private func begin(_ request: SFSpeechAudioBufferRecognitionRequest) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        // Without a microphone, or while a call has it, asking for its sound would crash.
        guard session.isInputAvailable else { throw Unavailable() }
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Unavailable() }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        engine.prepare()
        try engine.start()
    }

    private func end() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = Speaker()
    nonisolated(unsafe) private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    // Music that was turned down while reading comes back up.
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { release() }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { release() }
    nonisolated private func release() {
        Task { @MainActor in
            if !synth.isSpeaking {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private var player: AVAudioPlayer?
    private var fetching: Task<Void, Never>?

    var isSpeaking: Bool { synth.isSpeaking || fetching != nil || player?.isPlaying == true }

    /// With the voice set up in Hermes when the person chose it, otherwise with the iPhone's own.
    @MainActor func speak(_ text: String, _ app: AppModel) {
        stop()
        let plain = text.replacingOccurrences(of: "[#*_`>|]", with: "", options: .regularExpression)
        guard UserDefaults.standard.bool(forKey: Prefs.hermesVoice), let api = app.api else { return say(plain) }
        fetching = Task {
            defer { fetching = nil }
            do {
                guard let sound = try await api.speech(plain), !Task.isCancelled else { return }
                let p = try AVAudioPlayer(data: sound)
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
                p.delegate = self
                guard p.play() else { return say(plain) }
                player = p
            } catch {
                // Hearing it in another voice beats not hearing it.
                if !Task.isCancelled { say(plain) }
            }
        }
    }

    private func say(_ plain: String) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        synth.speak(AVSpeechUtterance(string: plain))
    }

    func stop() {
        fetching?.cancel()
        fetching = nil
        player?.stop()
        player = nil
        synth.stopSpeaking(at: .immediate)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor in
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
