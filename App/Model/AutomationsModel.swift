import Foundation
import HermsightKit
import Observation

@Observable final class AutomationsModel {
    private(set) var jobs: [CronJob] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var busy: Set<String> = []
    @ObservationIgnored unowned var app: AppModel!
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var later: Task<Void, Never>?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var shown = 0

    var upcoming: [CronJob] { jobs.filter { !$0.isPaused && $0.nextRun != nil }.sorted { $0.nextRun! < $1.nextRun! } }
    var failing: [CronJob] { jobs.filter { $0.failing && !$0.isPaused } }

    func clear() {
        later?.cancel()
        shown = asked
        jobs = []
        error = nil
    }

    func set(_ j: [CronJob]) { jobs = j }
    func refresh() async {
        guard let api = app.api else { return }
        isLoading = jobs.isEmpty
        asked += 1
        let mine = asked
        defer { isLoading = false }
        do {
            let j = try await api.cronJobs()
                .sorted { ($0.isPaused ? 1 : 0, $0.name.lowercased()) < ($1.isPaused ? 1 : 0, $1.name.lowercased()) }
            // A slow answer to an older question must not undo a newer one.
            guard app.api === api, mine > shown else { return }
            shown = mine
            if j != jobs {
                jobs = j
                app.pro.rethink()
            }
            error = nil
        } catch { if !error.isCancellation { self.error = error.friendly } }
        lookAgain()
    }

    /// Looks again when the next run is due, and now and then anyway, so a screen left open for days still tells the
    /// truth even if a change was made where Hermes doesn't announce it.
    private func lookAgain() {
        later?.cancel()
        let due = jobs.filter { !$0.isPaused }.compactMap(\.nextRun).filter { $0 > .now }.min()
        let wait = min(max((due?.timeIntervalSinceNow ?? 600) + 4, 20), 600)
        later = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            if app.isActive, app.connection == .online { await refresh() }
        }
    }

    func refreshSoon() {
        soon?.cancel()
        soon = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { await refresh() }
        }
    }

    func toggle(_ j: CronJob) async { await act(j, j.isPaused ? "resume" : "pause") }
    func run(_ j: CronJob) async {
        app.toast("Running “\(j.displayName)”")
        await act(j, "trigger")
    }

    private func act(_ j: CronJob, _ action: String) async {
        guard let api = app.api else {
            // Sample data behaves like the real thing as far as it can.
            if let i = jobs.firstIndex(where: { $0.id == j.id }), action != "trigger" {
                jobs[i].enabled = action == "resume"
                jobs[i].state = ""
            }
            return
        }
        busy.insert(j.id)
        defer { busy.remove(j.id) }
        await app.attempt {
            do { try await api.cron(j.id, action) } catch HermesError.http(404, _) {
                throw HermesError.http(404, "“\(j.displayName)” was deleted on your computer.")
            }
        }
        await refresh()
    }

    func delete(_ j: CronJob) async {
        guard let api = app.api else {
            jobs.removeAll { $0.id == j.id }
            return
        }
        // Already gone is what was asked for.
        await app.attempt { do { try await api.deleteCron(j.id) } catch HermesError.http(404, _) {} }
        await refresh()
    }

    func save(id: String?, name: String, prompt: String, schedule: String) async throws {
        guard let api = app.api else {
            let new = CronJob(sample: id ?? UUID().uuidString, name: name, prompt: prompt, schedule: schedule)
            if let i = jobs.firstIndex(where: { $0.id == new.id }) { jobs[i] = new } else { jobs.append(new) }
            return
        }
        if let id {
            // Only what was changed here is sent, so a change made on the computer meanwhile stays.
            let old = jobs.first { $0.id == id }
            var new: [String: JSONValue] = [:]
            if old?.name != name { new["name"] = .string(name) }
            if old?.prompt != prompt { new["prompt"] = .string(prompt) }
            if old?.schedule != schedule { new["schedule"] = .string(schedule) }
            guard !new.isEmpty else { return }
            do { try await api.updateCron(id, .object(new)) } catch HermesError.http(404, _) {
                await refresh()
                throw HermesError.http(
                    404, "This automation was deleted on your computer. Save it as a new one instead.")
            }
        } else {
            try await api.createCron(name: name, prompt: prompt, schedule: schedule)
        }
        await refresh()
    }
}
