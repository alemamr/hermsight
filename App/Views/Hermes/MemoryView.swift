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
                Text("Kept on your computer. Changes apply to new chats.")
            }
        }
        .sheet(item: $editing) { m in
            TextEditSheet(title: "What Hermes remembers", load: { try await app.api?.memory(m.id) ?? m.text }) { t in
                try await app.api?.rewrite(m, t)
                stamp += 1
            }
        }
        .searchable(text: $query)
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
