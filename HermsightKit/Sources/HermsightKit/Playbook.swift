import Foundation

/// A task worth repeating. `{{blanks}}` are asked for each time; several steps run one after another in one chat.
public struct Playbook: Codable, Identifiable, Sendable, Hashable, Syncable {
    public var id: String, title: String, icon: String, accent: String, steps: [String], uses: Int, lastUsed: Date?,
        updatedAt: Date, deleted: Bool
    public init(
        id: String = UUID().uuidString.lowercased(), title: String, icon: String = "bolt.fill",
        accent: String = "indigo", steps: [String], updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.accent = accent
        self.steps = steps
        uses = 0
        lastUsed = nil
        self.updatedAt = updatedAt
        deleted = false
    }

    public var blanks: [String] { Self.blanks(in: steps) }
    public static func blanks(in steps: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for s in steps {
            for m in s.matches(of: /\{\{\s*([^{}]{1,60}?)\s*\}\}/) {
                let n = String(m.1)
                if seen.insert(n.lowercased()).inserted { out.append(n) }
            }
        }
        return out
    }

    public func filled(_ values: [String: String]) -> [String] {
        let v = Dictionary(values.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        return steps.map { s in
            s.replacing(/\{\{\s*([^{}]{1,60}?)\s*\}\}/) { m in v[String(m.1).lowercased()] ?? "" }.trimmingCharacters(
                in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty }
    }

    /// The blank a shared link or text fills in.
    public var sharedBlank: String? {
        blanks.first { ["link", "url", "text", "shared", "page", "item"].contains($0.lowercased()) }
            ?? (blanks.count == 1 ? blanks.first : nil)
    }

    public static let starters: [Playbook] = [
        .init(
            id: "starter-tailor", title: "Tailor my résumé", icon: "doc.text.fill", accent: "blue",
            steps: [
                "Read this job posting and list what it really asks for: {{link}}",
                "Compare that with my résumé and write a tailored version. Only use things that are true. Show me the changes.",
                "Write a short cover note to go with it. Don’t apply or send anything.",
            ]),
        .init(
            id: "starter-summarize", title: "Summarize this", icon: "text.magnifyingglass", accent: "purple",
            steps: ["Summarize this in five plain sentences, then list anything I should act on: {{link}}"]),
        .init(
            id: "starter-watch", title: "Watch this price", icon: "tag.fill", accent: "green",
            steps: [
                "Find today’s price for {{link}} and two cheaper alternatives. Add it to my price dashboard if I have one, or tell me how to set one up."
            ]),
        .init(
            id: "starter-prep", title: "Prepare for a meeting", icon: "person.2.fill", accent: "orange",
            steps: [
                "Research {{who}} and what they work on, using public sources.",
                "Give me a one-page brief for a meeting about {{topic}}: what matters to them, five good questions, and risks.",
            ]),
        .init(
            id: "starter-week", title: "Review my week", icon: "calendar", accent: "teal",
            steps: [
                "Look through this week’s chats, boards and automations. Tell me what got done, what is stuck, and the three most useful things for next week."
            ]),
        .init(
            id: "starter-debug", title: "Fix this error", icon: "wrench.and.screwdriver.fill", accent: "red",
            steps: [
                "Here is an error: {{error}}. Find the cause in my project before changing anything, and tell me what you found.",
                "Fix it with the smallest change that works, run the tests, and show me what you changed.",
            ]),
        .init(
            id: "starter-explain", title: "Explain it to me", icon: "lightbulb.fill", accent: "yellow",
            steps: [
                "Explain {{topic}} to someone smart who is new to it. Start with why it matters, then how it works, then one example. End with three questions that check I understood."
            ]),
        .init(
            id: "starter-reply", title: "Draft a reply", icon: "arrowshape.turn.up.left.fill", accent: "blue",
            steps: [
                "Read this message and draft a reply in my voice, short and friendly: {{text}}",
                "Give me a second version that is firmer. Don’t send anything.",
            ]),
        .init(
            id: "starter-compare", title: "Compare before I buy", icon: "cart.fill", accent: "green",
            steps: [
                "I want to buy {{item}} and can spend {{budget}}. Find the three best options, compare them in a table with prices and links, and tell me which one you would buy and why."
            ]),
        .init(
            id: "starter-trip", title: "Plan a trip", icon: "airplane", accent: "teal",
            steps: [
                "Plan {{days}} days in {{place}}: a day-by-day outline, where to stay, rough costs, and what to book first.",
                "Put it on a board I can check on the way. Don’t book anything.",
            ]),
        .init(
            id: "starter-tidy", title: "Tidy a folder", icon: "folder.fill", accent: "orange",
            steps: [
                "Look at {{folder}} and propose how to organize it: what to group, what to rename and what to archive. Show me the plan and wait for my OK.",
                "Carry out the plan. Move and rename only. Never delete.",
            ]),
        .init(
            id: "starter-company", title: "Look into a company", icon: "building.2.fill", accent: "indigo",
            steps: [
                "Research {{company}}: what they do, how they make money, recent news and who leads them. One page with sources. Point out anything that looks like a warning sign."
            ]),
        .init(
            id: "starter-plan", title: "Turn notes into a plan", icon: "checklist", accent: "purple",
            steps: [
                "Turn these notes into a plan with owners and dates where I gave them, and list what is unclear as questions for me: {{text}}"
            ]),
        .init(
            id: "starter-review", title: "Review my changes", icon: "chevron.left.forwardslash.chevron.right",
            accent: "gray",
            steps: [
                "Review the changes on the current branch of {{project}}. Look for bugs first, then anything confusing. Point at the lines. Don’t change anything."
            ]),
        .init(
            id: "starter-quiz", title: "Quiz me", icon: "graduationcap.fill", accent: "mint",
            steps: [
                "Quiz me on {{topic}}, one question at a time. Start easy and get harder. When I get one wrong, explain it before the next question."
            ]),
        .init(
            id: "starter-track", title: "Track this for me", icon: "square.grid.2x2.fill", accent: "pink",
            steps: [
                "Make a board that tracks {{what}}. Choose sensible columns, fill in what you can find now, and keep it up to date every day."
            ]),
    ]
}

/// A list in which an entry that can't be read is skipped instead of taking the whole list with it.
public struct Readable<T: Decodable>: Decodable {
    public let items: [T]
    private struct Skipped: Decodable {}

    public init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let x = try? c.decode(T.self) { out.append(x) } else { _ = try c.decode(Skipped.self) }
        }
        items = out
    }
}

