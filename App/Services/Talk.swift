import Foundation
import HermsightKit
import Observation
import UIKit

/// A spoken conversation: it listens, sends what was said when the speaker pauses, reads the answer aloud, and listens
/// again. The microphone is off while Hermes works or speaks.
@Observable final class Talk {
    enum Phase: Equatable { case off, listening, thinking, speaking }
    static let shared = Talk()

    private(set) var phase = Phase.off
    /// What has been heard so far, as it is being said.
    private(set) var heard = ""
    /// Why it ended, when it wasn't the person who ended it.
    private(set) var note: String?
    /// The chat it is running in.
    private(set) var chat: String?

    @ObservationIgnored private let dictation = Dictation()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var hurry = false

    func isOn(in store: ChatStore) -> Bool { phase != .off && chat == store.id }

    func start(_ store: ChatStore, _ app: AppModel) {
        guard loop == nil else { return }
        Speaker.shared.stop()
        note = nil
        chat = store.id
        phase = .listening
        UIApplication.shared.isIdleTimerDisabled = true
        loop = Task { [weak self] in
            await self?.run(store, app)
            guard !Task.isCancelled else { return }
            self?.stop()
            if let why = self?.note { app.toast(why) }
        }
    }

    func stop() {
        guard phase != .off || loop != nil else { return }
        loop?.cancel()
        loop = nil
        dictation.cancel()
        if phase == .speaking { Speaker.shared.stop() }
        phase = .off
        heard = ""
        chat = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Sends what has been heard without waiting for a pause.
    func sendNow() { hurry = true }

    /// Stops the reading so the person can speak.
    func interrupt() { if phase == .speaking { Speaker.shared.stop() } }

    private func run(_ store: ChatStore, _ app: AppModel) async {
        let clock = ContinuousClock()
        var quietSince = clock.now
        var broken = 0
        while !Task.isCancelled {
            let began = clock.now
            guard let said = await listen(app) else { return }
            if said.isEmpty {
                // The iPhone stops listening by itself after a few seconds of silence. That is a pause, not the end:
                // listening starts again until nothing has been said for a good while.
                broken = clock.now - began < .seconds(1) ? broken + 1 : 0
                if broken >= 3 {
                    note = dictation.error ?? "Listening isn’t working right now, so talking stopped."
                    return
                }
                if clock.now - quietSince > .seconds(90) {
                    note = "Nothing was said for a while, so talking stopped."
                    return
                }
                continue
            }
            broken = 0
            heard = said
            phase = .thinking
            store.send(text: said)
            guard await answer(store, app, to: said) else { return }
            quietSince = clock.now
        }
    }

    /// What was said, once the speaker has paused. Nothing when listening couldn't start or went on too long in silence.
    private func listen(_ app: AppModel) async -> String? {
        phase = .listening
        heard = ""
        hurry = false
        await dictation.toggle(app)
        guard dictation.isListening else {
            note = dictation.error ?? "The microphone couldn’t start."
            return nil
        }
        let clock = ContinuousClock()
        var last = clock.now
        var spoke = false
        var text = ""
        while dictation.isListening, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
            if let level = dictation.loudness() {
                if level > -32 {
                    spoke = true
                    last = clock.now
                }
            } else if dictation.text != text {
                text = dictation.text
                heard = text
                spoke = !text.isEmpty
                last = clock.now
            }
            let quiet = clock.now - last
            if spoke, hurry || quiet > .milliseconds(1500) { break }
            if !spoke, quiet > .seconds(90) {
                note = "Nothing was said for a while, so talking stopped."
                dictation.cancel()
                return nil
            }
        }
        guard !Task.isCancelled else { return nil }
        if spoke { phase = .thinking }
        if dictation.isListening { await dictation.finish() }
        // The last word can arrive a moment after the microphone closes.
        if dictation.text.isEmpty || dictation.text == text { try? await Task.sleep(for: .milliseconds(250)) }
        let said = dictation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled else { return nil }
        dictation.cancel()
        return said
    }

    /// Reads each reply as it is finished, until Hermes is done. False when no answer came.
    private func answer(_ store: ChatStore, _ app: AppModel, to said: String) async -> Bool {
        var read: Set<String> = []
        var started = false
        var asked = false
        let clock = ContinuousClock()
        let began = clock.now
        while !Task.isCancelled {
            let t = store.transcript
            let fresh = t.items.replies(to: said)
            started = started || t.isRunning || !fresh.isEmpty
            if let next = fresh.first(where: { !read.contains($0.id) }) {
                read.insert(next.id)
                phase = .speaking
                Speaker.shared.read(store.blocks(for: next).map(\.spoken), id: next.id, app)
                while Speaker.shared.isSpeaking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
                if !Task.isCancelled { phase = .thinking }
                continue
            }
            if !t.prompts.isEmpty, !asked {
                // It can't be answered by voice, so it says where to look.
                asked = true
                phase = .speaking
                Speaker.shared.speak("Hermes needs your answer on the screen.", app)
                while Speaker.shared.isSpeaking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
                if !Task.isCancelled { phase = .thinking }
                continue
            }
            if started, !t.isRunning, t.prompts.isEmpty { return true }
            if !started, clock.now - began > .seconds(25) {
                note = "Hermes didn’t answer, so talking stopped. Your message is in the chat."
                return false
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }
}
