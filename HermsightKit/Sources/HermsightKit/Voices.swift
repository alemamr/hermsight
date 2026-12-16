import Foundation

/// A voice Hermes can read aloud with: one of the kinds it comes with, or one added on the computer.
public struct HermesVoice: Identifiable, Sendable, Hashable {
    /// What Hermes's `tts.provider` setting is set to for this voice.
    public var id: String
    public var title: String
    public var detail: String
    public var isCurrent: Bool
    /// Added on the computer, where it also runs.
    public var isLocal: Bool

    public init(id: String, title: String, detail: String, isCurrent: Bool, isLocal: Bool) {
        (self.id, self.title, self.detail, self.isCurrent, self.isLocal) = (id, title, detail, isCurrent, isLocal)
    }

    /// The kinds Hermes comes with. A name outside this list is one the person added.
    static let builtIn: [String: String] = [
        "edge": "Edge", "elevenlabs": "ElevenLabs", "openai": "OpenAI", "minimax": "MiniMax", "xai": "xAI",
        "mistral": "Mistral", "gemini": "Gemini", "neutts": "NeuTTS", "kittentts": "KittenTTS", "piper": "Piper",
        "deepinfra": "DeepInfra",
    ]

    /// From the saved `tts` settings: the one in use, each built-in kind with settings of its own, and each added one.
    public static func list(_ tts: JSONValue) -> [HermesVoice] {
        let current = (tts["provider"].string ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let inUse = current.isEmpty ? "edge" : current
        var out: [HermesVoice] = []
        for name in builtIn.keys.sorted() where name == inUse || tts[name].object?.isEmpty == false {
            let s = tts[name]
            let voice = s["voice"].string ?? s["voice_id"].string ?? s["model"].string ?? ""
            out.append(
                HermesVoice(
                    id: name, title: builtIn[name] ?? name, detail: Wording.title(voice), isCurrent: name == inUse,
                    isLocal: false))
        }
        let added = (tts["providers"].object ?? [:]).compactMap { name, s -> HermesVoice? in
            let key = name.lowercased()
            guard builtIn[key] == nil, s["command"].string?.isEmpty == false else { return nil }
            return HermesVoice(
                id: name, title: s["label"].string ?? Wording.title(name), detail: s["description"].string ?? "",
                isCurrent: key == inUse, isLocal: true)
        }
        return out + added.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

extension HermesAPI {
    /// The voices Hermes has to choose from on this computer.
    public func voices() async throws -> [HermesVoice] {
        HermesVoice.list(try await call("GET", "/api/config", query: ["include_defaults": "false"])["tts"])
    }

    /// Changes the voice Hermes speaks with, everywhere it speaks. Nothing else in its settings is touched.
    public func chooseVoice(_ id: String) async throws {
        try await call("PUT", "/api/config", body: ["config": ["tts": ["provider": .string(id)]]])
    }
}

/// How fast reading aloud goes, as a multiple of the voice's own pace.
public enum ReadingSpeed {
    public static let choices: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    public static func clamp(_ x: Double) -> Double { x.isFinite && x > 0 ? min(2, max(0.5, x)) : 1 }
    public static func label(_ x: Double) -> String {
        var s = String(format: "%.2f", clamp(x))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s + "×"
    }
    /// The same for VoiceOver, which would read the sign as a letter.
    public static func spoken(_ x: Double) -> String { label(x).dropLast() + " times" }
    /// The iPhone's own voices take a rate from 0 to 1, where a half is their ordinary pace.
    public static func systemRate(_ x: Double) -> Float { Float(min(1, max(0.1, 0.5 + (clamp(x) - 1) * 0.25))) }
}

/// Where a long paragraph can be cut so that its first sentence is heard while the rest is still being made.
public enum ReadingSplit {
    public static func lead(_ text: String) -> (first: String, rest: String)? {
        let c = Array(text)
        guard c.count >= 160 else { return nil }
        for i in 24..<min(c.count - 1, 320) where ".!?".contains(c[i]) && c[i + 1].isWhitespace {
            let first = String(c[...i]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(c[(i + 1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.count >= 60 ? (first, rest) : nil
        }
        return nil
    }
}