extension Readable: Sendable where T: Sendable {}

extension KeyedDecodingContainer {
    fileprivate func readable<T: Decodable>(_ t: T.Type, _ key: Key) -> [T] {
        (try? decode(Readable<T>.self, forKey: key))?.items ?? []
    }
}

/// Anything kept in the shared settings file. The newest edit wins, and a deletion is an edit.
public protocol Syncable: Identifiable where ID == String {
    var updatedAt: Date { get set }
    var deleted: Bool { get set }
}

/// What the person calls a scheduled job, when the name it has on the computer was made for a program. The id is
/// that name, in small letters.
public struct JobName: Codable, Identifiable, Sendable, Hashable, Syncable {
    public var id: String, title: String, updatedAt: Date, deleted: Bool
    public init(job: String, title: String, updatedAt: Date = .now, deleted: Bool = false) {
        id = PlainName.key(job)
        self.title = title
        self.updatedAt = updatedAt
        self.deleted = deleted
    }
}

/// What survives reinstalling the app: kept in one file on the person's own computer.
public struct ProState: Codable, Sendable {
    public var rules: [WatchRule] = [], goals: [Goal] = [], playbooks: [Playbook] = [], ledger: [Momentum.Entry] = []
    public var names: [JobName] = []
    public init() {}
    private enum CodingKeys: String, CodingKey { case rules, goals, playbooks, ledger, names }

    /// The names in force, by the job's name on the computer.
    public var chosenNames: [String: String] {
        Dictionary(
            names.filter { !$0.deleted && !$0.title.isEmpty }.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }
        )
    }
    /// One unreadable entry, perhaps from a newer version, never costs the others.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        rules = c.readable(WatchRule.self, .rules)
        goals = c.readable(Goal.self, .goals)
        playbooks = c.readable(Playbook.self, .playbooks)
        ledger = c.readable(Momentum.Entry.self, .ledger)
        names = c.readable(JobName.self, .names)
    }

    public static func decode(_ text: String) -> ProState? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(ProState.self, from: Data(text.utf8))
    }

    public func encoded() -> String {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: e.encode(self), as: UTF8.self)) ?? "{}"
    }

    /// The file on the computer. Plugins before 1.6.4 watch only the alerts named in "active", so every one is named.
    public func forComputer() -> JSONValue? {
        guard var doc = try? JSONValue.parse(encoded()).object else { return nil }
        doc["active"] = .array(rules.filter { !$0.deleted }.map { .string($0.id) })
        return .object(doc)
    }

    public func merged(with o: ProState, now: Date = .now) -> ProState {
        func join<T: Syncable>(_ a: [T], _ b: [T]) -> [T] {
            var d = Dictionary(a.map { ($0.id, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
            var order = a.map(\.id)
            for x in b {
                if let y = d[x.id] {
                    if x.updatedAt > y.updatedAt { d[x.id] = x }
                } else {
                    d[x.id] = x
                    order.append(x.id)
                }
            }
            var seen = Set<String>()
            return order.filter { seen.insert($0).inserted }
                .compactMap { d[$0] }
                .filter { !$0.deleted || now.timeIntervalSince($0.updatedAt) < 90 * 86400 }
        }
        var s = ProState()
        s.rules = join(rules, o.rules)
        s.goals = join(goals, o.goals)
        s.playbooks = join(playbooks, o.playbooks)
        s.names = join(names, o.names)
        var ids = Set<String>()
        s.ledger = (ledger + o.ledger).filter { ids.insert($0.id).inserted }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        return s
    }
}
