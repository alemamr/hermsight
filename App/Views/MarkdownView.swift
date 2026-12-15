import HermsightKit
import SwiftUI

struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Position is the identity here on purpose: blocks only ever grow at the end while streaming.
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b) }
        }
    }
}

private struct BlockView: View, Equatable {
    let block: MarkdownBlock
    var body: some View {
        switch block {
        case .heading(let n, let t):
            Text(Inline.render(t))
                .font(n == 1 ? .title2.bold() : n == 2 ? .title3.bold() : .headline)
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let t):
            Text(Inline.render(t))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let items): ListBlock(items: items)
        case .code(let lang, let t): CodeBlock(language: lang, code: t)
        case .quote(let t):
            Text(Inline.render(t)).foregroundStyle(.secondary).padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        case .table(let h, let r): TableBlock(header: h, rows: r)
        case .rule: Divider().padding(.vertical, 2)
        }
    }
}

private struct ListBlock: View {
    let items: [MarkdownBlock.ListItem]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let c = i.checked {
                        Image(systemName: c ? "checkmark.square.fill" : "square")
                            .foregroundStyle(c ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .accessibilityLabel(c ? "Done" : "Not done")
                    } else {
                        Text(i.marker)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .accessibilityHidden(i.marker == "•")
                    }
                    Text(Inline.render(i.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(i.level) * 18)
            }
        }
    }
}

struct CodeBlock: View {
    let language: String, code: String
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Code" : language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = code
                    copied = true
                    Haptics.tap()
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }
                .font(.caption).buttonStyle(.borderless).frame(minHeight: 32)
            }
            .padding(.horizontal, 12)
            Divider()
            ScrollView(.horizontal) {
                Text(CodeColors.render(code, language: language))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .padding(12)
            }.scrollIndicators(.hidden)
        }
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
    }
}

private struct TableBlock: View {
    let header: [String], rows: [[String]]
    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, c in
                        Text(Inline.render(c)).font(.subheadline.weight(.semibold))
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        ForEach(Array(r.enumerated()), id: \.offset) { _, c in
                            Text(Inline.render(c))
                                .font(.subheadline)
                                .frame(maxWidth: 240, alignment: .leading)
                        }
                    }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
    }
}

enum Inline {
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 800
        return c
    }()
    private final class Box {
        let v: AttributedString
        init(_ v: AttributedString) { self.v = v }
    }

    static func render(_ s: String) -> AttributedString {
        if let b = cache.object(forKey: s as NSString) { return b.v }
        var a =
            (try? AttributedString(
                markdown: s,
                options: .init(
                    allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
                    failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(s)
        for r in a.runs {
            if r.inlinePresentationIntent?.contains(.code) == true {
                a[r.range].backgroundColor = Color(.tertiarySystemFill)
            }
            // Replies can quote untrusted pages: only ordinary links stay tappable.
            if let l = r.link, !["https", "http", "mailto"].contains(l.scheme?.lowercased() ?? "") {
                a[r.range].link = nil
            }
        }
        cache.setObject(Box(a), forKey: s as NSString)
        return a
    }
}
