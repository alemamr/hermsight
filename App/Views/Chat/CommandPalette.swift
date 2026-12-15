import HermsightKit
import SwiftUI

/// Every command and skill Hermes has, in plain words.
struct CommandPalette: View {
    let store: ChatStore
    @Environment(CommandsModel.self) private var commands
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var filling: SlashCommand?

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    if !commands.favorites.isEmpty {
                        Section("Recent") { ForEach(commands.favorites) { row($0) } }
                    }
                    ForEach(commands.categories, id: \.0) { name, list in
                        Section(name) { ForEach(list) { row($0) } }
                    }
                } else {
                    ForEach(SlashCommand.matches(commands.all, query)) { row($0) }
                }
            }
            .overlay {
                if commands.all.isEmpty {
                    ContentUnavailableView(
                        "Commands appear once you’re connected", systemImage: "chevron.left.forwardslash.chevron.right")
                } else if !query.isEmpty, SlashCommand.matches(commands.all, query).isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a command or skill"
            )
            .navigationTitle("Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(item: $filling) { c in CommandForm(command: c) { run(c, $0) } }
            .task { commands.refresh() }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
    }

    private func row(_ c: SlashCommand) -> some View {
        Button {
            Haptics.tap()
            if c.usage.isEmpty && c.options.isEmpty { run(c, "") } else { filling = c }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: c.symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(c.isSkill ? AnyShapeStyle(.indigo) : AnyShapeStyle(.tint))
                    .frame(width: 34, height: 34)
                    .background(.tint.opacity(0.12), in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.body.monospaced().weight(.medium))
                    if !c.summary.isEmpty {
                        Text(c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityElement(children: .combine)
    }

    private func run(_ c: SlashCommand, _ rest: String) {
        dismiss()
        store.send(text: rest.isEmpty ? c.name : c.name + " " + rest)
    }
}

private struct CommandForm: View {
    let command: SlashCommand
    let run: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if !command.summary.isEmpty { Section { Text(command.summary).foregroundStyle(.secondary) } }
                if !command.options.isEmpty {
                    Section("Choose") {
                        ForEach(command.options, id: \.self) { o in
                            Button(o) { finish(o) }.tint(.primary)
                        }
                    }
                }
                Section {
                    TextField("Optional", text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($focused)
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("What to add to the command")
                } header: {
                    Text("Or add")
                } footer: {
                    if !command.usage.isEmpty { Text(command.usage).font(.footnote.monospaced()) }
                }
            }
            .navigationTitle(command.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Run") { finish(text) } }
            }
            .onAppear { if command.options.isEmpty { focused = true } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
    }

    private func finish(_ t: String) {
        dismiss()
        run(t.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
