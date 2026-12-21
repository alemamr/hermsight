import Foundation

/// What happened to each alert that asks for an answer, on this iPhone: when it arrived and whether it could be
/// read, which button was used, and each step until Hermes took the answer or why it didn't. Only ids, steps and
/// errors, never what was asked. The app and its alert extension both write here; the app shows it in Settings and
/// hands it to the person's own computer. It goes nowhere else.
nonisolated enum ActionNotes {
    static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.group)?
            .appendingPathComponent("actions.jsonl")
    }
    private static let queue = DispatchQueue(label: "app.hermsight.actions")
    static var build: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
    }

    static func note(_ fields: [String: String]) {
        var line = fields
        line["ts"] = ISO8601DateFormatter().string(from: .now)
        line["build"] = build
        guard let file, let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            return
        }
        queue.sync {
            var all = (try? Data(contentsOf: file)) ?? Data()
            all.append(data)
            all.append(0x0A)
            if all.count > 200_000 { all = all.suffix(100_000) }
            try? all.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        // A copy of the newest lines stays on the phone after the file is handed over, for Settings to show.
        let kept = UserDefaults(suiteName: WidgetSnapshot.group)
        var recent = kept?.stringArray(forKey: "actionNotes") ?? []
        recent.append(String(decoding: data, as: UTF8.self))
        kept?.set(Array(recent.suffix(60)), forKey: "actionNotes")
    }

    /// Newest first, for Settings.
    static func recent() -> [[String: String]] {
        (UserDefaults(suiteName: WidgetSnapshot.group)?.stringArray(forKey: "actionNotes") ?? []).reversed()
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String] }
    }

    static func pending() -> String {
        queue.sync { file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
    }

    /// After the text was handed over: only what was sent goes, a line written meanwhile stays.
    static func sent(_ text: String) {
        queue.sync {
            guard let file else { return }
            let now = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let rest = now.hasPrefix(text) ? String(now.dropFirst(text.count)) : ""
            try? rest.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
