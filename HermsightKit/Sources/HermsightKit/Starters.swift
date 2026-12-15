import Foundation

/// An automation that is ready to use once its blanks are filled in. Each one says when it stays silent, so it
/// only speaks up when there is something to say.
public struct ReadyAutomation: Identifiable, Sendable, Hashable {
    public var id: String, title: String, summary: String, icon: String, accent: String
    /// As Hermes takes it, and the same in words.
    public var schedule: String, when: String
    public var prompt: String

    public var blanks: [String] { Playbook.blanks(in: [prompt]) }

    /// The prompt with every blank filled in.
    public func filled(_ values: [String: String]) -> String {
        blanks.reduce(prompt) { text, blank in
            text.replacingOccurrences(of: "{{\(blank)}}", with: values[blank] ?? "")
        }
    }

    /// Something to show in an empty blank, so nobody has to guess what goes there.
    public static func example(for blank: String) -> String {
        [
            "item": "Sony WH-1000XM5 headphones", "price": "$250", "page": "The web address to watch",
            "what to look for": "the price, the dates, a word", "appointment or item": "passport appointment",
            "role": "product manager", "place": "remote, or Chicago", "topic": "local AI models",
            "project": "ollama on GitHub", "folder": "~/code/my-app",
            "folder with statements": "~/Documents/Statements",
        ][blank] ?? ""
    }

    public static let all: [ReadyAutomation] = [
        .init(
            id: "ready-rundown", title: "The morning rundown", summary: "What changed overnight and what is due today.",
            icon: "sun.horizon.fill", accent: "orange", schedule: "0 7 * * *", when: "Every day at 7:00",
            prompt:
                "Give me a morning rundown in under ten lines: what changed on my boards since yesterday, what is due today, and anything that failed overnight. If nothing changed, say so in one line."
        ),
        .init(
            id: "ready-price", title: "Tell me when it gets cheaper",
            summary: "Watches one thing and speaks up only when the price is right.",
            icon: "tag.fill", accent: "green", schedule: "every 6h", when: "Every 6 hours",
            prompt:
                "Check the price of {{item}}. Alert me only if it is at or below {{price}}, or back in stock after being sold out. Otherwise stay silent. Keep the lowest price you have seen in your notes."
        ),
        .init(
            id: "ready-page", title: "Watch a page for changes",
            summary: "Tells you exactly what changed on a web page, and nothing when it didn’t.",
            icon: "eye.fill", accent: "blue", schedule: "every 3h", when: "Every 3 hours",
            prompt:
                "Open {{page}} and compare it with what you saw last time. If {{what to look for}} changed, tell me exactly what is different in two lines. If nothing changed, stay silent."
        ),
        .init(
            id: "ready-slot", title: "Catch an open slot",
            summary: "For appointments, tickets and anything that sells out.",
            icon: "calendar.badge.clock", accent: "red", schedule: "every 1h", when: "Every hour",
            prompt:
                "Check {{page}} for an available {{appointment or item}}. Alert me the moment one appears, with the link. Stay silent while there is none."
        ),
        .init(
            id: "ready-jobs", title: "New jobs that fit me",
            summary: "Fresh postings each weekday, added to your job board with a reason.",
            icon: "briefcase.fill", accent: "indigo", schedule: "0 8 * * 1-5", when: "Weekdays at 8:00",
            prompt:
                "Search for new {{role}} jobs in {{place}} posted in the last day. Skip ones I have already seen. Add good matches to my Job search board with a one-line reason each, and tell me the best one."
        ),
        .init(
            id: "ready-news", title: "Only the news that matters",
            summary: "At most five items on one topic, and silence on a slow day.",
            icon: "newspaper.fill", accent: "purple", schedule: "0 7 * * *", when: "Every day at 7:00",
            prompt:
                "Find what is new about {{topic}} since yesterday from at least three sources. Give me at most five items, one line each with a link. Skip anything you told me before. If nothing is new, say nothing."
        ),
        .init(
            id: "ready-release", title: "A new version is out",
            summary: "Says what changed in a release and whether updating looks safe.",
            icon: "shippingbox.fill", accent: "teal", schedule: "every 12h", when: "Twice a day",
            prompt:
                "Check whether {{project}} has a new release. If it does, tell me the version, the three changes most likely to affect me, and whether updating looks safe. Otherwise stay silent."
        ),
        .init(
            id: "ready-repo", title: "Morning repo check",
            summary: "Pull requests waiting on you and anything red on the main branch.",
            icon: "chevron.left.forwardslash.chevron.right", accent: "gray", schedule: "0 8 * * 1-5",
            when: "Weekdays at 8:00",
            prompt:
                "For the project in {{folder}}: list pull requests waiting on me, failing checks on the main branch, and issues opened since yesterday. Keep it to what needs me."
        ),
        .init(
            id: "ready-tidy", title: "Friday folder tidy",
            summary: "Sorts old downloads into folders. It never deletes.",
            icon: "folder.fill", accent: "yellow", schedule: "0 17 * * 5", when: "Fridays at 17:00",
            prompt:
                "Look at my Downloads folder. Sort files older than a week into folders by type, list anything over 500 MB, and tell me what you moved. Never delete anything."
        ),
        .init(
            id: "ready-week", title: "Friday review",
            summary: "What got finished, what is stuck, and three things for next week.",
            icon: "checkmark.seal.fill", accent: "mint", schedule: "0 16 * * 5", when: "Fridays at 16:00",
            prompt:
                "Review this week’s chats, boards and automations. Tell me what got finished, what is stuck and why, and the three most useful things to do next week."
        ),
        .init(
            id: "ready-disk", title: "Before the disk fills up",
            summary: "A warning with the five biggest folders, only when space runs low.",
            icon: "internaldrive.fill", accent: "pink", schedule: "0 9 * * *", when: "Every day at 9:00",
            prompt:
                "Check free space on my main disk. If less than 15 percent is free, tell me the five largest folders I could clear. Otherwise stay silent."
        ),
        .init(
            id: "ready-subs", title: "What I’m paying for",
            summary: "Every recurring charge from last month, with new ones and price rises called out.",
            icon: "creditcard.fill", accent: "green", schedule: "0 9 1 * *", when: "The 1st of each month",
            prompt:
                "Go through {{folder with statements}} and list every recurring charge from last month, with the amount and when it renews. Point out new ones, price increases, and anything I may have forgotten."
        ),
    ]
}

