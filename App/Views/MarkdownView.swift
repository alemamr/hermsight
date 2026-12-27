import HermsightKit
import SwiftUI

struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    /// While this text is being read aloud: the block the voice has reached, and how to move it to another.
    var reading: Int?
    var jump: ((Int) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Position is the identity here on purpose: blocks only ever grow at the end while streaming.
            ForEach(Array(blocks.enumerated()), id: \.offset) { n, b in
                if let reading, let jump {
                    BlockView(block: b)
                        .background {
                            if n == reading {
                                RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.14)).padding(-6)
                            }
                        }
                        .contentShape(.rect)
                        .onTapGesture { jump(n) }
                        .accessibilityAction(named: "Read from here") { jump(n) }
                } else {
                    BlockView(block: b)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: reading)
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
        case .file(let path): FileCard(path: path)
        case .link(let title, let url): LinkCard(title: title, url: url)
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
    /// About the width of one letter, growing with the reader's text size.
    @ScaledMetric(relativeTo: .subheadline) private var letter = 7.4

    private var count: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    /// Room for each column: enough for what it holds, within reason.
    private var widths: [CGFloat] {
        (0..<count).map { c in
            let longest = ([header] + rows).map { c < $0.count ? $0[c].count : 0 }.max() ?? 0
            return min(max(CGFloat(longest) * letter + 4, letter * 9), letter * 34)
        }
    }

    var body: some View {
        // Up to three columns share the width of the screen and wrap. Wider tables keep their shape and scroll sideways.
        if count <= 3 {
            table(fit: true)
        } else {
            ScrollView(.horizontal) { table(fit: false) }.scrollIndicators(.hidden)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
        }
    }

    private func table(fit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            line(header).font(.subheadline.weight(.semibold))
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                Divider()
                line(r).font(.subheadline)
            }
        }
        .padding(12)
        .background(fit ? Color(.secondarySystemBackground) : .clear, in: .rect(cornerRadius: 12))
    }

    private func line(_ cells: [String]) -> some View {
        Columns(widths: widths, fit: count <= 3) {
            ForEach(0..<count, id: \.self) { c in
                Text(Inline.render(c < cells.count ? cells[c] : ""))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// One row of a table: every row gives its columns the same room, so they line up, and text wraps inside it.
private struct Columns: Layout {
    var widths: [CGFloat]
    var fit: Bool
    private let gap: CGFloat = 16

    private func room(_ width: CGFloat?) -> [CGFloat] {
        guard fit, let width, width.isFinite, !widths.isEmpty else { return widths }
        let space = max(width - gap * CGFloat(widths.count - 1), 1)
        let wanted = widths.reduce(0, +)
        return widths.map { $0 / max(wanted, 1) * space }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = room(proposal.width)
        let tall = zip(subviews, w).map { $0.sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: w.reduce(0, +) + gap * CGFloat(max(w.count - 1, 0)), height: tall)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, w) in zip(subviews, room(bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: .init(width: w, height: nil))
            x += w + gap
        }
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

/// A file on the computer that Hermes pointed at. Tapping it fetches the file and shows it.
private struct FileCard: View {
    let path: String
    @State private var showing = false
    private var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    private var folder: String {
        let parts = path.split(separator: "/").dropLast()
        return parts.suffix(2).joined(separator: "/")
    }

    var body: some View {
        Button {
            showing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: name.lowercased().hasSuffix(".html") ? "safari" : "doc.richtext")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if !folder.isEmpty {
                        Text("On your computer, in \(folder)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text("Open").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(name)")
        .sheet(isPresented: $showing) { FileReader(entry: FileEntry(name: name, path: path)) }
    }
}
