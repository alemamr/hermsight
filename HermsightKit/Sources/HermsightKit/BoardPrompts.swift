import Foundation

/// The instructions that let any Hermes model create and maintain a board without extra setup on the computer.
public enum BoardPrompts {
    public static let directory = "~/.hermes/hermsight/boards"

    /// Whether a message typed in a chat asks Hermes to make a new board. Mentions of other boards (a board
    /// meeting, a board game) and requests to change a board that exists don't count.
    public static func asksForBoard(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("hermsight/boards") { return false }
        let ask =
            #"\b(make|create|build|set up|setup|start|put together|turn|give me|i want|i need|i'd like|new)\b"#
            + #"[^.?!\n]{0,60}?\b(a|an|one|new|into|my)\b[^.?!\n]{0,30}?\b(dash)?board\b(?!\s+(meeting|member|game|of directors))"#
        return t.range(of: ask, options: .regularExpression) != nil
    }

    public struct Template: Identifiable, Sendable, Hashable {
        public var id: String, title: String, icon: String, accent: String, placeholder: String, hint: String,
            schedule: String
    }

    public static let templates: [Template] = [
        .init(
            id: "jobs", title: "Job search", icon: "briefcase.fill", accent: "blue",
            placeholder: "Remote product roles I’ve applied to, with status and next steps",
            hint:
                "Stats for applied, interviewing, offers and rejected; a kanban by status with company, role, date applied, link and next step; a timeline of upcoming interviews; a chart of applications per week.",
            schedule: "every 3h"),
        .init(
            id: "prices", title: "Price watch", icon: "tag.fill", accent: "green",
            placeholder: "Used RTX 4090 under $1,200 near me",
            hint:
                "Stats for best price and change; a table of current offers with price, seller and link; a line chart of the best price over time.",
            schedule: "every 6h"),
        .init(
            id: "project", title: "Project tracker", icon: "hammer.fill", accent: "orange",
            placeholder: "My kitchen renovation",
            hint: "Progress bars by milestone; a kanban of tasks; a list of blockers; a timeline of recent progress.",
            schedule: "0 7 * * *"),
        .init(
            id: "money", title: "Money", icon: "dollarsign.circle.fill", accent: "mint",
            placeholder: "Monthly spending and subscriptions",
            hint: "Stats for spent and remaining; a donut by category; a table of subscriptions with renewal dates.",
            schedule: "0 7 * * *"),
        .init(
            id: "research", title: "Research", icon: "magnifyingglass", accent: "purple",
            placeholder: "Compare electric bikes for commuting",
            hint:
                "A short Markdown summary of findings so far; a comparison table; a list of sources with links; open questions as a checklist.",
            schedule: ""),
        .init(
            id: "news", title: "Daily brief", icon: "newspaper.fill", accent: "red",
            placeholder: "AI news, the weather and my calendar",
            hint: "A Markdown brief at the top; a list of stories with links; a checklist for today.",
            schedule: "0 8 * * *"),
        .init(
            id: "habits", title: "Habits and health", icon: "heart.fill", accent: "pink",
            placeholder: "Workouts, sleep and water",
            hint: "Progress bars for this week; a checklist for today; a bar chart of the last 14 days.",
            schedule: "0 7 * * *"),
        .init(
            id: "custom", title: "Something else", icon: "sparkles", accent: "indigo",
            placeholder: "Describe what you want to keep track of", hint: "", schedule: ""),
    ]

    public static func slug(_ title: String) -> String {
        let s = title.lowercased().unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-"
        }
        let joined = String(s).split(separator: "-").joined(separator: "-")
        return joined.isEmpty ? "board-\(UUID().uuidString.prefix(6).lowercased())" : String(joined.prefix(48))
    }

    public static let format = """
        Board file format (JSON, UTF-8, one file per board):
        {"version":1,"title":"…","icon":"SF Symbol name","accent":"blue|green|orange|red|purple|pink|mint|indigo|teal","summary":"one sentence on where things stand","updated_at":"ISO 8601 with timezone","widgets":[…]}
        Every widget has a stable "id", a "type" and usually a "title". Types:
        - stats: {"items":[{"label","value","delta","trend":"up|down|flat","tone":"good|bad|warn"}]}
        - table: {"columns":[{"key","label","kind":"text|status|date|link|number|money"}],"rows":[{"id":"stable unique id",…}],"editable":["status"],"options":{"status":["Applied","Interview"]}}
        - kanban: same as table plus "group_by":"status"
        - chart: {"style":"line|bar|area|donut","unit":"$","series":[{"name","points":[{"x":"2026-01-31","y":3}]}]}
        - list / timeline: {"items":[{"id","title","detail","url","date"}]}
        - checklist: {"items":[{"id","title","done":false}]}
        - progress: {"items":[{"label","value":3,"total":10}]}
        - markdown: {"text":"…"}
        - actions: {"items":[{"label":"Find more","prompt":"message to send you when tapped","icon":"SF Symbol"}]}
        Rules: keep row and item ids the same between updates; never invent data, leave a value out if you don't know it; write the whole file to a temporary name in the same folder and then rename it over the old one.
        If "<board id>.edits.json" exists next to the board, it holds changes the person made on their phone. Copy those values into the board. Never write or delete the edits file.
        """

    public static func create(id: String, title: String, about: String, template: Template?) -> String {
        var s = "Create a dashboard called “\(title)” for my phone.\n\nWhat to track: \(about)\n"
        if let h = template?.hint, !h.isEmpty { s += "Suggested layout: \(h)\n" }
        s +=
            "\nGather the real, current information with your tools, then save the dashboard to \(directory)/\(id).json. Reply with one or two sentences on what's on it.\n\n"
            + format
        return s
    }

    public static func refresh(id: String, title: String, about: String) -> String {
        """
        Update my “\(title)” dashboard at \(directory)/\(id).json. Read the current file first, plus \(id).edits.json if it exists. It tracks: \(about)
        Check for anything new or changed with your tools, update the file including updated_at and summary, and keep history that is still useful. Your reply should be one short sentence saying what changed, or "No changes."

        \(format)
        """
    }
}
