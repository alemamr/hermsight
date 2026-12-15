import Foundation

/// Hermes's own plugins, connections and abilities, as its management pages list them.
public struct PluginRow: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, summary: String, version: String, source: String, enabled: Bool, canRemove: Bool,
        canUpdate: Bool, needsSignIn: Bool

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string, !n.isEmpty, v["user_hidden"].bool != true else { return nil }
        name = n
        summary = v["description"].string ?? ""
        version = v["version"].string ?? ""
        source = v["source"].string ?? ""
        enabled = v["runtime_status"].string == "enabled" || v["enabled"].bool == true
        canRemove = v["can_remove"].bool ?? false
        canUpdate = v["can_update_git"].bool ?? false
        needsSignIn = v["auth_required"].bool ?? false
    }
}

/// Something from Hermes's catalog that could be installed.
public struct PluginOffer: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, summary: String, repo: String, sha: String, maker: String, tier: String, category: String
    public var installed: Bool

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string, let r = v["repo"].string else { return nil }
        name = n
        repo = r
        sha = v["sha"].string ?? ""
        summary = v["description"].string ?? ""
        maker = v["maintainer"].string ?? ""
        tier = v["tier"].string ?? ""
        category = v["category"].string ?? ""
        installed = v["installed"].bool ?? false
    }
}

public struct ServerRow: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, detail: String, enabled: Bool, status: String, tools: Int

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string else { return nil }
        name = n
        detail = v["url"].string ?? v["command"].string ?? v["transport"].string ?? ""
        enabled = v["enabled"].bool ?? true
        status = v["status"].string ?? v["state"].string ?? ""
        tools = v["tool_count"].int ?? v["tools"].array?.count ?? 0
    }
}

public struct ToolsetRow: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, label: String, summary: String, enabled: Bool, configured: Bool, tools: [String]

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string else { return nil }
        name = n
        label = v["label"].string ?? n.replacingOccurrences(of: "_", with: " ").capitalized
        summary = v["description"].string ?? ""
        enabled = v["enabled"].bool ?? false
        configured = (v["configured"].bool ?? true) && (v["available"].bool ?? true)
        tools = (v["tools"].array ?? []).compactMap(\.string)
    }
}

public struct ChannelRow: Identifiable, Sendable, Hashable {
    public var id: String, name: String, summary: String, enabled: Bool, configured: Bool, state: String,
        problem: String, help: URL?, keys: [KeyField]

    public init?(_ v: JSONValue) {
        guard let i = v["id"].string else { return nil }
        id = i
        name = v["name"].string ?? i.capitalized
        summary = v["description"].string ?? ""
        enabled = v["enabled"].bool ?? false
        configured = v["configured"].bool ?? false
        state = v["state"].string ?? ""
        problem = v["error_message"].string ?? ""
        help = v["docs_url"].string.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        keys = (v["env_vars"].array ?? []).compactMap { e in
            guard let k = e["key"].string else { return nil }
            return KeyField(
                name: k, label: e["prompt"].string.flatMap { $0.isEmpty ? nil : $0 } ?? k,
                help: e["description"].string ?? "", required: e["required"].bool ?? false,
                secret: e["is_password"].bool ?? true, isSet: e["is_set"].bool ?? false,
                steps: e["help"].string ?? "",
                page: e["url"].string.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
                list: e["is_list"].bool ?? false, advanced: e["advanced"].bool ?? false)
        }
    }
}

/// A connection from Hermes's own list of reviewed ones.
public struct ServerOffer: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, summary: String, address: String, signsIn: Bool, installed: Bool, after: String
    public var keys: [KeyField]

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string, !n.isEmpty else { return nil }
        name = n
        summary = v["description"].string ?? ""
        let command = [v["command"].string ?? ""] + (v["args"].array ?? []).compactMap(\.string)
        address = v["url"].string ?? command.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        signsIn = v["auth_type"].string == "oauth"
        installed = v["installed"].bool ?? false
        after = v["post_install"].string ?? ""
        keys = (v["required_env"].array ?? []).compactMap { e in
            guard let n = e["name"].string else { return nil }
            return KeyField(
                name: n, label: e["prompt"].string ?? n, help: "", required: e["required"].bool ?? true,
                secret: e["secret"].bool ?? true, isSet: false)
        }
    }
}

