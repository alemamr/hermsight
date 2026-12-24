import Foundation
import Testing

@testable import HermsightKit

struct CardWordsTests {
    /// Sealed by the plugin (live.seal_words) with a fixed key and nonce: the card opens it and says it plainly.
    @Test func theCardOpensWhatTheComputerSealed() throws {
        let key = Data((0..<32).map { UInt8($0) })
        let locked =
            "AAAAAAAAAAAAAAAAdZ7C_I8Moc9liIRHfgzvtpYsIT1E7gFL87Hb5reSLj8pN5KRXpfLchG-UdXh7kluiSdhxllRZoVwlh8GakBuxMlPHiqx8XDC86nz5zYEaLl9NRa5AIhlYRSGNGPef_GQ93FuJwx_zIk5WUYUowSafQydckvIXDG88DIH2kQEG6JenrasywkvWTxG-Ntgh6YaAXhtX_6K48anKllyTkZOwh9C5AU53PuvpaCR9xwqyvYQzXLhzej69UW8KWCENCJcQpXBY6o_vRUDjCaYC2J8izAIaLwt7130dEHKtAZ_0dsLFFyoxeno3ytaMjtIW_BNWEgn4OusiBRSHisySkIC4VzA-i0wmKBjixc7OH9-qSo"
        let words = try #require(CardWords.open(locked, key: key))
        #expect(words.localizedCaseInsensitiveContains("hermsight-test"))
        #expect(!words.contains("rm -rf"), "said in plain words, not as the command")
        #expect(CardWords.open(locked, key: Data(repeating: 7, count: 32)) == nil, "another phone's key opens nothing")
        #expect(CardWords.open(nil, key: key) == nil)
    }

    @Test func aScriptIsNamedByWhatItIsFor() {
        let cut =
            "python3 - <<'EOF'\n# Add up the year's expenses by category\nimport csv\nrows = open('/home/sam/expenses.cs"
        #expect(CardWords.line(cut) == "Add up the year's expenses by category")
    }

    @Test func wordsTheAppOpenedAreThereForTheCard() throws {
        let d = try #require(UserDefaults(suiteName: "card-asks-\(UUID().uuidString)"))
        let asks = CardAsks(d)
        asks.keep("p1", "Delete the old folder")
        #expect(asks.words("p1") == "Delete the old folder")
        #expect(asks.words("p2") == nil)
        #expect(asks.words("p1", now: .now.addingTimeInterval(CardAsks.keeps + 1)) == nil, "not kept for long")
        for n in 0..<20 { asks.keep("n\(n)", "x", at: .now.addingTimeInterval(Double(n) + 1)) }
        #expect(asks.words("p1") == nil, "only the newest few")
        #expect(asks.words("n19") == "x")
    }
}
