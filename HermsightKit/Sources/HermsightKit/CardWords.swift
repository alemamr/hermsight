import CryptoKit
import Foundation

/// What a Lock Screen card asks, sealed by the computer with this phone's alert key, so that Apple and the relay
/// carry it unread. The card opens it as it is drawn, and says it in plain words.
public enum CardWords {
    public static func open(_ locked: String?, key: Data?) -> String? {
        guard let locked, let key, key.count == 32, locked.count <= 800 else { return nil }
        var s = locked.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s), let box = try? AES.GCM.SealedBox(combined: d),
            let plain = try? AES.GCM.open(
                box, using: SymmetricKey(data: key), authenticating: Data("card-words-1".utf8)),
            let o = try? JSONSerialization.jsonObject(with: plain) as? [String: Any], let w = o["w"] as? String
        else { return nil }
        let t = w.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : line(t)
    }

    /// "Delete the hermsight-test folder in Downloads" for a command; words that are already words stay.
    public static func line(_ asked: String) -> String {
        // A script's own first line says what it is for, which tells more than the list of files it opens.
        CommandExplainer.screen(asked) ?? CommandExplainer.purpose(asked) ?? CommandExplainer.readableTitle(asked)
    }
}
