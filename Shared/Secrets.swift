import Foundation

/// The few secrets the app keeps: in the Keychain of this device only, never synced, never in a backup.
/// Shared with the app's own extensions through the app group.
nonisolated enum Secrets {
    enum Name: String { case sharePass, alertKey, relay, server, ntfyTopic, pushToken }
    private static func query(_ n: Name) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.hermsight.secrets",
            kSecAttrAccount as String: n.rawValue, kSecAttrAccessGroup as String: WidgetSnapshot.group,
        ]
    }

    static func load(_ n: Name) -> Data? {
        var q = query(n)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    @discardableResult static func save(_ n: Name, _ d: Data?) -> Bool {
        guard let d else { return SecItemDelete(query(n) as CFDictionary) == errSecSuccess }
        let a: [String: Any] = [
            kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let s = SecItemUpdate(query(n) as CFDictionary, a as CFDictionary)
        return s == errSecSuccess
            || (s == errSecItemNotFound && SecItemAdd(query(n).merging(a) { $1 } as CFDictionary, nil) == errSecSuccess)
    }

    static func wipe() {
        SecItemDelete(
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "app.hermsight.secrets",
                kSecAttrAccessGroup as String: WidgetSnapshot.group,
            ] as CFDictionary)
        SecItemDelete(
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.hermsight.tokens"]
                as CFDictionary)
    }
}

/// Which alerts have arrived, so the app can prove that alerts work without asking anyone. Ids only, for a day.
nonisolated enum AlertReceipts {
    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.group)?.appending(
            path: "received.json")
    }

    static func load() -> [String: Date] {
        guard let url, let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Date].self, from: d)) ?? [:]
    }

    static func add(_ id: String) {
        guard let url else { return }
        var r = load().filter { Date.now.timeIntervalSince($0.value) < 86400 }
        r[id] = .now
        if r.count > 60 {
            r = Dictionary(
                uniqueKeysWithValues: r.sorted { $0.value > $1.value }
                    .prefix(60)
                    .map { ($0.key, $0.value) })
        }
        try? JSONEncoder()
            .encode(r)
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
