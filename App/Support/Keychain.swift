import Foundation
import HermsightKit
import Security

nonisolated struct ServerProfile: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String, url: URL, username: String
}

/// Tokens readable after first unlock so background refresh works, and never synced or restored to another device.
actor KeychainTokenStore: TokenStore {
    private let account: String, base: URL?
    private var cached: HermesTokens?
    /// With a base address, the share sheet gets a short-lived copy it can send with but not renew.
    init(_ id: UUID, base: URL? = nil) {
        account = id.uuidString
        self.base = base
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.handheldforhermes.tokens",
            kSecAttrAccount as String: account,
        ]
    }

    func load() -> HermesTokens? {
        if let cached { return cached }
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        cached = try? JSONDecoder().decode(HermesTokens.self, from: d)
        return cached
    }

    func save(_ tokens: HermesTokens?) {
        cached = tokens
        if tokens == nil {
            Secrets.save(.sharePass, nil)
        } else if let base, let tokens {
            Secrets.save(.sharePass, try? JSONEncoder().encode(SharePass(base: base, tokens: tokens)))
        }
        guard let tokens,
            let d = try? JSONEncoder()
                .encode(tokens)
        else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attrs: [String: Any] = [
            kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil)
        }
    }
}