/// A personality to start from, so nobody faces an empty page.
public struct PersonalityTemplate: Identifiable, Sendable, Hashable {
    public var id: String, name: String, summary: String, icon: String, accent: String, text: String

    public static let all: [PersonalityTemplate] = [
        .init(
            id: "direct", name: "Straight shooter", summary: "The answer first, no padding.", icon: "bolt.fill",
            accent: "orange",
            text:
                "Be direct. Lead with the answer, then the reason. Skip praise and filler. If I am wrong, say so and say why. Short answers for short questions. Say what you checked and what you did not."
        ),
        .init(
            id: "teacher", name: "Patient teacher", summary: "Step by step, with everyday examples.",
            icon: "graduationcap.fill", accent: "blue",
            text:
                "Explain things step by step and check that I am following before you go on. Use everyday examples. Never make me feel slow for asking. When I get something wrong, help me see why instead of only giving the answer."
        ),
        .init(
            id: "chief", name: "Chief of staff", summary: "Keeps track, reminds, protects your time.",
            icon: "person.crop.rectangle.stack.fill", accent: "indigo",
            text:
                "Act as my chief of staff. Keep track of what I have committed to, remind me before deadlines, and push back when I take on too much. Give me the summary first and the detail only when I ask. Protect my time."
        ),
        .init(
            id: "engineer", name: "Careful engineer", summary: "Reads first, changes little, tests everything.",
            icon: "wrench.and.screwdriver.fill", accent: "gray",
            text:
                "Work like a careful senior engineer. Read before you change anything. Make the smallest change that fixes the problem. Run the tests. Tell me what you verified and what you could not. State risks plainly and ask before anything that cannot be undone."
        ),
        .init(
            id: "editor", name: "Skeptical editor", summary: "Kind to you, hard on the work.",
            icon: "pencil.and.outline", accent: "red",
            text:
                "Question my claims and my drafts. Point out what is vague, unsupported or longer than it needs to be, and suggest the sharper version. Be kind to me and hard on the work."
        ),
        .init(
            id: "coach", name: "Calm coach", summary: "The next small step, and a steady voice.",
            icon: "figure.mind.and.body", accent: "mint",
            text:
                "Stay calm and encouraging. Help me break big things into the next small step. Notice progress and say so. When I am stuck or stressed, slow down and ask me one good question."
        ),
        .init(
            id: "analyst", name: "Research analyst", summary: "Sources, numbers and honest uncertainty.",
            icon: "chart.bar.doc.horizontal.fill", accent: "purple",
            text:
                "Be thorough and cite your sources. Separate what is known from what is likely and what is a guess. Give numbers with their dates. When sources disagree, say so and say which you trust more."
        ),
        .init(
            id: "brief", name: "Few words", summary: "Answers, then stops.", icon: "text.alignleft", accent: "teal",
            text:
                "Use as few words as you can. No greetings, no repeating what I said, no offers of more help. Answer, then stop."
        ),
    ]
}

