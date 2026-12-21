import Foundation
import HermsightKit

/// The app's side of ActionNotes: the record of each alert answer, handed to the person's own computer, where the
/// plugin keeps the last few hundred lines in hermsight/actions.jsonl.
nonisolated enum ActionLog {
    static func note(_ fields: [String: String]) { ActionNotes.note(fields) }

    static func send(_ api: HermesAPI, device: String) async {
        let text = ActionNotes.pending()
        guard !text.isEmpty else { return }
        do {
            try await api.makeDirectory("~/.hermes/hermsight/actions")
            try await api.writeText(
                "~/.hermes/hermsight/actions/\(device)-\(Int(Date.now.timeIntervalSince1970)).jsonl", text)
            ActionNotes.sent(text)
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            ActionNotes.note(["from": "app", "step": "couldn’t hand the notes to the computer: \(why)"])
        }
    }
}
