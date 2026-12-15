import Foundation

/// An app Hermes can connect to with one tap. The phone only hands the address to Hermes; it never opens it.
/// Every address here answered as an MCP server when it was added to this list, and the ones that sign in
/// let any client register itself, which is what Hermes needs.
public struct ConnectableApp: Identifiable, Sendable, Hashable {
    public enum Access: Sendable, Hashable {
        /// Works straight away.
        case open
        /// Signs in on the app's own website.
        case signIn
        /// Needs a key the person makes on the app's website.
        case key(steps: [String], page: String)
    }

    /// The name Hermes files it under: lowercase letters, digits and hyphens.
    public var id: String
    public var title: String, summary: String, address: String, access: Access

    public static let all: [ConnectableApp] = [
        .init(
            id: "github", title: "GitHub", summary: "Read and manage repositories, issues and pull requests.",
            address: "https://api.githubcopilot.com/mcp/",
            access: .key(
                steps: [
                    "Open GitHub’s token page and sign in.",
                    "Name the token Hermes and pick the repositories it may see.",
                    "Under Permissions, allow what you want Hermes to do. Read access to Contents, Issues and Pull requests is a safe start.",
                    "Press Generate token, copy it and paste it here.",
                ], page: "https://github.com/settings/personal-access-tokens/new")),
        .init(
            id: "notion", title: "Notion", summary: "Search, read and write your pages and databases.",
            address: "https://mcp.notion.com/mcp", access: .signIn),
        .init(
            id: "linear", title: "Linear", summary: "Find, create and update issues and projects.",
            address: "https://mcp.linear.app/mcp", access: .signIn),
        .init(
            id: "todoist", title: "Todoist", summary: "Add tasks, check what is due and tick things off.",
            address: "https://ai.todoist.net/mcp", access: .signIn),
        .init(
            id: "atlassian", title: "Jira and Confluence", summary: "Work with Jira issues and Confluence pages.",
            address: "https://mcp.atlassian.com/v1/mcp", access: .signIn),
        .init(
            id: "airtable", title: "Airtable", summary: "Read and edit the records in your bases.",
            address: "https://mcp.airtable.com/mcp", access: .signIn),
        .init(
            id: "clickup", title: "ClickUp", summary: "Manage tasks, lists and docs.",
            address: "https://mcp.clickup.com/mcp", access: .signIn),
        .init(
            id: "monday", title: "monday.com", summary: "Read and update boards and items.",
            address: "https://mcp.monday.com/mcp", access: .signIn),
        .init(
            id: "figma", title: "Figma", summary: "Read designs so Hermes can build what they show.",
            address: "https://mcp.figma.com/mcp", access: .signIn),
        .init(
            id: "canva", title: "Canva", summary: "Find, create and edit designs.",
            address: "https://mcp.canva.com/mcp", access: .signIn),
        .init(
            id: "granola", title: "Granola", summary: "Search your meeting notes.",
            address: "https://mcp.granola.ai/mcp", access: .signIn),
        .init(
            id: "stripe", title: "Stripe", summary: "Look up customers, payments and subscriptions.",
            address: "https://mcp.stripe.com", access: .signIn),
        .init(
            id: "paypal", title: "PayPal", summary: "Check transactions and create invoices.",
            address: "https://mcp.paypal.com/mcp", access: .signIn),
        .init(
            id: "square", title: "Square", summary: "Look at sales, orders and customers.",
            address: "https://mcp.squareup.com/sse", access: .signIn),
        .init(
            id: "vercel", title: "Vercel", summary: "Check deployments and read their logs.",
            address: "https://mcp.vercel.com", access: .signIn),
        .init(
            id: "supabase", title: "Supabase", summary: "Query and manage your databases.",
            address: "https://mcp.supabase.com/mcp", access: .signIn),
        .init(
            id: "neon", title: "Neon", summary: "Run queries and manage Postgres databases.",
            address: "https://mcp.neon.tech/mcp", access: .signIn),
        .init(
            id: "webflow", title: "Webflow", summary: "Edit sites and their content.",
            address: "https://mcp.webflow.com/mcp", access: .signIn),
        .init(
            id: "intercom", title: "Intercom", summary: "Search conversations and contacts.",
            address: "https://mcp.intercom.com/mcp", access: .signIn),
        .init(
            id: "context7", title: "Context7", summary: "Current documentation for thousands of code libraries.",
            address: "https://mcp.context7.com/mcp", access: .open),
        .init(
            id: "deepwiki", title: "DeepWiki", summary: "Ask questions about any public GitHub repository.",
            address: "https://mcp.deepwiki.com/mcp", access: .open),
        .init(
            id: "microsoft-learn", title: "Microsoft Learn", summary: "Search Microsoft’s official documentation.",
            address: "https://learn.microsoft.com/api/mcp", access: .open),
        .init(
            id: "aws-knowledge", title: "AWS Knowledge", summary: "Search Amazon Web Services documentation.",
            address: "https://knowledge-mcp.global.api.aws", access: .open),
        .init(
            id: "cloudflare-docs", title: "Cloudflare Docs", summary: "Search Cloudflare’s documentation.",
            address: "https://docs.mcp.cloudflare.com/mcp", access: .open),
        .init(
            id: "hugging-face", title: "Hugging Face", summary: "Search models, datasets and papers.",
            address: "https://huggingface.co/mcp", access: .open),
        .init(
            id: "exa", title: "Exa", summary: "Web search made for agents.",
            address: "https://mcp.exa.ai/mcp", access: .open),
    ]

