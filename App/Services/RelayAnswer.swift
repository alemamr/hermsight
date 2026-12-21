import CryptoKit
import Foundation
import HermsightKit

/// An answer left at the relay, for a phone that can't reach its computer. Sealed with the key only this phone and
/// its computer have, under a box name only they can work out; the relay holds it ten minutes at most and hands it
/// over once. The plugin collects it while an approval waits, and applies it as if it had come directly.
nonisolated enum RelayAnswer {
    static func box(_ key: Data) -> String {
        SHA256.hash(data: Data("hermsight-answers|".utf8) + key).map { String(format: "%02x", $0) }.joined()
            .prefix(32).description
    }

    static func seal(_ answer: JSONValue, key: Data) -> String? {
        guard
            let sealed = try? AES.GCM.seal(
                answer.data(), using: SymmetricKey(data: key),
                authenticating: Data("answer-1".utf8)
            ).combined
        else { return nil }
        return sealed.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func leave(_ answer: JSONValue) async -> Bool {
        guard let relay = AlertRelay.url, let key = Secrets.load(.alertKey), key.count == 32,
            let item = seal(answer, key: key)
        else { return false }
        ConnectionLedger.shared.note(relay, "Leaving an answer at the alert relay")
        var r = URLRequest(url: relay.appending(path: "v1/answer"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["box": box(key), "item": item])
        r.timeoutInterval = 8
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        let s = URLSession(configuration: c)
        defer { s.finishTasksAndInvalidate() }
        guard let (_, response) = try? await s.data(for: r) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
