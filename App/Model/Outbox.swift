import Foundation
import HermsightKit
import Observation

/// Messages the computer has not accepted yet. Survives the app being killed.
@Observable final class Outbox {
    private(set) var items: [OutboxItem] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    func restore() async { items = await DiskCache.shared.load(Readable<OutboxItem>.self, "outbox.json")?.items ?? [] }
    func add(_ i: OutboxItem) {
        items.append(i)
        persist()
    }

    func update(_ i: OutboxItem) {
        if let n = items.firstIndex(where: { $0.id == i.id }) {
            items[n] = i
            persist()
        }
    }

    func remove(_ id: String) {
        for a in items.first(where: { $0.id == id })?.attachments ?? [] {
            try? FileManager.default.removeItem(at: a.url)
        }
        items.removeAll { $0.id == id }
        persist()
    }

    /// Attachments that were picked but never sent, left behind when the app was closed.
    func sweep() {
        let kept = Set(items.flatMap(\.attachments).map(\.url.lastPathComponent))
        for f in (try? FileManager.default.contentsOfDirectory(at: DiskCache.root, includingPropertiesForKeys: nil))
            ?? []
        where f.lastPathComponent.hasPrefix("outbox-") && !kept.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    func clear() {
        items = []
        persist()
    }

    private func persist() {
        let v = items
        let before = saving
        // In order: an older list written last would bring back what was already sent.
        saving = Task {
            await before?.value
            await DiskCache.shared.save(v, "outbox.json")
        }
    }
}