    /// The apps not connected yet, judged by name and by where they live.
    public static func missing(from servers: [ServerRow]) -> [ConnectableApp] {
        let names = Set(servers.map { $0.name.lowercased() })
        let hosts = Set(servers.compactMap { URL(string: $0.detail)?.host()?.lowercased() })
        return all.filter { a in
            !names.contains(a.id) && !(URL(string: a.address)?.host().map { hosts.contains($0.lowercased()) } ?? false)
        }
    }
}

/// How to explain one channel to someone who has never set one up.
public struct ChannelGuide: Sendable, Hashable {
    public var what: String, symbol: String, accent: String
    /// What to do on the other service before there is anything to paste.
    public var before: [String]
    /// Can't be finished from a phone.
    public var onComputer = false

    public static func of(_ id: String, summary: String) -> ChannelGuide {
        known[id]
            ?? ChannelGuide(what: summary, symbol: "bubble.left.and.bubble.right.fill", accent: "blue", before: [])
    }

    static let known: [String: ChannelGuide] = [
        "telegram": .init(
            what: "Chat with Hermes in Telegram, like texting a friend.", symbol: "paperplane.fill", accent: "blue",
            before: [
                "Open Telegram and message @BotFather.",
                "Send /newbot and answer its two questions: a name, then a username ending in bot.",
                "BotFather replies with a token. Copy it and paste it below.",
            ]),
        "discord": .init(
            what: "Talk to Hermes in a Discord server or a direct message.", symbol: "gamecontroller.fill",
            accent: "indigo",
            before: [
                "Open the Discord Developer Portal and press New Application.",
                "Open Bot in the left menu, press Reset Token and copy the token.",
                "On the same page, turn on Message Content Intent.",
                "Open OAuth2, then URL Generator. Tick bot, open the link at the bottom and add the bot to your server.",
            ]),
        "slack": .init(
            what: "Mention Hermes in Slack or message it directly.", symbol: "number", accent: "purple",
            before: [
                "Open api.slack.com/apps and create an app from scratch in your workspace.",
                "Turn on Socket Mode. Slack offers to create an app-level token: that is the one starting with xapp-.",
                "Under OAuth & Permissions, add the bot scopes (the list is under Show the details in step 1), install the app to your workspace and copy the token starting with xoxb-.",
                "In Slack, open your own profile, tap the three dots and choose Copy member ID.",
            ]),
        "whatsapp": .init(
            what: "Message Hermes from WhatsApp.", symbol: "phone.bubble.fill", accent: "green",
            before: [
                "WhatsApp links a new device by scanning a code with this phone, so the code has to be on another screen.",
                "On your computer, open Hermes, go to Channels and choose WhatsApp.",
                "On this iPhone, open WhatsApp, then Settings, then Linked Devices, and scan the code.",
            ], onComputer: true),
        "signal": .init(what: "Message Hermes from Signal.", symbol: "lock.fill", accent: "blue", before: []),
        "bluebubbles": .init(
            what: "Text Hermes from iMessage, through a Mac that runs BlueBubbles.", symbol: "message.fill",
            accent: "green",
            before: [
                "Install BlueBubbles Server on a Mac that is signed in to iMessage.",
                "In BlueBubbles Server, open Settings, then API, and copy the server address and password.",
            ]),
        "email": .init(
            what: "Write to Hermes by email and get the answer in your inbox.", symbol: "envelope.fill",
            accent: "blue",
            before: [
                "Give Hermes a mailbox of its own instead of yours, so it only sees mail meant for it.",
                "Most providers want an app password here, not the one you sign in with.",
            ]),
        "sms": .init(what: "Text Hermes from any phone.", symbol: "message.fill", accent: "green", before: []),
        "matrix": .init(
            what: "Talk to Hermes in a Matrix room.", symbol: "square.grid.3x3.fill", accent: "teal",
            before: [
                "Create a separate Matrix account for Hermes on your homeserver.",
                "Sign in to it in Element, open Settings, then Help & About, and copy the access token at the bottom.",
            ]),
        "mattermost": .init(
            what: "Talk to Hermes in Mattermost.", symbol: "bubble.left.and.bubble.right.fill", accent: "blue",
            before: []),
        "google_chat": .init(
            what: "Talk to Hermes in Google Chat.", symbol: "bubble.left.and.text.bubble.right.fill",
            accent: "green", before: []),
        "ntfy": .init(
            what: "Hermes sends you notices through the ntfy app.", symbol: "bell.fill", accent: "orange",
            before: []),
        "irc": .init(what: "Talk to Hermes in an IRC channel.", symbol: "number", accent: "gray", before: []),
        "homeassistant": .init(
            what: "Let Hermes hear from your smart home.", symbol: "house.fill", accent: "orange", before: []),
        "webhook": .init(
            what: "Let other services wake Hermes when something happens.", symbol: "arrow.triangle.branch",
            accent: "gray", before: []),
        "api_server": .init(
            what: "Let other apps on your network use Hermes as their model.", symbol: "server.rack",
            accent: "gray", before: []),
    ]
}