/// A key or setting something needs before it works.
public struct KeyField: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String, label: String, help: String, required: Bool, secret: Bool, isSet: Bool
    /// How to get it, in Hermes's own words, and the page to get it from.
    public var steps = ""
    public var page: URL?
    /// A list of people, and something only a few will ever change.
    public var list = false
    public var advanced = false
}

/// The sign-in page of a connection, and how far it got.
public struct SignInFlow: Sendable, Hashable {
    public var id: String, status: String, page: URL?, problem: String

    public init?(_ v: JSONValue) {
        guard let i = v["flow_id"].string ?? v["id"].string else { return nil }
        id = i
        status = v["status"].string ?? ""
        page = v["authorization_url"].string.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        problem = v["error"].string ?? ""
    }
}

public struct SkillOffer: Identifiable, Sendable, Hashable {
    public var id: String { identifier }
    public var name: String, summary: String, identifier: String, trust: String, repo: String, installed: Bool

    public init?(_ v: JSONValue) {
        guard let n = v["name"].string, let i = v["identifier"].string else { return nil }
        name = n
        identifier = i
        summary = v["description"].string ?? ""
        trust = v["trust_level"].string ?? ""
        repo = v["repo"].string ?? ""
        installed = v["installed"].bool ?? false
    }
}

/// Something Hermes remembers about the person or their work.
public struct MemoryNote: Identifiable, Sendable, Hashable {
    public var id: String, text: String, aboutYou: Bool

    public init(id: String, text: String, aboutYou: Bool) {
        self.id = id
        self.text = text
        self.aboutYou = aboutYou
    }

    /// The graph lists the notes twice: as nodes with ids, and as cards with the whole text, in the same order.
    public static func all(_ v: JSONValue) -> [MemoryNote] {
        let nodes = (v["nodes"].array ?? []).filter { $0["kind"].string == "memory" }
        let cards = v["memory"].array ?? []
        guard nodes.count == cards.count else {
            return nodes.compactMap { n in n["id"].string.map { note($0, n["label"].string ?? "", n["memorySource"]) } }
        }
        return zip(nodes, cards).compactMap { n, c in
            n["id"].string.map { note($0, c["body"].string ?? n["label"].string ?? "", c["source"]) }
        }
    }
    private static func note(_ id: String, _ text: String, _ source: JSONValue) -> MemoryNote {
        MemoryNote(id: id, text: text, aboutYou: ["profile", "user"].contains(source.string ?? ""))
    }
}

/// Something long that runs on the computer, followed until it ends.
public struct LongAction: Sendable, Hashable {
    public var running: Bool, code: Int?, lines: [String]
    public init(_ v: JSONValue) {
        running = v["running"].bool ?? false
        code = v["exit_code"].int
        lines = (v["lines"].array ?? []).compactMap(\.string).map(WorkSubject.plain)
    }
}

/// A ready-made automation with a few blanks.
public struct Blueprint: Identifiable, Sendable, Hashable {
    public struct Field: Identifiable, Sendable, Hashable {
        public var id: String { name }
        public var name: String, label: String, kind: String, value: String, options: [String], optional: Bool,
            help: String
    }
    public var id: String, title: String, summary: String, category: String, schedule: String, fields: [Field]

    public init?(_ v: JSONValue) {
        guard let k = v["key"].string, let t = v["title"].string else { return nil }
        id = k
        title = t
        summary = v["description"].string ?? ""
        category = v["category"].string ?? ""
        schedule = v["scheduleHuman"].string ?? ""
        fields = (v["fields"].array ?? []).compactMap { f in
            guard let n = f["name"].string else { return nil }
            return Field(
                name: n, label: f["label"].string ?? n.capitalized, kind: f["type"].string ?? "text",
                value: f["default"].display, options: (f["options"].array ?? []).map(\.display),
                optional: f["optional"].bool ?? false, help: f["help"].string ?? "")
        }
    }
}

extension HermesAPI {
    /// Names become part of an address, and some contain a slash.
    nonisolated func segment(_ s: String) -> String { s.replacingOccurrences(of: "..", with: "") }

