import ActivityKit
import AppIntents
import HermsightKit
import SwiftUI
import WidgetKit

@main struct HermsightWidgetBundle: WidgetBundle {
    var body: some Widget {
        BoardWidgetView()
        StatusWidget()
        RunLiveActivity()
        AskControl()
    }
}

struct BoardChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Board"
    static let defaultQuery = BoardQuery()
    var id: String
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct BoardQuery: EntityQuery {
    func entities(for ids: [String]) async throws -> [BoardChoice] {
        WidgetSnapshot.load().boards.filter { ids.contains($0.id) }.map { BoardChoice(id: $0.id, title: $0.title) }
    }

    func suggestedEntities() async throws -> [BoardChoice] {
        WidgetSnapshot.load().boards.map { BoardChoice(id: $0.id, title: $0.title) }
    }

    func defaultResult() async -> BoardChoice? {
        WidgetSnapshot.load().boards.first.map { BoardChoice(id: $0.id, title: $0.title) }
    }
}

struct PickBoard: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Board"
    @Parameter(title: "Board") var board: BoardChoice?
}

nonisolated struct BoardEntry: TimelineEntry {
    var date: Date
    var card: WidgetSnapshot.BoardCard?
}

struct BoardProvider: AppIntentTimelineProvider {
    func pick(_ c: PickBoard) -> WidgetSnapshot.BoardCard? {
        let b = WidgetSnapshot.load().boards
        return b.first { $0.id == c.board?.id } ?? b.first
    }

    func placeholder(in context: Context) -> BoardEntry {
        BoardEntry(
            date: .now,
            card: .init(
                id: "x", title: "Job search", icon: "briefcase.fill", accent: "blue", summary: "", updatedAt: .now,
                stats: [
                    .init(label: "Applied", value: "27", delta: "+4", trend: "up"),
                    .init(label: "Interviews", value: "3", delta: "", trend: ""),
                ]))
    }

    func snapshot(for c: PickBoard, in context: Context) async -> BoardEntry {
        context.isPreview && pick(c) == nil ? placeholder(in: context) : BoardEntry(date: .now, card: pick(c))
    }

    func timeline(for c: PickBoard, in context: Context) async -> Timeline<BoardEntry> {
        Timeline(entries: [BoardEntry(date: .now, card: pick(c))], policy: .after(.now.addingTimeInterval(1800)))
    }
}

