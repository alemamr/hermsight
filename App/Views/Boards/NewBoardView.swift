import HermsightKit
import SwiftUI

struct NewBoardView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(BoardPrompts.templates) { t in
                        NavigationLink(value: t) {
                            Label {
                                Text(t.title)
                            } icon: {
                                Image(systemName: t.icon).foregroundStyle(Color(board: t.accent))
                            }
                        }
                    }
                } footer: {
                    Text("Hermes gathers the information, builds the page and keeps it up to date.")
                }
            }
            .navigationTitle("New board").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: BoardPrompts.Template.self) { NewBoardDetails(template: $0) { dismiss() } }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct NewBoardDetails: View {
    let template: BoardPrompts.Template
    let done: () -> Void
    @Environment(BoardsModel.self) private var boards
    @State private var title: String
    @State private var about = ""
    @State private var schedule: String
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(template: BoardPrompts.Template, done: @escaping () -> Void) {
        self.template = template
        self.done = done
        _title = State(initialValue: template.id == "custom" ? "" : template.title)
        _schedule = State(initialValue: template.schedule)
    }

    private var ready: Bool {
        !busy && !title.trimmingCharacters(in: .whitespaces).isEmpty
            && !about.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        Form {
            Section("Name") { TextField("Name", text: $title) }
            Section("What should it track?") {
                TextField(template.placeholder, text: $about, axis: .vertical)
                    .lineLimit(3...8)
                    .focused($focused)
            }
            Section {
                SchedulePicker(schedule: $schedule, allowNever: true)
            } header: {
                Text("Update")
            } footer: {
                Text("Each update is a normal Hermes run on your computer, with the model you use by default.")
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .navigationTitle(template.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }.disabled(!ready)
            }
        }
        .onAppear { focused = true }
    }

    private func create() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            _ = try await boards.create(
                title: title.trimmingCharacters(in: .whitespaces), about: about.trimmingCharacters(in: .whitespaces),
                template: template, schedule: schedule)
            Haptics.success()
            done()
        } catch { self.error = error.friendly }
    }
}