extension ChannelRow {
    /// What has to be filled in, in Hermes's order.
    public var needed: [KeyField] { keys.filter(\.required) }
    /// Who may talk to Hermes there.
    public var people: [KeyField] { keys.filter { !$0.required && $0.list } }
    /// Everything most people never touch.
    public var extras: [KeyField] { keys.filter { !$0.required && !$0.list } }
}

extension Wording {
    /// "NTFY_TOPIC" on the ntfy channel as "Topic"; anything already written for people is left alone.
    public static func field(_ label: String, channel: String) -> String {
        guard label == label.uppercased(), label.contains("_") || label.allSatisfy({ $0.isLetter || $0.isNumber })
        else {
            return label
        }
        var words = label.split(separator: "_").map { $0.lowercased() }
        let own = channel.lowercased().replacingOccurrences(of: "_", with: "")
        if words.count > 1, let first = words.first, first == own || own.hasPrefix(first) { words.removeFirst() }
        let short = ["url": "address", "id": "ID", "api": "API", "dm": "direct message"]
        words = words.map { short[$0] ?? $0 }
        guard let first = words.first else { return label }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst()).joined(separator: " ")
    }
}

/// Telegram's own quick setup, as Hermes runs it.
public struct TelegramPairing: Sendable, Hashable, Identifiable {
    public var id: String, link: URL

    public init?(_ v: JSONValue) {
        guard let i = v["pairing_id"].string, let l = v["deep_link"].string.flatMap(URL.init(string:)),
            ["https", "tg"].contains(l.scheme ?? "")
        else { return nil }
        id = i
        link = l
    }
}

extension HermesAPI {
    public func startTelegram() async throws -> TelegramPairing? {
        TelegramPairing(
            try await call(
                "POST", "/api/messaging/telegram/onboarding/start", body: ["bot_name": "Hermes Agent"], timeout: 40))
    }
    /// Nil while the person hasn't pressed Start in Telegram yet.
    public func telegramReady(_ id: String) async throws -> (bot: String, owner: String?)? {
        let v = try await call("GET", "/api/messaging/telegram/onboarding/\(segment(id))", timeout: 40)
        guard v["status"].string == "ready" else { return nil }
        return (v["bot_username"].string ?? "", v["owner_user_id"].string)
    }
    public func finishTelegram(_ id: String, owner: String) async throws {
        try await call(
            "POST", "/api/messaging/telegram/onboarding/\(segment(id))/apply",
            body: ["allowed_user_ids": [.string(owner)]], timeout: 90)
    }
    public func cancelTelegram(_ id: String) async throws {
        try await call("DELETE", "/api/messaging/telegram/onboarding/\(segment(id))")
    }
}
