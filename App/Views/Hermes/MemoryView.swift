import HermsightKit
import SwiftUI

/// What Hermes remembers, in its own words, and a way to correct it.
struct MemoryView: View {
    @Environment(AppModel.self) private var app
    @State private var editing: MemoryNote?
    @State private var stamp = 0
    @State private var query = ""

    var body: some View {
        Fetched(title: "Memory", sample: DemoData.memories, stamp: stamp) {
            try await $0.memories()
        } content: { value, reload in
            let shown = value.wrappedValue.filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) }
            section("About you", shown.filter(\.aboutYou), value, reload)
            section("About its work", shown.filter { !$0.aboutYou }, value, reload)
            if value.wrappedValue.isEmpty {
                ContentUnavailableView(
                    "Nothing remembered yet", systemImage: "brain.head.profile",
                    description: Text("Hermes writes down what’s worth keeping as you work together."))
            }
            Section {
            } footer: {
                Text(
                    "Kept on your computer. Tap a note to change it. To forget one, swipe it left or use Edit. Changes apply to new chats."
                )
            }
        }
        .sheet(item: $editing) { m in
            TextEditSheet(title: "What Hermes remembers", load: { try await app.api?.memory(m.id) ?? m.text }) { t in
                try await app.api?.rewrite(m, t)
                stamp += 1
            }
        }
        .searchable(text: $query)
        .toolbar { EditButton() }
    }

    @ViewBuilder private func section(
        _ title: String, _ notes: [MemoryNote], _ value: Binding<[MemoryNote]>, _ reload: @escaping () async -> Void
    ) -> some View {
        if !notes.isEmpty {
            Section(title) {
                ForEach(notes) { m in
                    Button {
                        editing = m
                    } label: {
                        Text(m.text).font(.subheadline).lineLimit(5).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Forget", systemImage: "trash", role: .destructive) {
                            Task {
                                await app.attempt { try await app.api?.forget(m) }
                                await reload()
                            }
                        }
                    }
                    .contextMenu {
                        Button("Change", systemImage: "pencil") { editing = m }
                        Button("Forget", systemImage: "trash", role: .destructive) {
                            Task {
                                await app.attempt { try await app.api?.forget(m) }
                                await reload()
                            }
                        }
                    }
                }
                // Edit in the corner shows a delete button on every note.
                .onDelete { offsets in
                    let gone = offsets.map { notes[$0] }
                    Task {
                        for m in gone { await app.attempt { try await app.api?.forget(m) } }
                        await reload()
                    }
                }
            }
        }
    }
}

/// How Hermes speaks and what it cares about.
struct PersonalityView: View {
    @Environment(AppModel.self) private var app
    @State private var editing = false
    @State private var stamp = 0
    @State private var trying: PersonalityTemplate?

    var body: some View {
        Fetched(title: "Personality", sample: DemoData.personality, stamp: stamp) { api in
            try await api.personality(try await api.currentProfile())
        } content: { value, _ in
            Section {
                Text(value.wrappedValue.isEmpty ? "Hermes’s usual personality." : value.wrappedValue)
                    .font(.subheadline)
                    .textSelection(.enabled)
            } footer: {
                Text("Every new chat starts with this.")
            }
            Section { Button("Edit", systemImage: "pencil") { editing = true }.disabled(app.api == nil) }
            Section {
                ForEach(PersonalityTemplate.all) { t in
                    Button {
                        trying = t
                    } label: {
                        HStack(spacing: 12) {
                            Glyph(symbol: t.icon, tint: Color(board: t.accent))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.body.weight(.medium))
                                Text(t.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if value.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) == t.text {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .accessibilityLabel("In use")
                            }
                        }
                        .contentShape(.rect)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text("Ready-made")
            } footer: {
                Text("Pick one as it is, or use it as a start and edit it.")
            }
        }
        .sheet(item: $trying) { t in
            PersonalitySheet(template: t) { stamp += 1 }
        }
        .sheet(isPresented: $editing) {
            TextEditSheet(title: "Personality") {
                guard let api = app.api else { throw HermesError.closed }
                return try await api.personality(try await api.currentProfile())
            } save: { t in
                guard let api = app.api else { throw HermesError.closed }
                try await api.setPersonality(try await api.currentProfile(), t)
                stamp += 1
            }
        }
    }
}

/// One ready-made personality, shown in full before it replaces the current one.
private struct PersonalitySheet: View {
    let template: PersonalityTemplate
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(template.text).font(.subheadline).textSelection(.enabled)
                } footer: {
                    Text("This replaces the personality Hermes has now. New chats start with it.")
                }
                if let problem { Section { Text(problem).foregroundStyle(.red) } }
                Section {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Use this personality", systemImage: "checkmark.circle.fill") { Task { await use() } }
                            .disabled(app.api == nil)
                    }
                }
            }
            .navigationTitle(template.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func use() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.setPersonality(try await api.currentProfile(), template.text)
            app.toast("Hermes is now: \(template.name)")
            done()
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}

/// Edits text that lives on the computer. What's there is read again first, so nothing newer is overwritten.
struct TextEditSheet: View {
    let title: String
    let load: () async throws -> String
    let save: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var original = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if text != nil {
                    TextEditor(text: Binding(get: { text ?? "" }, set: { text = $0 }))
                        .font(.callout)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 12)
                } else if problem == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red).padding() }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await send() } }.disabled(text == nil || text == original)
                    }
                }
            }
            .interactiveDismissDisabled(text != nil && text != original)
            .task {
                do {
                    original = try await load()
                    text = original
                } catch { if !error.isCancellation { problem = error.friendly } }
            }
        }
    }

    private func send() async {
        guard let text else { return }
        busy = true
        defer { busy = false }
        do {
            try await save(text)
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }
}
