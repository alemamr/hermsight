import HermsightKit
import SwiftUI

/// A page Hermes made, running. It can reach only its own files on the computer (see PageRoom), so what it wants
/// beyond that is asked here, in the app's own words.
struct PageScreen: View {
    let room: PageRoom
    /// Shows the page's words instead, when it can't run.
    let readInstead: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var shown: PageRoom.Asking?
    @State private var typed = ""
    @State private var hidden = false
    @State private var problem: String?

    var body: some View {
        Group {
            if let problem {
                stuck("The page couldn’t be opened", problem)
            } else if room.stopped {
                stuck("The page stopped", "It may have needed more memory than this iPhone could give it.")
            } else if room.run > 0 {
                PageRoomView(room).id(room.run).ignoresSafeArea(edges: .bottom)
                    .overlay { if !room.isReady { ProgressView() } }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) { if !hidden, !room.refused.isEmpty { missing } }
        .task { if room.run == 0 { await open() } }
        .onChange(of: room.asking?.id) { _, id in
            guard id != nil else { return }
            // Two questions in a row: the first has to leave the screen before the next can be shown.
            Task {
                try? await Task.sleep(for: .milliseconds(shown == nil ? 50 : 500))
                typed = if case .ask(_, let given) = room.asking?.question { given } else { "" }
                shown = room.asking
            }
        }
        .alert(title, isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } }), presenting: shown) {
            buttons($0)
        } message: {
            Text(message($0))
        }
    }

    private func open(libraries: Bool = false) async {
        problem = nil
        do { try await room.open(libraries: libraries) } catch { problem = error.friendly }
    }

    private func stuck(_ title: String, _ text: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(text)
        } actions: {
            Button("Start again") { Task { await open(libraries: room.usesLibraries) } }.buttonStyle(.borderedProminent)
            Button("Read its words instead", action: readInstead)
        }
    }

    /// What the page asked for and didn't get. Without a word about it, a page that needs a library just looks broken.
    private var missing: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if room.wanted.isEmpty {
                    Text("Some parts were left out").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text("They come from \(room.refused.formatted(.list(type: .and))).").foregroundStyle(.secondary)
                } else {
                    Text("This page needs parts from the internet").font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        "They come from \(room.wanted.formatted(.list(type: .and))), which would see this iPhone’s internet address."
                    ).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !room.wanted.isEmpty {
                Button("Load them") { Task { await open(libraries: true) } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
            Button("Hide", systemImage: "xmark") { hidden = true }
                .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(minWidth: 44, minHeight: 44)
        }
        .padding(.leading, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    // MARK: Questions

    private var title: String {
        switch shown?.question {
        case .leave(let u): "Open \(u.host() ?? "this link") in your browser?"
        case .send: "Put this in a message to Hermes?"
        default: "The page says"
        }
    }

    private func message(_ a: PageRoom.Asking) -> String {
        switch a.question {
        case .say(let s), .confirm(let s), .ask(let s, _), .send(let s): String(s.prefix(1200))
        case .leave(let u): String(u.absoluteString.prefix(300))
        }
    }

    @ViewBuilder private func buttons(_ a: PageRoom.Asking) -> some View {
        switch a.question {
        case .say: Button("OK") { room.answer("") }
        case .confirm:
            Button("OK") { room.answer("") }
            Button("Cancel", role: .cancel) { room.answer(nil) }
        case .ask:
            TextField("Answer", text: $typed)
            Button("OK") { room.answer(typed) }
            Button("Cancel", role: .cancel) { room.answer(nil) }
        case .leave(let u):
            Button("Open") {
                room.answer("")
                openURL(u)
            }
            Button("Stay", role: .cancel) { room.answer(nil) }
        case .send(let s):
            Button("Put it in") {
                room.answer("")
                say(s)
            }
            Button("Cancel", role: .cancel) { room.answer(nil) }
        }
    }

    /// Fills in the message of the chat the page was opened from. Sending it stays with the person.
    private func say(_ s: String) {
        if let id = app.visibleChat {
            let c = app.chat(id)
            c.draft = c.draft.isEmpty ? s : c.draft + "\n" + s
        } else {
            app.newChat(draft: s)
        }
        dismiss()
    }
}
