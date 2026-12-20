@preconcurrency import AVFoundation
import Foundation
import HermsightKit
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

    /// Ends the sentence: what was recorded is written down, or the recognizer is told that was all.
    func finish() async {
        if recorder != nil { await finishRecording() } else { stop() }
    }

    /// How loud the room is, in decibels below full, while Hermes does the listening. Nothing otherwise.
    func loudness() -> Float? {
        guard let r = recorder else { return nil }
        r.updateMeters()
        return r.averagePower(forChannel: 0)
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
            try MicrophoneProblem.open(.default)
            guard take == mine else { return }
            let r: AVAudioRecorder
            do {
                r = try AVAudioRecorder(
                    url: recording,
                    settings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 32_000,
                    ])
            } catch { throw MicrophoneProblem(step: "recorder", error) }
            r.isMeteringEnabled = true
            // Ten minutes is a long message, and keeps the upload small.
            guard r.record(forDuration: 600) else { throw MicrophoneProblem(step: "recording") }
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: recording.path)
            recorder = r
            isListening = true
        } catch {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.error = MicrophoneProblem.words(error)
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
            self.error = MicrophoneProblem.words(error)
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

/// Which step of starting the microphone failed, and the number iOS gave for it. It is shown with the message, so a
/// report of "the microphone doesn't work" says where to look.
nonisolated struct MicrophoneProblem: Error {
    var step: String
    var code = 0

    init(step: String, _ error: Error? = nil) {
        self.step = step
        code = (error as NSError?)?.code ?? 0
    }

    static func words(_ error: Error) -> String {
        let p = error as? MicrophoneProblem ?? MicrophoneProblem(step: "start", error)
        let busy = p.step == "input" ? "Something else is using it. " : ""
        return "The microphone couldn’t start. \(busy)Try once more. (\(p.step) \(p.code))"
    }

    /// Gets the iPhone ready to listen. The finer settings are asked for first; an iPhone that refuses them still
    /// has the plain ones.
    static func open(_ mode: AVAudioSession.Mode) throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: mode, options: .duckOthers)
        } catch {
            do { try session.setCategory(.record) } catch { throw MicrophoneProblem(step: "settings", error) }
        }
        do {
            try session.setActive(true)
        } catch {
            // Whatever was sounding a moment ago may still be letting go.
            Thread.sleep(forTimeInterval: 0.3)
            do { try session.setActive(true) } catch { throw MicrophoneProblem(step: "session", error) }
        }
        // Without a microphone, or while a call has it, asking for its sound would crash.
        guard session.isInputAvailable else { throw MicrophoneProblem(step: "input") }
    }
}

/// Starting audio can take seconds when the system is busy, so it happens on its own queue and never holds up the screen.
nonisolated private final class Microphone: @unchecked Sendable {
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
        try MicrophoneProblem.open(.measurement)
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicrophoneProblem(step: "format") }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch { throw MicrophoneProblem(step: "engine", error) }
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

