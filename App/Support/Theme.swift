import SwiftUI

enum AccentTheme: String, CaseIterable, Identifiable {
    case bronze, iris, ocean, forest, ember, rose, gold, graphite
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .bronze: .accentColor
        case .iris: .indigo
        case .ocean: .blue
        case .forest: .green
        case .ember: .orange
        case .rose: .pink
        case .gold: Color(red: 0.72, green: 0.53, blue: 0.04)
        case .graphite: Color(.systemGray)
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension Color {
    init(board name: String) {
        self =
            switch name.lowercased() {
            case "green": .green
            case "orange": .orange
            case "red": .red
            case "purple": .purple
            case "pink": .pink
            case "mint": .mint
            case "indigo": .indigo
            case "teal": .teal
            case "yellow": .yellow
            case "gray", "grey": .gray
            default: .blue
            }
    }

    init(tone: String) {
        self =
            switch tone.lowercased() {
            case "good", "up", "success": .green
            case "bad", "down", "error": .red
            case "warn", "warning": .orange
            default: .secondary
            }
    }

    /// A stable color for a status word, so “Interview” looks the same on every board.
    init(status s: String) {
        let t = s.lowercased()
        if ["offer", "done", "accepted", "complete", "won", "hired", "active", "paid"].contains(where: t.contains) {
            self = .green
        } else if ["reject", "fail", "lost", "blocked", "overdue", "declined", "expired", "closed"].contains(
            where: t.contains)
        {
            self = .red
        } else if ["interview", "progress", "doing", "review", "screen", "pending", "waiting"].contains(
            where: t.contains)
        {
            self = .orange
        } else if ["applied", "sent", "submitted", "todo", "to do", "backlog", "open"].contains(where: t.contains) {
            self = .blue
        } else {
            let palette: [Color] = [.indigo, .teal, .purple, .pink, .cyan, .brown]
            self = palette[Int(t.unicodeScalars.reduce(0) { ($0 &* 31 &+ $1.value) & 0xFFFF }) % palette.count]
        }
    }
}

/// An icon that is easy to hit: the whole square answers, not only the drawing.
struct IconTap: ButtonStyle {
    var width = 44.0, height = 44.0
    var style = AnyShapeStyle(.tint)
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .foregroundStyle(enabled ? style : AnyShapeStyle(.tertiary))
            .frame(width: width, height: height)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

extension View {
    /// Lines stay short enough to read on an iPad.
    func readable() -> some View { frame(maxWidth: 860).frame(maxWidth: .infinity) }
}
