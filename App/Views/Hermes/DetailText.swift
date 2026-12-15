import HermsightKit
import SwiftUI

/// A description from Hermes, made readable: what the thing is first, the fine print a tap away, and code set
/// apart instead of shown with its backticks.
struct DetailText: View {
    let text: String
    @State private var open = false

    var body: some View {
        let parts = Wording.paragraphs(text)
        VStack(alignment: .leading, spacing: 10) {
            Text(Inline.render(parts.lead)).font(.body).fixedSize(horizontal: false, vertical: true)
            if !parts.rest.isEmpty {
                if open {
                    ForEach(Array(parts.rest.enumerated()), id: \.offset) { _, line in
                        Text(Inline.render(line))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button(open ? "Show less" : "Show the details") {
                    withAnimation(.snappy(duration: 0.22)) { open.toggle() }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderless)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The first sentence only, for a row in a list.
extension Wording {
    static func oneLine(_ text: String) -> AttributedString { Inline.render(paragraphs(text).lead) }
}