    public func plugins() async throws -> [PluginRow] {
        let v = try await call("GET", "/api/dashboard/plugins/hub", timeout: 40)
        return (v["plugins"].array ?? []).compactMap(PluginRow.init)
    }
    public func pluginCatalog() async throws -> [PluginOffer] {
        let v = try await call("GET", "/api/dashboard/plugins/catalog", timeout: 40)
        return (v["entries"].array ?? []).compactMap(PluginOffer.init)
    }
    public func setPlugin(_ name: String, on: Bool) async throws {
        try await call(
            "POST", "/api/dashboard/agent-plugins/\(segment(name))/\(on ? "enable" : "disable")", body: [:], timeout: 60
        )
    }
    public func removePlugin(_ name: String) async throws {
        try await call("DELETE", "/api/dashboard/agent-plugins/\(segment(name))", timeout: 60)
    }
    public func updatePlugin(_ name: String) async throws {
        try await call("POST", "/api/dashboard/agent-plugins/\(segment(name))/update", body: [:], timeout: 120)
    }
    public func installPlugin(_ identifier: String, enable: Bool) async throws -> JSONValue {
        try await call(
            "POST", "/api/dashboard/agent-plugins/install",
            body: ["identifier": .string(identifier), "enable": .bool(enable)], timeout: 180)
    }

    public func servers() async throws -> [ServerRow] {
        let v = try await call("GET", "/api/mcp/servers")
        return (v["servers"].array ?? []).compactMap(ServerRow.init)
    }
    public func setServer(_ name: String, on: Bool) async throws {
        try await call("PUT", "/api/mcp/servers/\(segment(name))/enabled", body: ["enabled": .bool(on)])
    }
    public func testServer(_ name: String) async throws -> JSONValue {
        try await call("POST", "/api/mcp/servers/\(segment(name))/test", body: [:], timeout: 60)
    }
    public func removeServer(_ name: String) async throws {
        try await call("DELETE", "/api/mcp/servers/\(segment(name))")
    }

    public func toolsets() async throws -> [ToolsetRow] {
        (try await call("GET", "/api/tools/toolsets").array ?? []).compactMap(ToolsetRow.init)
    }
    public func setToolset(_ name: String, on: Bool) async throws {
        try await call("PUT", "/api/tools/toolsets/\(segment(name))", body: ["enabled": .bool(on)])
    }

    public func channels() async throws -> [ChannelRow] {
        let v = try await call("GET", "/api/messaging/platforms")
        return (v["platforms"].array ?? []).compactMap(ChannelRow.init)
    }

    public func blueprints() async throws -> [Blueprint] {
        let v = try await call("GET", "/api/cron/blueprints")
        return (v["blueprints"].array ?? []).compactMap(Blueprint.init)
    }
    public func start(_ b: Blueprint, values: [String: String]) async throws {
        try await call(
            "POST", "/api/cron/blueprints/instantiate",
            body: ["blueprint": .string(b.id), "values": .object(values.mapValues(JSONValue.string))], timeout: 60)
    }

