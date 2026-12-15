import Charts
import HermsightKit
import SwiftUI

struct ExportView: View {
    let board: Board
    @Environment(\.dismiss) private var dismiss
    @State private var pdf: URL?
    @State private var sheets: [(String, URL)] = []
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let pdf {
                        ShareLink(item: pdf) { Label("PDF", systemImage: "doc.richtext") }
                    } else {
                        ProgressView()
                    }
                }
                if !sheets.isEmpty {
                    Section("Spreadsheet") {
                        ForEach(sheets, id: \.1) { s in ShareLink(item: s.1) { Label(s.0, systemImage: "tablecells") } }
                    }
                }
                Section {
                    ShareLink(item: BoardExport.markdown(board)) { Label("Text", systemImage: "text.alignleft") }
                }
            }
            .navigationTitle("Export").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium]).presentationBackground(Color(.systemGroupedBackground))
        .task { make() }
        .onDisappear { if let pdf { try? FileManager.default.removeItem(at: pdf.deletingLastPathComponent()) } }
    }

    private func make() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "export-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func name(_ s: String) -> String {
            let t = s.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n"))
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? "Board" : String(t.prefix(60))
        }
        var used = Set<String>()
        for w in board.widgets {
            if case .table(let t) = w.content { add(t) } else if case .kanban(let t, _) = w.content { add(t) }
            func add(_ t: BoardWidget.Table) {
                var n = name(board.title + (w.title.isEmpty ? "" : " " + w.title))
                if !used.insert(n).inserted {
                    n += " \(used.count + 1)"
                    used.insert(n)
                }
                let u = dir.appending(path: n + ".csv")
                if (try? Data(BoardExport.csv(t).utf8).write(to: u)) != nil {
                    sheets.append((w.title.isEmpty ? board.title : w.title, u))
                }
            }
        }
        let u = dir.appending(path: name(board.title) + ".pdf")
        let page = Page.paper
        let r = Page()
        r.addPrintFormatter(UIMarkupTextPrintFormatter(markupText: BoardExport.html(board)), startingAtPageAt: 0)
        let d = NSMutableData()
        UIGraphicsBeginPDFContextToData(d, page, nil)
        for i in 0..<max(1, r.numberOfPages) {
            UIGraphicsBeginPDFPage()
            r.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        if d.write(to: u, atomically: true) { pdf = u }
    }
}

/// US Letter with margins.
nonisolated private final class Page: UIPrintPageRenderer {
    static let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
    override var paperRect: CGRect { Self.paper }
    override var printableRect: CGRect { Self.paper.insetBy(dx: 48, dy: 48) }
}
