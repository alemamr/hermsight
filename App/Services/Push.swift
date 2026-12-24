import ActivityKit
import Foundation
import HermsightKit
import Observation
import UIKit
import UserNotifications

/// What the phone tells the plugin about how to reach it.
@Observable final class PushModel {
    enum Permission { case unknown, notAsked, quiet, denied, allowed }
    private(set) var permission = Permission.unknown
    /// Starts as the one this install last had. iOS hands it over again a moment after each launch, and what the
    /// computer is told in between must not be "there's no way to reach me": alerts sent then would be lost.
    var deviceToken: String? = Secrets.load(.pushToken).flatMap { String(data: $0, encoding: .utf8) } {
        didSet {
            if deviceToken != oldValue {
                Secrets.save(.pushToken, deviceToken.map { Data($0.utf8) })
                save()
                Task { await registerRelay() }
            }
        }
    }
    private(set) var relay: RelayAddress? = Secrets.load(.relay)
        .flatMap { try? JSONDecoder().decode(RelayAddress.self, from: $0) }
    /// Where the computer starts a Lock Screen card on this phone when an approval waits and no card is up: the
    /// push-to-start address iOS gives, sealed by the relay like the alert address.
    private var cardStart: RelayAddress?
    private var watchingStarts = false

    /// iOS hands out the address once and again when it changes; each is passed on to the computer.
    func watchCardStarts() {
        guard !watchingStarts else { return }
        watchingStarts = true
        Task { [weak self] in
            for await data in Activity<RunActivityAttributes>.pushToStartTokenUpdates {
                let token = data.map { String(format: "%02x", $0) }.joined()
                guard let url = AlertRelay.url,
                    let a = try? await RelayAddress.register(url, token: token, sandbox: Self.sandbox)
                else { continue }
                self?.cardStart = a
                self?.save()
            }
        }
    }
    enum TestState: Equatable { case idle, sending, arrived, sent, failed(String) }
    private(set) var test = TestState.idle
    var ntfyContents = UserDefaults.standard.bool(forKey: Prefs.ntfyContents) {
        didSet {
            UserDefaults.standard.set(ntfyContents, forKey: Prefs.ntfyContents)
            save()
        }
    }
    var apnsError: String?
    private(set) var bridgeVersion: String?
    private(set) var bridgeLastSeen: Date?
    /// Whether this computer holds a key for Apple's push. Without one, ntfy is the way.
    private(set) var macHasApple = false
    private(set) var testResult: String?
    var ntfyEnabled = UserDefaults.standard.bool(forKey: "ntfyEnabled") {
        didSet {
            UserDefaults.standard.set(ntfyEnabled, forKey: "ntfyEnabled")
            save()
        }
    }
    /// Whether the person asked to hear about this kind of thing.
    func wants(_ k: InboxEvent.Kind) -> Bool {
        switch k {
        case .done, .stopped, .note: onDone
        case .approval, .question, .expired: onApproval
        case .failed: onFailure
        case .board: onBoard
        case .cron: onCron
        case .test: true
        }
    }
    var onDone = UserDefaults.standard.object(forKey: "pushDone") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onDone, forKey: "pushDone")
            save()
        }
    }
    var onApproval = UserDefaults.standard.object(forKey: "pushApproval") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onApproval, forKey: "pushApproval")
            save()
        }
    }
    var onFailure = UserDefaults.standard.object(forKey: "pushFailure") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onFailure, forKey: "pushFailure")
            save()
        }
    }
    var onBoard = UserDefaults.standard.object(forKey: "pushBoard") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onBoard, forKey: "pushBoard")
            save()
        }
    }
    var onCron = UserDefaults.standard.object(forKey: "pushCron") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onCron, forKey: "pushCron")
            save()
        }
    }
    /// How often each automation may alert, where the person chose. Every other one follows AlertMode.standard.
    private(set) var jobs: [String: AlertMode] = PushModel.loadModes()

    private static func loadModes() -> [String: AlertMode] {
        if let d = UserDefaults.standard.dictionary(forKey: "pushJobModes") as? [String: String] {
            return d.compactMapValues(AlertMode.init(rawValue:))
        }
        // Before the choice existed, an automation could only be switched off.
        let old = UserDefaults.standard.dictionary(forKey: "pushJobs") as? [String: Bool] ?? [:]
        return old.compactMapValues { $0 ? nil : .never }
    }

    func mode(for job: CronJob) -> AlertMode { jobs[job.id] ?? .standard(for: job) }
    func setMode(_ m: AlertMode, for job: CronJob) { setMode(m, id: job.id) }
    func setMode(_ m: AlertMode, id: String) {
        jobs[id] = m
        UserDefaults.standard.set(jobs.mapValues(\.rawValue), forKey: "pushJobModes")
        save()
    }

    /// "Fewer alerts like this", from the alert itself.
    func fewer(job id: String) async {
        let now = jobs[id] ?? app.automations.jobs.first { $0.id == id }.map(AlertMode.standard) ?? .every
        setMode(now.fewer, id: id)
        await saving?.value
    }

    var minSeconds = UserDefaults.standard.integer(forKey: "pushMin") {
        didSet {
            UserDefaults.standard.set(minSeconds, forKey: "pushMin")
            save()
        }
    }
    var quiet = UserDefaults.standard.object(forKey: "pushQuiet") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(quiet, forKey: "pushQuiet")
            save()
        }
    }
    var quietFrom = UserDefaults.standard.object(forKey: "pushQuietFrom") as? Int ?? 22 {
        didSet {
            UserDefaults.standard.set(quietFrom, forKey: "pushQuietFrom")
            save()
        }
    }
    var quietTo = UserDefaults.standard.object(forKey: "pushQuietTo") as? Int ?? 7 {
        didSet {
            UserDefaults.standard.set(quietTo, forKey: "pushQuietTo")
            save()
        }
    }
    @ObservationIgnored unowned var app: AppModel!
    @ObservationIgnored private var saving: Task<Void, Never>?

    /// Random and unguessable: on a public ntfy server, knowing the topic is all it takes to read it.
    private(set) var topic: String = PushModel.newTopic()
    private static func newTopic() -> String {
        if let d = Secrets.load(.ntfyTopic), let t = String(data: d, encoding: .utf8) { return t }
        let t =
            "hermsight-" + (0..<24).map { _ in String("abcdefghjkmnpqrstuvwxyz23456789".randomElement()!) }.joined()
        Secrets.save(.ntfyTopic, Data(t.utf8))
        return t
    }

    /// Signing out: nothing here should be able to reach this phone again.
    func forget() {
        UIApplication.shared.unregisterForRemoteNotifications()
        deviceToken = nil
        relay = nil
        test = .idle
        testResult = nil
        ntfyEnabled = false
        jobs = [:]
        UserDefaults.standard.removeObject(forKey: "pushJobs")
        UserDefaults.standard.removeObject(forKey: "pushJobModes")
        Secrets.save(.ntfyTopic, nil)
        topic = Self.newTopic()
    }

    static func key() -> Data {
        if let k = Secrets.load(.alertKey), k.count == 32 { return k }
        let k = SealedAlert.newKey()
        Secrets.save(.alertKey, k)
        return k
    }

    func serverChanged() {
        refreshPermission()
        Task { await checkBridge() }
    }

    /// Keeps this iPhone's registration on the computer current, e.g. after a reinstall.
    func connected() {
        AlertCategories.register()  // after each sign-in too
        watchCardStarts()
        RunActivity.shared.watchStarted()
        save()
        Task { await registerRelay() }
        askQuietly()
        Task { await checkBridge() }
    }

    func refreshPermission() {
        Task {
            let s = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            permission =
                switch s {
                case .notDetermined: .notAsked
                case .denied: .denied
                case .provisional: .quiet
                default: .allowed
                }
            if permission == .allowed || permission == .quiet {
                registerRemote()
                save()
            }
        }
    }

    func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        AlertCategories.register()  // again once alerts are allowed, as iOS may not have taken them before
        refreshPermission()
    }

    /// On by default without interrupting anyone: alerts go quietly to Notification Center until the person says yes to more.
    private func askQuietly() {
        Task {
            let c = UNUserNotificationCenter.current()
            guard await c.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await c.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
            AlertCategories.register()
            refreshPermission()
        }
    }

    /// Which of Apple's two push services this install's token belongs to. That follows how the app was signed, not how
    /// it was built: a copy run from Xcode gets a development token whatever its configuration. App Store and TestFlight
    /// copies carry no profile and use the real service.
    private static let sandbox: Bool = {
        if let u = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let d = try? Data(contentsOf: u), let a = d.range(of: Data("<plist".utf8)),
            let b = d.range(of: Data("</plist>".utf8)),
            let p = try? PropertyListSerialization.propertyList(from: d[a.lowerBound..<b.upperBound], format: nil),
            let rights = (p as? [String: Any])?["Entitlements"] as? [String: Any],
            let service = rights["aps-environment"] as? String
        {
            return service == "development"
        }
        #if targetEnvironment(simulator)
            return true
        #else
            return false
        #endif
    }()

    /// Whether alerts can reach this iPhone with the app closed, and what is in the way when they can't.
    enum Reach: Equatable { case getting, ready, noPlugin, failed(String) }
    private(set) var reach = Reach.getting

    /// Does whatever is left before alerts arrive with the app closed: Apple's address for this iPhone, the relay's
    /// sealed copy of it, and the plugin on the computer. Each takes a moment after alerts are first allowed.
    func getReady() async {
        guard reach != .ready || !hasApplePush else { return }
        reach = .getting
        registerRemote()
        for _ in 0..<20 where deviceToken == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)) }
        guard deviceToken != nil else {
            reach = .failed(
                "Apple hasn’t given this iPhone an address for alerts yet. Hermsight keeps trying by itself.")
            return
        }
        await registerRelay()
        await checkBridge()
        reach =
            bridgeVersion == nil
            ? .noPlugin
            : hasApplePush ? .ready : .failed("Couldn’t reach the alert service. Hermsight keeps trying by itself.")
    }

    private func registerRelay() async {
        guard let url = AlertRelay.url, let t = deviceToken, app.server != nil,
            !(relay?.isFresh(relay: url, token: t) ?? false)
        else { return }
        for wait in [0, 2, 10] {
            try? await Task.sleep(for: .seconds(wait))
            guard let a = try? await RelayAddress.register(url, token: t, sandbox: Self.sandbox) else { continue }
            guard deviceToken == t, app.server != nil else { return }
            relay = a
            Secrets.save(.relay, try? JSONEncoder().encode(a))
            save()
            return
        }
    }

    /// Tells the computer where to send one Lock Screen card's updates, so the card stays true while the phone is
    /// locked: the card's own push address, sealed by the relay like the phone's, or the raw one when this
    /// computer sends with the person's own Apple key. The plugin removes the file when the card ends.
    /// Gives the computer a card's address, so it can change and end the card while the app isn't running. iOS may
    /// have started the app in the background only for this, with no screen and nothing set up: the saved sign-in is
    /// enough, and a weak signal gets a few more tries.
    func registerCard(activity: String, session: String, token: String, steps: Int) async {
        guard PairLink.plainID(activity), let api = app.api ?? Self.savedAPI() else { return }
        let hold = UIApplication.shared.beginBackgroundTask(withName: "card")
        defer { if hold != .invalid { UIApplication.shared.endBackgroundTask(hold) } }
        for wait in [0, 2, 6, 12] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if await sendCard(api, activity: activity, session: session, token: token, steps: steps) { return }
        }
        ActionLog.note(["from": "lock screen card", "step": "its address couldn’t reach the computer"])
    }

    /// The computer, reached with the saved sign-in, when the app hasn't been set up in this process.
    private static func savedAPI() -> HermesAPI? {
        guard let d = Secrets.load(.server), let p = try? JSONDecoder().decode(ServerProfile.self, from: d) else {
            return nil
        }
        return HermesAPI(base: p.url, store: KeychainTokenStore(p.id, base: p.url), timeout: 8)
    }

    private func sendCard(_ api: HermesAPI, activity: String, session: String, token: String, steps: Int) async -> Bool
    {
        var d: [String: JSONValue] = [
            "session": .string(session), "device": .string(fileID), "steps": .number(Double(steps)),
            "previews": .bool(UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true),
        ]
        if let url = AlertRelay.url, let a = try? await RelayAddress.register(url, token: token, sandbox: Self.sandbox)
        {
            d["relay"] = ["url": .string(url.absoluteString), "address": .string(a.address)]
        }
        if macHasApple {
            d["apns"] = [
                "token": .string(token), "environment": .string(Self.sandbox ? "sandbox" : "production"),
                "topic": .string((Bundle.main.bundleIdentifier ?? "") + ".push-type.liveactivity"),
            ]
        }
        guard d["relay"] != nil || d["apns"] != nil else { return false }
        do {
            try await api.makeDirectory("~/.hermes/hermsight/live")
            try await api.writeText(
                "~/.hermes/hermsight/live/\(activity).json",
                String(decoding: JSONValue.object(d).data(pretty: true), as: UTF8.self))
            return true
        } catch { return false }
    }

    private func registerRemote() {
        #if DEBUG
            // The Simulator can't get a real push token.
            if let t = ProcessInfo.processInfo.environment["HERMSIGHT_FAKE_TOKEN"] {
                deviceToken = t
                return
            }
        #endif
        #if !SIDELOAD
            UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// Builds that can't use Apple's push, or a computer that isn't set up for it.
    /// Native alerts work, through this person's own key or the relay.
    var hasApplePush: Bool { deviceToken != nil && (macHasApple || relay != nil) }
    func subscribe() {
        guard let u = URL(string: "ntfy://ntfy.sh/\(topic)") else { return }
        UIApplication.shared.open(u) { ok in if !ok { UIApplication.shared.open(SetupGuide.ntfyStore) } }
    }

    func checkBridge() async {
        guard let api = app.api, let t = try? await api.readText("~/.hermes/hermsight/bridge.json"),
            let v = try? JSONValue.parse(t)
        else {
            bridgeVersion = nil
            return
        }
        bridgeVersion = v["version"].string
        bridgeLastSeen = HermesDate.parse(v["seen_at"])
        macHasApple = v["apns"].bool ?? false
    }

    private var document: JSONValue {
        var d: [String: JSONValue] = [
            "device": .string(UIDevice.current.name),
            "kinds": [
                "done": .bool(onDone), "approval": .bool(onApproval), "failed": .bool(onFailure), "cron": .bool(onCron),
                "board": .bool(onBoard),
            ],
            "min_seconds": .number(Double(minSeconds)),
            "preview": .bool(UserDefaults.standard.object(forKey: Prefs.previews) as? Bool ?? true),
            "ntfy": [
                "enabled": .bool(ntfyEnabled), "server": "https://ntfy.sh", "topic": .string(topic),
                "contents": .bool(ntfyContents),
            ],
            "timezone": .string(TimeZone.current.identifier),
            // Which build this phone runs, so a problem can be matched to the code it ran.
            "app_version": .string(
                Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""),
            "app_build": .string(ActionNotes.build),
            "utc_offset": .number(Double(TimeZone.current.secondsFromGMT() / 60)),
        ]
        // Always said, so the computer never has to guess. "on": false keeps an older plugin from going quiet.
        d["quiet"] = ["on": .bool(quiet), "from": .number(Double(quietFrom)), "to": .number(Double(quietTo))]
        // "Never" is also what an older plugin understands as off.
        if !jobs.isEmpty { d["jobs"] = .object(jobs.mapValues { $0 == .never ? .bool(false) : .string($0.rawValue) }) }
        if deviceToken != nil { d["alert_key"] = .string(Self.key().base64EncodedString()) }
        if let r = relay, deviceToken == r.token {
            d["relay"] = ["url": .string(r.relay.absoluteString), "address": .string(r.address)]
        }
        // Only when Live Activities are on for the app: otherwise approvals come as full alerts.
        if let s = cardStart, ActivityAuthorizationInfo().areActivitiesEnabled {
            d["live_start"] = ["relay": ["url": .string(s.relay.absoluteString), "address": .string(s.address)]]
        }
        if let t = deviceToken {
            d["apns"] = [
                "token": .string(t), "environment": .string(Self.sandbox ? "sandbox" : "production"),
                "topic": .string(Bundle.main.bundleIdentifier ?? ""),
            ]
        }
        return .object(d)
    }

    var fileID: String { (UIDevice.current.identifierForVendor ?? UUID()).uuidString.lowercased() }

    func stopSaving() { saving?.cancel() }

    func save() {
        let before = saving
        before?.cancel()
        saving = Task {
            // One at a time: two writes on the way at once could land in the wrong order and leave the older one.
            await before?.value
            for wait in [0.5, 4, 15] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, app.server != nil, let api = app.api else { return }
                try? await api.makeDirectory("~/.hermes/hermsight")
                try? await api.makeDirectory("~/.hermes/hermsight/devices")
                guard !Task.isCancelled else { return }
                do {
                    try await api.writeText(
                        "~/.hermes/hermsight/devices/\(fileID).json",
                        String(decoding: document.data(pretty: true), as: UTF8.self)
                    )
                    return
                } catch {
                    if error.isCancellation { return }
                }
            }
        }
    }

    /// Sends one alert the whole way round and waits for it, so nobody has to say whether it worked.
    func sendTest() async {
        guard let api = app.api, test != .sending else { return }
        test = .sending
        testResult = "Sending…"
        let id = UUID().uuidString.lowercased()
        func fail(_ s: String) {
            test = .failed(s)
            testResult = s
        }
        do {
            try await api.makeDirectory("~/.hermes/hermsight")
            try await api.makeDirectory("~/.hermes/hermsight/devices")
            try await api.writeText(
                "~/.hermes/hermsight/devices/\(fileID).json",
                String(decoding: document.data(pretty: true), as: UTF8.self)
            )
            try await api.makeDirectory("~/.hermes/hermsight/requests")
            try await api.writeText(
                "~/.hermes/hermsight/requests/\(id).json", "{\"type\":\"test\",\"device\":\"\(fileID)\"}")
            var answer: JSONValue?
            for _ in 0..<20 where answer == nil {
                try await Task.sleep(for: .seconds(1))
                if let t = try await api.readText("~/.hermes/hermsight/requests/\(id).result") {
                    answer = try? JSONValue.parse(t)
                }
            }
            guard let answer else { return fail("Your computer didn’t answer. Run  hermes hermsight check  there.") }
            guard answer["ok"].bool == true else {
                return fail("Not delivered: \(answer["error"].string ?? "unknown error")")
            }
            guard answer["via"].string != "ntfy", let event = answer["event"].string else {
                test = .sent
                testResult = "Sent. It should pop up in a few seconds."
                return
            }
            for _ in 0..<30 {
                if AlertReceipts.load()[event] != nil {
                    test = .arrived
                    testResult = "It arrived. Alerts work."
                    Haptics.success()
                    return
                }
                try await Task.sleep(for: .seconds(1))
            }
            fail("Sent, but this iPhone hasn’t received it yet. Check that it’s online, then try again.")
        } catch {
            if error.isCancellation {
                test = .idle
                testResult = nil
            } else {
                fail(error.friendly)
            }
        }
    }
}

/// Where locked alerts go on their way to Apple. If you build your own copy, put your relay's address here, or nil to use ntfy or your own key.
nonisolated enum AlertRelay {
    private static let deployed = URL(string: "https://hermsight-relay.hermsight.workers.dev")
    static var url: URL? {
        #if DEBUG
            if let s = ProcessInfo.processInfo.environment["HERMSIGHT_RELAY"] { return URL(string: s) }
        #endif
        return deployed
    }
}
