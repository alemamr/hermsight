import Foundation
import HermsightKit
import Observation

/// Hermes's own commands and skills, and the ones this person uses most.
@Observable final class CommandsModel {
    private(set) var all: [SlashCommand] = []
    private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: "recentCommands") ?? []
    @ObservationIgnored unowned var app: AppModel!
    @ObservationIgnored private var loading: Task<Void, Never>?

    var favorites: [SlashCommand] { recent.prefix(6).compactMap { n in all.first { $0.name == n } } }
    var categories: [(String, [SlashCommand])] {
        var order: [String] = []
        var groups: [String: [SlashCommand]] = [:]
        for c in all {
            if groups[c.category] == nil { order.append(c.category) }
            groups[c.category, default: []].append(c)
        }
        // A long list of skills belongs after the commands.
        return order.sorted { ($0 == "Skills" ? 1 : 0) < ($1 == "Skills" ? 1 : 0) }.map { ($0, groups[$0] ?? []) }
    }

    func restore() async {
        if all.isEmpty, let v = await DiskCache.shared.load(JSONValue.self, "commands.json") {
            all = SlashCommand.parse(v)
        }
    }

    func clear() {
        all = []
        recent = []
        UserDefaults.standard.removeObject(forKey: "recentCommands")
    }

    func setDemo(_ v: JSONValue) { all = SlashCommand.parse(v) }

    func refresh() {
        guard loading == nil, let socket = app.socket, app.connection == .online else { return }
        loading = Task {
            defer { loading = nil }
            guard let v = try? await socket.call("commands.catalog"), app.socket === socket else { return }
            let c = SlashCommand.parse(v)
            if c != all {
                all = c
                await DiskCache.shared.save(v, "commands.json")
            }
        }
    }

    func used(_ name: String) {
        recent = Array(([name] + recent.filter { $0 != name }).prefix(12))
        UserDefaults.standard.set(recent, forKey: "recentCommands")
    }
}
