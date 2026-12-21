import Foundation
import HermsightKit

/// What happened each time a button on an alert or on the Lock Screen card was used: which one, for which request,
/// and each step until Hermes took the answer or why it didn't. Only ids, steps and errors, never what was asked.
/// Kept on this iPhone until it reaches the person's own computer, where the plugin keeps the last few hundred in
/// hermsight/actions.jsonl. It goes nowhere else.
enum ActionLog {
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.hermsight.ios")?
            .appendingPathComponent("actions.jsonl")
    }
    private static let queue = DispatchQueue(label: "app.hermsight.actions")

    static func note(_ fields: [String: String]) {
        var line = fields
        line["ts"] = ISO8601DateFormatter().string(from: .now)
        guard let file, let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            return
        }
        queue.sync {
            var all = (try? Data(contentsOf: file)) ?? Data()
            all.append(data)
            all.append(0x0A)
            // A phone that never reaches its computer keeps only the latest.
            if all.count > 200_000 { all = all.suffix(100_000) }
            try? all.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Hands what was written to the computer, then forgets it here.
    static func send(_ api: HermesAPI, device: String) async {
        guard let file else { return }
        let text = queue.sync { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        guard !text.isEmpty else { return }
        do {
            try await api.makeDirectory("~/.hermes/hermsight/actions")
            try await api.writeText(
                "~/.hermes/hermsight/actions/\(device)-\(Int(Date.now.timeIntervalSince1970)).jsonl", text)
            queue.sync {
                // Only what was sent goes; a line written meanwhile stays for next time.
                let now = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                let rest = now.hasPrefix(text) ? String(now.dropFirst(text.count)) : ""
                try? rest.write(to: file, atomically: true, encoding: .utf8)
            }
        } catch {}
    }
}