    /// What was said, as the speech recognition set up in Hermes hears it.
    public func transcribe(_ audio: Data, mime: String) async throws -> String {
        let v = try await call(
            "POST", "/api/audio/transcribe",
            body: [
                "data_url": .string("data:\(mime);base64,\(audio.base64EncodedString())"), "mime_type": .string(mime),
            ], timeout: 120)
        return v["transcript"].string ?? ""
    }
    /// The same the other way: Hermes's own voice.
    public func speech(_ text: String) async throws -> Data? {
        let v = try await call(
            "POST", "/api/audio/speak", body: ["text": .string(String(text.prefix(5000)))], timeout: 120)
        guard let s = v["data_url"].string, let i = s.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(s[s.index(after: i)...]))
    }
    public func restartHermes() async throws { try await call("POST", "/api/gateway/restart", body: [:], timeout: 60) }
    public func updateCheck() async throws -> JSONValue {
        try await call("GET", "/api/hermes/update/check", query: ["force": "true"], timeout: 60)
    }

    public func serverCatalog() async throws -> [ServerOffer] {
        (try await call("GET", "/api/mcp/catalog", timeout: 40)["entries"].array ?? []).compactMap(ServerOffer.init)
    }
    public func install(_ o: ServerOffer, keys: [String: String]) async throws -> JSONValue {
        try await call(
            "POST", "/api/mcp/catalog/install",
            body: ["name": .string(o.name), "env": .object(keys.mapValues(JSONValue.string)), "enable": true],
            timeout: 120)
    }
    public func addServer(name: String, url: String, signIn: Bool, token: String) async throws {
        var b: [String: JSONValue] = ["name": .string(name), "url": .string(url)]
        if signIn {
            b["auth"] = "oauth"
        } else if !token.isEmpty {
            b["auth"] = "header"
            b["bearer_token"] = .string(token)
        }
        try await call("POST", "/api/mcp/servers", body: .object(b), timeout: 60)
    }
    public func signIn(server: String) async throws -> SignInFlow? {
        SignInFlow(try await call("POST", "/api/mcp/servers/\(segment(server))/auth", body: [:], timeout: 60))
    }
    public func signIn(flow: String) async throws -> SignInFlow? {
        SignInFlow(try await call("GET", "/api/mcp/oauth/flows/\(segment(flow))"))
    }
    public func cancelSignIn(_ flow: String) async throws {
        try await call("DELETE", "/api/mcp/oauth/flows/\(segment(flow))")
    }

    public func setChannel(_ id: String, on: Bool? = nil, keys: [String: String] = [:]) async throws {
        var b: [String: JSONValue] = ["env": .object(keys.mapValues(JSONValue.string))]
        if let on { b["enabled"] = .bool(on) }
        try await call("PUT", "/api/messaging/platforms/\(segment(id))", body: .object(b), timeout: 60)
    }
    public func testChannel(_ id: String) async throws -> (ok: Bool, message: String) {
        let v = try await call("POST", "/api/messaging/platforms/\(segment(id))/test", body: [:], timeout: 60)
        return (v["ok"].bool ?? false, v["message"].string ?? "")
    }

    public func findSkills(_ q: String) async throws -> [SkillOffer] {
        let v =
            q.isEmpty
            ? try await call("GET", "/api/skills/hub/official", timeout: 60)
            : try await call("GET", "/api/skills/hub/search", query: ["q": q], timeout: 60)
        return (v["skills"].array ?? v["results"].array ?? []).compactMap(SkillOffer.init)
    }
    /// The name of the action to follow.
    public func installSkill(_ identifier: String) async throws -> String? {
        try await call("POST", "/api/skills/hub/install", body: ["identifier": .string(identifier)], timeout: 60)[
            "name"
        ].string
    }
    public func removeSkill(_ name: String) async throws -> String? {
        try await call("POST", "/api/skills/hub/uninstall", body: ["name": .string(name)], timeout: 60)["name"].string
    }

    public func memories() async throws -> [MemoryNote] {
        MemoryNote.all(try await call("GET", "/api/learning/graph", timeout: 60))
    }
    /// Notes are numbered by place, so a note is checked to be the same one before it is changed.
    private func confirm(_ m: MemoryNote) async throws {
        let now = try await call("GET", "/api/learning/node", query: ["id": m.id])["content"].string ?? ""
        let a = now.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard a == b || (b.count > 80 && a.hasPrefix(b)) else {
            throw HermesError.http(
                409, "Hermes changed its notes meanwhile. Pull down to see them as they are now.")
        }
    }
    public func forget(_ m: MemoryNote) async throws {
        try await confirm(m)
        try await call("DELETE", "/api/learning/node", body: ["id": .string(m.id)])
    }
    public func rewrite(_ m: MemoryNote, _ text: String) async throws {
        try await confirm(m)
        try await call("PUT", "/api/learning/node", body: ["id": .string(m.id), "content": .string(text)])
    }
    public func memory(_ id: String) async throws -> String {
        try await call("GET", "/api/learning/node", query: ["id": id])["content"].string ?? ""
    }

    public func profileNames() async throws -> [String] {
        (try await call("GET", "/api/profiles")["profiles"].array ?? []).compactMap { $0["name"].string }
    }
    public func currentProfile() async throws -> String {
        try await call("GET", "/api/profiles/active")["current"].string ?? "default"
    }
    public func personality(_ profile: String) async throws -> String {
        try await call("GET", "/api/profiles/\(segment(profile))/soul")["content"].string ?? ""
    }
    public func setPersonality(_ profile: String, _ text: String) async throws {
        try await call("PUT", "/api/profiles/\(segment(profile))/soul", body: ["content": .string(text)])
    }

    /// Each of these starts on the computer and is followed by name.
    public func checkUp() async throws -> String? {
        try await call("POST", "/api/ops/doctor", body: [:], timeout: 60)["name"].string
    }
    public func update() async throws -> JSONValue {
        try await call("POST", "/api/hermes/update", body: [:], timeout: 60)
    }
    public func action(_ name: String) async throws -> LongAction {
        LongAction(try await call("GET", "/api/actions/\(segment(name))/status", query: ["lines": "120"]))
    }
}
