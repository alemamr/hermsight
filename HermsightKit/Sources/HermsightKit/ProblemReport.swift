import Foundation

/// A report the person reads in full before it goes anywhere. The app itself never sends one: it hands the text to
/// Mail, GitHub or the clipboard, and the person sends it from there.
public struct ProblemReport: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case bug, reply, idea

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .bug: "Something’s wrong"
            case .reply: "A reply from Hermes"
            case .idea: "An idea"
            }
        }
        public var question: String {
            switch self {
            case .bug: "What happened, and what did you expect?"
            case .reply: "What’s wrong with the reply?"
            case .idea: "What would you like Hermsight to do?"
            }
        }
    }

    /// What helps to find a bug and says nothing about the person: no names, addresses, chats or boards.
    public struct Details: Sendable, Equatable {
        public var app: String, system: String, device: String, hermes: String, connection: String, alerts: String

        public init(app: String, system: String, device: String, hermes: String, connection: String, alerts: String) {
            self.app = app
            self.system = system
            self.device = device
            self.hermes = hermes
            self.connection = connection
            self.alerts = alerts
        }

        public var lines: [(name: String, value: String)] {
            [
                ("Hermsight", app), ("iOS", system), ("Device", device), ("Hermes", hermes),
                ("Connection", connection),
                ("Alerts", alerts),
            ].filter { !$0.1.isEmpty }
        }
    }

    public var kind: Kind, text: String, quote: String?, details: Details?

    public init(kind: Kind, text: String = "", quote: String? = nil, details: Details? = nil) {
        self.kind = kind
        self.text = text
        self.quote = quote
        self.details = details
    }

    public var isReady: Bool { text.contains { !$0.isWhitespace } }

    public var subject: String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let short = first.trimmingCharacters(in: .whitespaces).prefix(70)
        return short.isEmpty ? kind.title : "\(kind.title): \(short)"
    }

    public var body: String {
        var parts = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let quote, !quote.isEmpty {
            parts.append(
                quote.prefix(2000).split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }
                    .joined(separator: "\n"))
        }
        if let details, !details.lines.isEmpty {
            parts.append(details.lines.map { "\($0.name): \($0.value)" }.joined(separator: "\n"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public func email(to address: String) -> URL? {
        guard address.contains("@") else { return nil }
        return Self.url("mailto:\(address)", ["subject": subject, "body": body], limit: 12_000)
    }

    public func issue(on repository: String) -> URL? {
        guard !repository.isEmpty else { return nil }
        return Self.url(
            "https://github.com/\(repository)/issues/new", ["title": subject, "body": body], limit: 6_000)
    }

    /// Web servers refuse very long addresses, so a long report is cut rather than lost.
    private static func url(_ base: String, _ fields: KeyValuePairs<String, String>, limit: Int) -> URL? {
        var left = limit
        let query = fields.map { name, value in
            let encoded = encode(value, limit: left)
            left -= encoded.count
            return "\(name)=\(encoded)"
        }
        return URL(string: base + "?" + query.joined(separator: "&"))
    }

    private static func encode(_ s: String, limit: Int) -> String {
        var out = ""
        for c in s {
            let e = String(c).addingPercentEncoding(withAllowedCharacters: .alphanumerics.intersection(.ascii)) ?? ""
            if out.count + e.count > limit { break }
            out += e
        }
        return out
    }
}

extension CharacterSet {
    fileprivate static let ascii = CharacterSet(charactersIn: UnicodeScalar(0)...UnicodeScalar(127))
}