struct BoardWidgetView: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "board", intent: PickBoard.self, provider: BoardProvider()) {
            BoardWidgetBody(entry: $0)
        }
        .configurationDisplayName("Board").description("Keep a board on your Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}

private func boardTint(_ name: String) -> Color {
    switch name {
    case "green": .green
    case "orange": .orange
    case "red": .red
    case "purple": .purple
    case "pink": .pink
    case "mint": .mint
    case "indigo": .indigo
    case "teal": .teal
    default: .blue
    }
}

struct BoardWidgetBody: View {
    let entry: BoardEntry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        Group {
            if let c = entry.card {
                if family == .accessoryRectangular {
                    VStack(alignment: .leading) {
                        Label(c.title, systemImage: c.icon)
                            .font(.headline)
                            .lineLimit(1)
                        if let s = c.stats.first { Text("\(s.value) \(s.label)").lineLimit(1) }
                        if c.stats.count > 1 {
                            Text("\(c.stats[1].value) \(c.stats[1].label)")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(c.title, systemImage: c.icon)
                            .font(.headline)
                            .foregroundStyle(boardTint(c.accent))
                            .lineLimit(1)
                        let n = family == .systemSmall ? 2 : family == .systemMedium ? 3 : 6
                        if c.stats.isEmpty {
                            Text(c.summary).font(.subheadline).foregroundStyle(.secondary)
                        } else if family == .systemSmall {
                            ForEach(c.stats.prefix(n), id: \.label) { stat($0) }
                        } else {
                            LazyVGrid(
                                columns: Array(
                                    repeating: GridItem(.flexible(), alignment: .topLeading),
                                    count: family == .systemMedium ? 3 : 2), alignment: .leading, spacing: 12
                            ) { ForEach(c.stats.prefix(n), id: \.label) { stat($0) } }
                        }
                        Spacer(minLength: 0)
                        if family != .systemSmall, !c.stats.isEmpty, !c.summary.isEmpty {
                            Text(c.summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(family == .systemLarge ? 4 : 2)
                        }
                        if let u = c.updatedAt, family != .systemSmall {
                            Text("Updated \(u, style: .relative) ago")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                        .foregroundStyle(Brand.widget)
                    Text("No boards yet")
                        .font(.headline)
                    Text("Make one in the app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .privacySensitive()
        .widgetURL(entry.card.map { DeepLink.board($0.id) } ?? DeepLink.boards)
        .containerBackground(.background, for: .widget)
    }

    private func stat(_ s: WidgetSnapshot.BoardCard.Stat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(s.value)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if !s.delta.isEmpty {
                    Text(s.delta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(s.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

nonisolated struct StatusEntry: TimelineEntry {
    var date: Date
    var s: WidgetSnapshot
}

nonisolated struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry { StatusEntry(date: .now, s: WidgetSnapshot()) }
    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry(date: .now, s: .load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        completion(
            Timeline(entries: [StatusEntry(date: .now, s: .load())], policy: .after(.now.addingTimeInterval(1800))))
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "status", provider: StatusProvider()) { e in StatusBody(s: e.s) }
            .configurationDisplayName("Hermes").description("What’s running and what’s new.")
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

struct StatusBody: View {
    let s: WidgetSnapshot
    @Environment(\.widgetFamily) private var family
    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Text(s.waiting > 0 ? "Hermes needs you" : s.running.isEmpty ? "\(s.unread) new" : "Hermes is working")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        if s.waiting > 0 {
                            Image(systemName: "hand.raised.fill")
                        } else {
                            AppMark(points: 20, with: .body)
                        }
                        Text("\(s.unread)").font(.headline)
                    }
                }
            default:
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text("Hermes")
                    } icon: {
                        AppMark(points: 20, with: .headline)
                    }
                    .font(.headline).foregroundStyle(Brand.widget).tint(Brand.widget)
                    if s.waiting > 0 { Label("Needs you", systemImage: "hand.raised.fill").foregroundStyle(.orange) }
                    Text(s.running.isEmpty ? "Nothing running" : s.running[0]).font(.subheadline).lineLimit(2)
                    Text(s.unread == 0 ? "All caught up" : "\(s.unread) new result\(s.unread == 1 ? "" : "s")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Link(destination: DeepLink.newChat) {
                        Label("New chat", systemImage: "square.and.pencil").font(.footnote.weight(.semibold))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .containerBackground(.background, for: .widget)
        .tint(Brand.widget)
        .widgetURL(URL(string: "hermsight://today"))
    }
}

/// One of the card's two answers, before the tap and after it.
private struct AnswerPill: View {
    let allow: Bool, sending: Bool

    var body: some View {
        Text(sending ? (allow ? "Allowing…" : "Denying…") : (allow ? "Allow once" : "Deny"))
            .font(.body.weight(sending ? .semibold : .regular))
            .foregroundStyle(allow ? .white : .red)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(allow ? AnyShapeStyle(Brand.button) : AnyShapeStyle(.red.opacity(0.3)), in: .capsule)
            .contentShape(.capsule)
    }
}

/// A switch, not a button. After a tap iOS needs a second or more to wake the app and draw the card again, and a
/// button shows nothing meanwhile. A switch is drawn both ways beforehand, so it turns under the finger.
private struct AnswerStyle: ToggleStyle {
    let allow: Bool
    func makeBody(configuration: Configuration) -> some View {
        AnswerPill(allow: allow, sending: configuration.isOn)
    }
}

struct RunLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivityAttributes.self) { c in
            let s = Self.shown(c.state)
            let words = Self.words(s)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Self.mark(s, stale: c.isStale, points: 26)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.title(s, c.attributes, words: words)).font(.headline)
                            .lineLimit(s.answered == nil ? 1 : 2)
                        Self.line(s, stale: c.isStale)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !s.finished, !c.isStale, s.quiet != true {
                        Text(c.attributes.startedAt, style: .timer)
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                if let p = s.progress, !s.waiting {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: p).tint(s.finished ? .green : Brand.onBlack)
                        Text(Self.plan(s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                let phase = Self.phase(s)
                if !c.isStale, phase != .nothing, s.answered == nil, let prompt = s.prompt,
                    let generation = s.generation
                {
                    if let ask = words ?? s.ask {
                        Text(ask).font(.subheadline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    if case .sending(let allow) = phase {
                        // Exactly what the tapped button turned into, so nothing moves when this takes its place.
                        HStack(spacing: 10) {
                            AnswerPill(allow: false, sending: !allow).opacity(allow ? 0.35 : 1)
                            AnswerPill(allow: true, sending: allow).opacity(allow ? 1 : 0.35)
                        }
                    } else {
                        if s.sendFailed == true {
                            Label("Couldn’t send. Open Hermsight", systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline).foregroundStyle(.orange)
                        }
                        Self.buttons(c, prompt: prompt, generation: generation)
                    }
                }
            }
            .padding(16).widgetURL(DeepLink.session(c.attributes.sessionID))
        } dynamicIsland: { c in
            Self.island(c)
        }
    }

    @ViewBuilder static func buttons(
        _ c: ActivityViewContext<RunActivityAttributes>, prompt: String, generation: Int
    ) -> some View {
        HStack(spacing: 10) {
            ForEach([false, true], id: \.self) { allow in
                Toggle(
                    isOn: false,
                    intent: AnswerApprovalIntent(
                        session: c.attributes.sessionID, prompt: prompt, generation: generation, allow: allow)
                ) {
                    Text(allow ? "Allow once" : "Deny")
                }
                .toggleStyle(AnswerStyle(allow: allow))
            }
        }
    }

    static func island(_ c: ActivityViewContext<RunActivityAttributes>) -> DynamicIsland {
        let s = Self.shown(c.state)
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                Self.mark(s, stale: c.isStale, points: 26).font(.title2)
            }
            DynamicIslandExpandedRegion(.trailing) {
                if !s.finished, !c.isStale, s.quiet != true {
                    Text(c.attributes.startedAt, style: .timer)
                        .monospacedDigit()
                        .frame(width: 56)
                }
            }
            DynamicIslandExpandedRegion(.bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.title(s, c.attributes, words: Self.words(s)))
                        .font(.headline)
                        .lineLimit(1)
                    Self.line(s, stale: c.isStale)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let p = s.progress, !s.waiting {
                        ProgressView(value: p).tint(Brand.onBlack)
                        Text(Self.plan(s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } compactLeading: {
            Self.mark(s, stale: c.isStale, points: 19)
        } compactTrailing: {
            Self.ring(s)
        } minimal: {
            Self.ring(s)
        }
        .widgetURL(DeepLink.session(c.attributes.sessionID))
    }

    static func phase(_ s: RunActivityAttributes.ContentState) -> CardPhase {
        CardPhase.of(
            answered: s.answered, prompt: s.prompt, answering: s.answering,
            held: CardTaps(UserDefaults(suiteName: WidgetSnapshot.group)).held(s.prompt), until: s.until)
    }

    /// The state as it is now. The card is drawn again the moment Hermes stops waiting (its stale date), and from
    /// then on says so, even if the computer's own update never arrives.
    static func shown(_ s: RunActivityAttributes.ContentState) -> RunActivityAttributes.ContentState {
        phase(s) == .expired ? s.ranOut : s
    }

    /// How far along, at a glance: the plan's share done around the count, or the step count alone.
    @ViewBuilder static func ring(_ s: RunActivityAttributes.ContentState) -> some View {
        if s.answered != nil {
            mark(s, points: 19)
        } else if s.waiting {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        } else if s.finished {
            mark(s, points: 19)
        } else if let p = s.progress {
            ZStack {
                Circle().stroke(.secondary.opacity(0.35), lineWidth: 2.5)
                Circle().trim(from: 0, to: max(0.04, p)).stroke(
                    Brand.onBlack, style: .init(lineWidth: 2.5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                Text("\(s.planDone ?? 0)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
            }
            .frame(width: 20, height: 20)
        } else {
            Text("\(s.step)").monospacedDigit()
        }
    }

    /// What the card asks, in the request's own words, opened with this phone's alert key. Nil when it can't be,
    /// and the card says only that Hermes asks.
    static func words(_ s: RunActivityAttributes.ContentState) -> String? {
        let key = Secrets.load(.alertKey)
        let own = CardWords.open(s.askLocked, key: key)
        guard let prompt = s.prompt, s.waiting else { return own }
        let kept = UserDefaults(suiteName: WidgetSnapshot.group)
        let words = own ?? CardAsks(kept).words(prompt)
        // Once per request, ids only: whether the card could say what it asks, and if not, why.
        if own == nil, s.askLocked != nil || words == nil, kept?.string(forKey: "cardNoted") != prompt {
            kept?.set(prompt, forKey: "cardNoted")
            ActionNotes.note([
                "from": "lock screen card", "prompt": prompt, "shown": words == nil ? "no words" : "the alert's words",
                "step": s.askLocked == nil
                    ? "came without its words" : key == nil ? "couldn’t read its key" : "couldn’t open its words",
            ])
        }
        return words
    }

    /// "Allowed: Delete the hermsight-test folder in Downloads" once answered; the chat's title before.
    static func title(_ s: RunActivityAttributes.ContentState, _ a: RunActivityAttributes, words: String?) -> String {
        guard let done = s.answered else { return a.title }
        let said = done == "allowed" ? "Allowed" : done == "expired" ? "Ran out" : "Denied"
        return words.map { "\(said): \($0)" } ?? said
    }

    /// What the card says. Out of date, it says when it last heard, with the step it last knew of.
    @ViewBuilder static func line(_ s: RunActivityAttributes.ContentState, stale: Bool) -> some View {
        if let done = s.answered {
            Text(
                done == "allowed"
                    ? "Hermes is continuing"
                    : done == "expired" ? "No answer in time" : "Hermes won’t do it")
        } else if s.answering != nil {
            Text("Sending your answer")
        } else if s.waiting {
            Text("Needs your answer")
        } else if s.finished {
            Text(s.status)
        } else if s.quiet == true, let h = s.heard {
            Text("No activity for \(h, style: .relative)")
        } else if stale, let h = s.heard {
            Text("Last update \(h, style: .relative) ago · step \(s.step)")
        } else if stale {
            Text("\(s.status) · step \(s.step)")
        } else {
            Text(s.status)
        }
    }

    static func plan(_ s: RunActivityAttributes.ContentState) -> String {
        "\(s.planDone ?? 0) of \(s.planTotal ?? 0)" + (s.planNow.map { " · " + $0 } ?? "")
    }

    /// The app's own mark while Hermes works, so the Dynamic Island says whose it is; a symbol for everything the
    /// person may need to act on or know.
    @ViewBuilder static func mark(
        _ s: RunActivityAttributes.ContentState, stale: Bool = false, points: Double
    ) -> some View {
        Group {
            if let symbol = icon(s, stale: stale) {
                Image(systemName: symbol)
            } else {
                AppMark(points: points, with: .body)
            }
        }
        .foregroundStyle(tint(s, stale: stale))
        .tint(tint(s, stale: stale))
    }

    /// Nil while Hermes simply works.
    static func icon(_ s: RunActivityAttributes.ContentState, stale: Bool = false) -> String? {
        if let done = s.answered {
            return done == "allowed"
                ? "checkmark.circle.fill" : done == "expired" ? "clock.badge.xmark.fill" : "xmark.circle.fill"
        }
        if s.waiting { return "hand.raised.fill" }
        if s.finished {
            return s.status == "Stopped"
                ? "stop.circle.fill"
                : s.status == "Didn’t finish" || s.status == "Didn't finish"
                    ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
        }
        return stale || s.quiet == true ? "clock" : nil
    }

    static func tint(_ s: RunActivityAttributes.ContentState, stale: Bool = false) -> Color {
        if let done = s.answered { return done == "allowed" ? .green : .secondary }
        if s.waiting { return .orange }
        if s.finished { return s.status == "Done" ? .green : .secondary }
        return stale || s.quiet == true ? .secondary : Brand.onBlack
    }
}