/// Reads aloud a part at a time, so it can be paused, stopped, or moved to another paragraph.
///
/// Marked for the main actor by name: Xcode 26 does not apply the project's default to a class with these two
/// delegates, and without the mark every method here is treated as free-running.
@MainActor @Observable final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = Speaker()
    /// What is being read, the part it has reached, and whether it's being held there.
    private(set) var reading: String?
    private(set) var part = 0
    private(set) var count = 0
    private(set) var isPaused = false
    /// Waiting for Hermes's voice to arrive.
    private(set) var isLoading = false
    /// How fast it reads, as a multiple of the voice's own pace. Kept between readings.
    private(set) var speed = ReadingSpeed.clamp(UserDefaults.standard.object(forKey: Prefs.voiceSpeed) as? Double ?? 1)

    @ObservationIgnored nonisolated(unsafe) private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var parts: [String] = []
    /// What is asked for and played in one go: a whole part, or one of the two pieces of the part a reading starts on.
    private struct Clip {
        var part: Int, text: String
    }
    @ObservationIgnored private var clips: [Clip] = []
    @ObservationIgnored private var clip = 0
    @ObservationIgnored private var sounds: [String: Task<Data?, Never>] = [:]
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var utterance: AVSpeechUtterance?
    @ObservationIgnored private var api: HermesAPI?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var interruption: Task<Void, Never>?

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { reading != nil }
    func has(_ i: Int) -> Bool { parts.indices.contains(i) && !parts[i].isEmpty }

    /// One piece of text, with nothing to jump between.
    func speak(_ text: String, _ app: AppModel) { read([text], id: "", app) }

    /// With the voice set up in Hermes when the person chose it, otherwise with the iPhone's own.
    func read(_ texts: [String], id: String, from: Int = 0, _ app: AppModel) {
        stop()
        parts = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.contains(where: { !$0.isEmpty }) else { return parts = [] }
        api = UserDefaults.standard.bool(forKey: Prefs.hermesVoice) ? app.api : nil
        reading = id
        count = parts.count
        // Its own sound rather than one mixed over music: that is what lets it carry on with the phone locked or
        // another app in front, and be paused from the Lock Screen and from headphones.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        // A call or an alarm holds the reading where it was.
        interruption = Task { [weak self] in
            let began = NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification)
                .map { ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == 1 }
            for await b in began where b { self?.pause() }
        }
        play(from)
    }

    /// Starts from a part. With Hermes's voice a long part gives its first sentence alone, so the wait before the first
    /// sound is one sentence long, not a paragraph.
    private func play(_ from: Int) {
        var i = max(0, from)
        while i < parts.count, parts[i].isEmpty { i += 1 }
        guard i < parts.count else { return stop() }
        clips = parts.enumerated().flatMap { n, text -> [Clip] in
            if text.isEmpty { return [] }
            if n == i, api != nil, let cut = ReadingSplit.lead(text) {
                return [Clip(part: n, text: cut.first), Clip(part: n, text: cut.rest)]
            }
            return [Clip(part: n, text: text)]
        }
        let wanted = Set(clips.map(\.text))
        for (text, sound) in sounds where !wanted.contains(text) { sound.cancel() }
        sounds = sounds.filter { wanted.contains($0.key) }
        play(clip: clips.firstIndex { $0.part == i } ?? 0)
    }

    private func play(clip c: Int) {
        halt()
        guard clips.indices.contains(c) else { return stop() }
        clip = c
        part = clips[c].part
        run += 1
        let mine = run
        ReadingControls.show(part: part, of: count, paused: isPaused)
        let text = clips[c].text
        guard let api else { return say(text) }
        isLoading = true
        let ahead = Set(clips[c...].map(\.text))
        sounds = sounds.filter { ahead.contains($0.key) }
        let sound = fetch(text, api)
        // The next one is asked for while this one plays, so there is no gap between them.
        if clips.indices.contains(c + 1) { _ = fetch(clips[c + 1].text, api) }
        Task {
            let d = await sound.value
            guard run == mine else { return }
            isLoading = false
            guard let d, let p = try? AVAudioPlayer(data: d) else {
                // Hearing it in another voice beats not hearing it.
                self.api = nil
                if !isPaused { say(text) }
                return
            }
            p.delegate = self
            // The pitch stays where it was; only the pace changes.
            p.enableRate = true
            p.rate = Float(speed)
            player = p
            if !isPaused, !p.play() {
                player = nil
                self.api = nil
                say(text)
            }
        }
    }

    private func fetch(_ text: String, _ api: HermesAPI) -> Task<Data?, Never> {
        if let t = sounds[text] { return t }
        let t = Task { try? await api.speech(text) }
        sounds[text] = t
        return t
    }

    private func say(_ text: String) {
        isLoading = false
        let u = AVSpeechUtterance(string: text)
        u.rate = ReadingSpeed.systemRate(speed)
        if let id = UserDefaults.standard.string(forKey: Prefs.phoneVoice), !id.isEmpty,
            let voice = AVSpeechSynthesisVoice(identifier: id)
        {
            u.voice = voice
        }
        utterance = u
        synth.speak(u)
    }

    /// Silences what is sounding without ending the reading.
    private func halt() {
        player?.stop()
        player = nil
        utterance = nil
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
    }

    func pause() {
        guard reading != nil, !isPaused else { return }
        isPaused = true
        player?.pause()
        if synth.isSpeaking { synth.pauseSpeaking(at: .immediate) }
        ReadingControls.show(part: part, of: count, paused: true)
    }

    func resume() {
        guard reading != nil, isPaused else { return }
        isPaused = false
        try? AVAudioSession.sharedInstance().setActive(true)
        ReadingControls.show(part: part, of: count, paused: false)
        if let player {
            if !player.play() { play(clip: clip) }
        } else if synth.isPaused {
            synth.continueSpeaking()
        } else if !isLoading {
            play(clip: clip)
        }
    }

    func toggle() { if isPaused { resume() } else { pause() } }

    /// Takes effect at once: a recorded voice changes pace where it is, the iPhone's own starts its paragraph again.
    func setSpeed(_ x: Double) {
        speed = ReadingSpeed.clamp(x)
        UserDefaults.standard.set(speed, forKey: Prefs.voiceSpeed)
        if let player {
            player.rate = Float(speed)
        } else if utterance != nil, !isPaused {
            play(clip: clip)
        }
    }

    /// Carries on from another part.
    func jump(to i: Int) {
        guard reading != nil, has(i) else { return }
        isPaused = false
        play(i)
    }

    /// The part before or after the one being read.
    func skip(_ by: Int) {
        var i = part + by
        while parts.indices.contains(i), parts[i].isEmpty { i += by }
        if i < 0 { jump(to: part) } else if i >= parts.count { stop() } else { jump(to: i) }
    }

    func stop() {
        run += 1
        for t in sounds.values { t.cancel() }
        sounds = [:]
        halt()
        interruption?.cancel()
        interruption = nil
        let was = reading != nil
        reading = nil
        parts = []
        clips = []
        (part, clip, count, isPaused, isLoading, api) = (0, 0, 0, false, false, nil)
        // Music that stopped for the reading starts again.
        if was {
            ReadingControls.hide()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // The system calls these on its own threads. A sound that was stopped on purpose is no longer the current one, so
    // only the natural end of the current one moves the reading on.
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let ended = ObjectIdentifier(u)
        Task { @MainActor in
            guard let mine = utterance, ObjectIdentifier(mine) == ended else { return }
            utterance = nil
            play(clip: clip + 1)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        let ended = ObjectIdentifier(p)
        Task { @MainActor in
            guard let mine = player, ObjectIdentifier(mine) == ended else { return }
            player = nil
            play(clip: clip + 1)
        }
    }
}
