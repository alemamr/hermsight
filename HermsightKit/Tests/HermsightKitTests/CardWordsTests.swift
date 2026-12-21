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
}
