import Foundation

/// Small JSON files on disk, written off the main actor.
actor DiskCache {
    static let shared = DiskCache()
    nonisolated static let root: URL = {
        let u = URL.applicationSupportDirectory.appending(path: "Hermsight")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        // Chats and boards live on the person's own computer; a copy in iCloud backup would be one more place they are.
        var v = u
        var no = URLResourceValues()
        no.isExcludedFromBackup = true
        try? v.setResourceValues(no)
        return u
    }()
    nonisolated static func url(_ name: String) -> URL {
        root.appending(
            path: name.unicodeScalars.map {
                CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) ? String($0) : "_"
            }.joined())
    }

    func save<T: Encodable & Sendable>(_ v: T, _ name: String) {
        guard let d = try? JSONEncoder().encode(v) else { return }
        try? d.write(to: Self.url(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func load<T: Decodable & Sendable>(_ t: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: Self.url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: Self.url(name)) }
    func wipe() {
        for f in (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
    }
}
