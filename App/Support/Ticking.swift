import SwiftUI

/// Draws what it holds again every half minute while it is on screen, so a time like "5 min. ago" keeps up instead of
/// staying as it was when the screen opened.
struct Ticking<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in content() }
    }
}