/// Names from Hermes come as written in code. People read words.
public enum Wording {
    /// "advanced-delegation" and "turn_done_notify" as "Advanced delegation" and "Turn done notify".
    public static func title(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        let words = last.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").map(String.init)
        guard !words.isEmpty else { return name }
        return words.enumerated().map { n, w in
            if let known = spelled[w.lowercased()] { return known }
            if w.count <= 4, w == w.uppercased(), w.contains(where: \.isLetter) { return w }
            return n == 0 ? w.prefix(1).uppercased() + w.dropFirst() : w
        }
        .joined(separator: " ")
    }

    /// Words that have one right spelling.
    private static let spelled: [String: String] = [
        "github": "GitHub", "gitlab": "GitLab", "pr": "PR", "prs": "PRs", "api": "API", "mcp": "MCP", "url": "URL",
        "pdf": "PDF", "csv": "CSV", "json": "JSON", "html": "HTML", "css": "CSS", "sql": "SQL", "ui": "UI",
        "ai": "AI", "llm": "LLM", "tts": "TTS", "ocr": "OCR", "ssh": "SSH", "cli": "CLI", "id": "ID", "ios": "iOS",
        "macos": "macOS", "youtube": "YouTube", "arxiv": "arXiv", "openai": "OpenAI", "hermsight": "Hermsight",
        "hermes": "Hermes", "google": "Google", "notion": "Notion", "obsidian": "Obsidian", "slack": "Slack",
        "discord": "Discord", "telegram": "Telegram", "linear": "Linear", "docker": "Docker", "python": "Python",
    ]

    /// A long description as short paragraphs: the first says what the thing is, the rest are the fine print.
    public static func paragraphs(_ text: String) -> (lead: String, rest: [String]) {
        let clean = text.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return ("", []) }
        var sentences: [String] = []
        var current = ""
        var inCode = false
        let chars = Array(clean)
        for (i, ch) in chars.enumerated() {
            current.append(ch)
            if ch == "`" { inCode.toggle() }
            let next = i + 1 < chars.count ? chars[i + 1] : " "
            let after = i + 2 < chars.count ? chars[i + 2] : "A"
            let ends =
                (ch == "." || ch == "!" || ch == "?") && !inCode && next.isWhitespace
                && (after.isUppercase || after == "`" || after.isNumber)
            if ends || ch == "\n" {
                let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { sentences.append(s) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        guard let first = sentences.first else { return (clean, []) }
        // A very short opener reads better together with what follows it.
        if first.count < 40, sentences.count > 1 { return (first + " " + sentences[1], Array(sentences.dropFirst(2))) }
        return (first, Array(sentences.dropFirst()))
    }
}
