import HermsightKit
import SwiftUI

/// The small card on Today. One line, no pressure, and it goes away entirely if turned off in Settings.
struct MomentumCard: View {
    @Environment(ProModel.self) private var pro
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let l = pro.level
        let days = Momentum.activeDays(pro.state.ledger, inWeekOf: .now).count
        (size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))) {
                LevelRing(level: l, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.title).font(.headline)
                    Text(
                        days == 0
                            ? "Finish something to start the week"
                            : "\(days) productive day\(days == 1 ? "" : "s") this week"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(l.title). \(days) productive day\(days == 1 ? "" : "s") this week")
    }
}

/// A badge or level just reached, said once in Today's own list where it covers nothing. It goes by itself a few
/// seconds after it has been seen, or with the close button.
struct CelebrationRow: View {
    let celebration: Momentum.Celebration
    @Environment(ProModel.self) private var pro
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: celebration.icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(celebration.title).font(.headline)
                Text(celebration.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Close", systemImage: "xmark") { withAnimation { pro.celebration = nil } }
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
                .buttonStyle(.plain)
        }
        .task(id: celebration.id) {
            Haptics.success()
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled, pro.celebration?.id == celebration.id { withAnimation { pro.celebration = nil } }
        }
    }
}

struct LevelRing: View {
    let level: Momentum.Level
    let size: Double
    @ScaledMetric(relativeTo: .headline) private var scale = 1.0
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: size * 0.1)
            Circle()
                .trim(from: 0, to: max(0.02, level.fraction))
                .stroke(.tint, style: .init(lineWidth: size * 0.1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(level.number)")
                .font(.system(size: size * 0.4 * min(scale, 1.4), weight: .bold, design: .rounded))
                .monospacedDigit()
                .accessibilityHidden(true)
        }
        .frame(width: size * min(scale, 1.4), height: size * min(scale, 1.4))
        .animation(.easeOut(duration: 0.4), value: level.fraction)
    }
}

struct MomentumView: View {
    @Environment(ProModel.self) private var pro
    @State private var picked: Momentum.Badge?
    @ScaledMetric(relativeTo: .subheadline) private var column = 104.0

    var body: some View {
        let l = pro.level
        let r = Momentum.recap(pro.state.ledger)
        let steady = Momentum.steadyWeeks(pro.state.ledger)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 10) {
                    LevelRing(level: l, size: 108)
                    Text(l.title).font(.title2.bold())
                    Text("\(l.next - l.points) points to level \(l.number + 1)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8).accessibilityElement(children: .combine)

                Card(title: "This week") {
                    WeekDots(days: Momentum.activeDays(pro.state.ledger, inWeekOf: .now))
                    if steady.run > 0 {
                        Text("\(steady.run) steady week\(steady.run == 1 ? "" : "s") in a row").font(
                            .subheadline.weight(.medium))
                    }
                    Text("Three productive days make a steady week. Days off don’t count against you.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Card(title: "What you got done") {
                    let kinds = Momentum.Kind.allCases.filter { (r.thisWeek[$0] ?? 0) + (r.lastWeek[$0] ?? 0) > 0 }
                    if kinds.isEmpty { Text("Nothing yet this week.").font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(kinds, id: \.self) { k in
                        LabeledContent {
                            Text("\(r.thisWeek[k] ?? 0)").font(.headline).monospacedDigit()
                        } label: {
                            Text(k.title)
                            Text("Last week: \(r.lastWeek[k] ?? 0)")
                        }
                    }
                }
                Card(title: "Badges") {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: min(column, 260)), spacing: 12, alignment: .top)],
                        spacing: 18
                    ) {
                        ForEach(Momentum.badges(pro.state.ledger)) { b in
                            Button {
                                picked = b
                            } label: {
                                BadgeTile(badge: b)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Card(title: "How points work") {
                    Text(
                        "You earn points for outcomes: reading results, making decisions, moving board items forward, finishing to-dos, tying up loose ends and reaching goals. Each thing counts once, and there’s a daily limit, so there’s nothing to grind."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Progress").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $picked) { b in
            BadgeDetail(badge: b)
                .presentationDetents([.height(320), .medium])
                .presentationBackground(Color(.systemBackground))
        }
    }

    private struct Card<C: View>: View {
        let title: String
        @ViewBuilder let content: C
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
        }
    }
}

private struct WeekDots: View {
    let days: Set<Date>
    private var week: [Date] {
        guard let s = Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start else { return [] }
        return (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: s) }
    }

    var body: some View {
        HStack {
            ForEach(week, id: \.self) { d in
                let on = days.contains(d)
                let today = Calendar.current.isDateInToday(d)
                VStack(spacing: 6) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    Text(d.formatted(.dateTime.weekday(.narrow)))
                        .font(.caption.weight(today ? .bold : .regular))
                        .foregroundStyle(today ? .primary : .secondary)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(
            "\(days.count) productive day\(days.count == 1 ? "" : "s") this week")
    }
}

private struct BadgeTile: View {
    let badge: Momentum.Badge
    var body: some View {
        VStack(spacing: 8) {
            BadgeIcon(badge: badge, size: 60)
            Text(badge.title)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(badge.tier == 0 ? (badge.nextTarget.map { "\(badge.count) of \($0)" } ?? "") : badge.tierName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct BadgeIcon: View {
    let badge: Momentum.Badge
    let size: Double
    private var color: Color {
        if badge.tier == 0 { return Color(.tertiaryLabel) }
        if badge.tiers.count == 1 { return .indigo }
        return [
            Color(red: 0.66, green: 0.42, blue: 0.22), Color(red: 0.45, green: 0.50, blue: 0.56),
            Color(red: 0.78, green: 0.57, blue: 0.05),
        ][min(badge.tier, 3) - 1]
    }

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(badge.tier == 0 ? 0.1 : 0.16))
            if badge.nextTarget != nil {
                Circle()
                    .trim(from: 0, to: badge.fraction)
                    .stroke(color, style: .init(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle().strokeBorder(color, lineWidth: 3)
            }
            Image(systemName: badge.icon).font(.system(size: size * 0.38)).foregroundStyle(color)
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct BadgeDetail: View {
    let badge: Momentum.Badge
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                BadgeIcon(badge: badge, size: 88)
                Text(badge.title).font(.title2.bold())
                Text(badge.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if badge.tiers.count > 1 {
                    Text(
                        badge.tiers.enumerated()
                            .map { "\(["Bronze", "Silver", "Gold"][min($0.offset, 2)]) \($0.element)" }
                            .joined(separator: ", ")
                    )
                    .font(.subheadline)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                }
                Text(badge.nextTarget.map { "\(badge.count) so far, \($0 - badge.count) to go" } ?? "Complete")
                    .font(.headline)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity).padding(28)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
