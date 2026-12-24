import SwiftUI

/// The app's green where the app's own accent colour doesn't reach: widgets, the Lock Screen card and the island,
/// which would otherwise come out in the system's blue.
nonisolated enum Brand {
    /// On the card and the island, which are always black.
    static let onBlack = Color(red: 0.18, green: 0.75, blue: 0.69)
    /// Behind white words on a button.
    static let button = Color(red: 0.07, green: 0.50, blue: 0.46)
    static let widget = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 0.18, green: 0.75, blue: 0.69, alpha: 1)
                : UIColor(red: 0.04, green: 0.44, blue: 0.41, alpha: 1)
        })
}

/// A phone with Hermes's wing, the same mark as the app icon. `tools/icon.swift` draws it from the same numbers.
struct AppMark: View {
    @ScaledMetric private var size: Double

    init(points: Double = 64, with style: Font.TextStyle = .largeTitle) {
        _size = ScaledMetric(wrappedValue: points, relativeTo: style)
    }

    var body: some View {
        MarkShape().fill(.tint, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private nonisolated struct MarkShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: 520, y: 176, width: 316, height: 672), cornerSize: CGSize(width: 82, height: 82))
        p.addRoundedRect(in: CGRect(x: 628, y: 220, width: 100, height: 32), cornerSize: CGSize(width: 16, height: 16))
        for (y, l, rise) in [(292.0, 410.0, 135.0), (442.0, 322.0, 48.0), (592.0, 228.0, 22.0)] {
            let x = 488.0
            let h = 120.0
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - l * 0.3, y: y))
            p.addCurve(
                to: CGPoint(x: x - l, y: y - rise), control1: CGPoint(x: x - l * 0.62, y: y),
                control2: CGPoint(x: x - l * 0.86, y: y - rise * 0.3))
            p.addCurve(
                to: CGPoint(x: x - l * 0.34, y: y + h), control1: CGPoint(x: x - l, y: y + h * 0.3 - rise * 0.15),
                control2: CGPoint(x: x - l * 0.8, y: y + h))
            p.addLine(to: CGPoint(x: x, y: y + h))
            p.closeSubpath()
        }
        p = p.applying(
            CGAffineTransform(translationX: 512, y: 512).rotated(by: .pi / 18).translatedBy(x: -512, y: -512))
        let box = p.boundingRect
        let k = min(r.width / box.width, r.height / box.height)
        return p.applying(
            CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: k, y: k).translatedBy(
                x: -box.midX, y: -box.midY))
    }
}
