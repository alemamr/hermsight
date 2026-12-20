import HermsightKit
import SwiftUI

struct PlaybooksSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PlaybooksList().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

struct PlaybooksList: View {
    @Environment(ProModel.self) private var pro
    @Environment(\.dismiss) private var dismiss
    @State private var running: Playbook?
    @State private var editing: Playbook?

    var body: some View {
        List {
            if !pro.playbooks.isEmpty {
                Section {
                    ForEach(pro.playbooks) { p in
                        Button {
                            start(p)
                        } label: {
                            PlaybookRow(p: p)
                        }
                        .tint(.primary)
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { pro.delete(p) }
                            Button("Edit", systemImage: "pencil") { editing = p }.tint(.orange)
                        }
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") { editing = p }
                            Button("Delete", systemImage: "trash", role: .destructive) { pro.delete(p) }
                        }
                    }
                } footer: {
                    Text("Tap to run. Steps run one after another on your computer, even if you put the phone away.")
                }
            }
            let left = Playbook.starters.filter { s in !pro.playbooks.contains { $0.id == s.id } }
            if !left.isEmpty {
                Section("Ideas") {
                    ForEach(left) { s in
                        Button {
                            withAnimation { pro.save(s) }
                        } label: {
                            HStack {
                                PlaybookRow(p: s)
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("Add")
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .navigationTitle("Playbooks").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New playbook", systemImage: "plus") { editing = Playbook(title: "", steps: [""]) }
            }
        }
        .sheet(item: $running) { PlaybookRunner(playbook: $0) { dismiss() } }
        .sheet(item: $editing) { PlaybookEditor(playbook: $0) }
    }

    private func start(_ p: Playbook) {
        if p.blanks.isEmpty {
            dismiss()
            pro.run(p, values: [:])
        } else {
            running = p
        }
    }
}

private struct PlaybookRow: View {
    let p: Playbook
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: UIImage(systemName: p.icon) == nil ? "bolt.fill" : p.icon)
                .font(.system(size: 17))
                .foregroundStyle(Color(board: p.accent))
                .frame(width: 36, height: 36)
                .background(Color(board: p.accent).opacity(0.15), in: .rect(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.title)
                    .font(.body.weight(.medium))
                    .lineLimit(size.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(size.isAccessibilitySize ? nil : 1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect).accessibilityElement(children: .combine)
    }

    private var detail: String {
        var d = [p.steps.count == 1 ? "1 step" : "\(p.steps.count) steps"]
        if !p.blanks.isEmpty { d.append("asks for \(p.blanks.joined(separator: ", "))") }
        if p.uses > 0 { d.append("used \(p.uses)×") }
        return d.joined(separator: ", ")
    }
}

struct PlaybookRunner: View {
    let playbook: Playbook
    let started: () -> Void
    @Environment(ProModel.self) private var pro
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @FocusState private var focus: String?
    private var ready: Bool {
        playbook.blanks.allSatisfy { !(values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(playbook.blanks, id: \.self) { b in
                    Section(b.prefix(1).uppercased() + b.dropFirst()) {
                        TextField("", text: Binding(get: { values[b] ?? "" }, set: { values[b] = $0 }), axis: .vertical)
                            .lineLimit(1...6)
                            .focused($focus, equals: b)
                            .accessibilityLabel(b)
                    }
                }
                Section("What Hermes will do") {
                    ForEach(Array(playbook.filled(values).enumerated()), id: \.offset) { n, s in
                        Text("\(n + 1). \(s)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(playbook.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Run") {
                        dismiss()
                        started()
                        pro.run(playbook, values: values)
                    }.disabled(!ready)
                }
            }
            .onAppear { focus = playbook.blanks.first }
        }
        .presentationDetents([.medium, .large]).presentationBackground(Color(.systemGroupedBackground))
    }
}

private struct PlaybookEditor: View {
    private struct Step: Identifiable {
        let id = UUID()
        var text: String
    }
    private let original: Playbook
    @State private var title: String
    @State private var icon: String
    @State private var accent: String
    @State private var steps: [Step]
    @Environment(ProModel.self) private var pro
    @Environment(\.dismiss) private var dismiss
    init(playbook p: Playbook) {
        original = p
        _title = State(initialValue: p.title)
        _icon = State(initialValue: p.icon)
        _accent = State(initialValue: p.accent)
        _steps = State(initialValue: p.steps.map { Step(text: $0) })
    }
    private let icons = [
        "bolt.fill", "doc.text.fill", "magnifyingglass", "envelope.fill", "cart.fill", "tag.fill", "person.2.fill",
        "calendar", "chart.bar.fill", "hammer.fill", "book.fill", "heart.fill", "airplane", "gamecontroller.fill",
    ]
    private var clean: [String] {
        steps.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $title) }
                Section {
                    ForEach($steps) { $s in
                        TextField("What should Hermes do?", text: $s.text, axis: .vertical).lineLimit(2...8)
                    }
                    .onDelete { steps.remove(atOffsets: $0) }.onMove { steps.move(fromOffsets: $0, toOffset: $1) }
                    if steps.count < 8 { Button("Add a step", systemImage: "plus") { steps.append(Step(text: "")) } }
                } header: {
                    Text("Steps")
                } footer: {
                    Text(
                        "Use double braces for anything that changes each time, like {{company}}. You’ll be asked for it."
                    )
                }
                Section("Look") {
                    Picker("Icon", selection: $icon) {
                        ForEach(Array(Set(icons + [icon])).sorted(), id: \.self) { Image(systemName: $0).tag($0) }
                    }
                    Picker("Color", selection: $accent) {
                        ForEach(
                            ["blue", "green", "orange", "red", "purple", "pink", "mint", "indigo", "teal"], id: \.self
                        ) { c in
                            Label {
                                Text(c.capitalized)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(board: c))
                            }.tag(c)
                        }
                    }
                }
            }
            .navigationTitle(original.title.isEmpty ? "New playbook" : "Edit playbook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var p = original
                        p.title = title.trimmingCharacters(in: .whitespaces)
                        p.icon = icon
                        p.accent = accent
                        p.steps = clean
                        pro.save(p)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || clean.isEmpty)
                }
            }
        }
    }
}
