import HermsightKit
import SwiftUI

/// Setting up one channel, a step at a time: what it is for, what to do on the other service, then one thing
/// to paste per step. Keys go from here to the person's own Hermes and are never kept on the phone.
struct ChannelSetup: View {
    let channel: ChannelRow
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var values: [String: String] = [:]
    @State private var busy = false
    @State private var problem: String?
    @State private var more = false
    @State private var detail: Set<String> = []
    @State private var pairing: TelegramPairing?
    @State private var bot: String?

    private var guide: ChannelGuide { .of(channel.id, summary: channel.summary) }
    private var given: [String: String] {
        values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
    }
    private var ready: Bool {
        channel.needed.allSatisfy { $0.isSet || given[$0.name] != nil } && (!given.isEmpty || !channel.enabled)
    }
    /// Telegram can make the bot itself, as long as nothing is set up yet.
    private var quick: Bool { channel.id == "telegram" && !channel.configured }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Glyph(
                            symbol: UIImage(systemName: guide.symbol) == nil ? "bubble.left.fill" : guide.symbol,
                            tint: Color(board: guide.accent))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(guide.what.isEmpty ? channel.name : guide.what).font(.body.weight(.medium))
                            if !channel.problem.isEmpty {
                                Text(channel.problem).font(.footnote).foregroundStyle(.red)
                            } else if channel.state == "connected" {
                                Label("Connected", systemImage: "checkmark.circle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
                if quick { telegram }
                if !guide.before.isEmpty {
                    Section {
                        ForEach(Array(guide.before.enumerated()), id: \.offset) { n, line in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(n + 1)")
                                    .font(.footnote.bold().monospacedDigit())
                                    .foregroundStyle(.tint)
                                    .frame(minWidth: 16)
                                Text(line).font(.subheadline)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        if let page = channel.needed.first?.page ?? channel.keys.compactMap(\.page).first {
                            Button("Open \(page.host() ?? "the website")", systemImage: "arrow.up.right.square") {
                                openURL(page)
                            }
                        }
                    } header: {
                        Text(quick ? "Or do it by hand" : guide.onComputer ? "How to connect it" : "Before you start")
                    }
                }
                if !guide.onComputer || channel.configured {
                    ForEach(Array(channel.needed.enumerated()), id: \.element.id) { n, k in
                        Section {
                            entry(k)
                        } header: {
                            Text(
                                channel.needed.count > 1
                                    ? "Step \(n + 1) of \(channel.needed.count): \(Wording.field(k.label, channel: channel.id))"
                                    : Wording.field(k.label, channel: channel.id)
                            )
                            .textCase(nil)
                        } footer: {
                            hint(k)
                        }
                    }
                    if !channel.people.isEmpty {
                        Section {
                            ForEach(channel.people) { entry($0, labelled: true) }
                        } header: {
                            Text("Who may talk to it").textCase(nil)
                        } footer: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Only the people listed here get an answer. Put a comma between them.")
                                if let k = channel.people.first { hint(k) }
                            }
                        }
                    }
                    if !channel.extras.isEmpty {
                        Section {
                            DisclosureGroup("More options", isExpanded: $more) {
                                ForEach(channel.extras) { k in
                                    VStack(alignment: .leading, spacing: 4) {
                                        entry(k, labelled: true)
                                        hint(k)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        } footer: {
                            Text("Most people never change these.")
                        }
                    }
                    if let problem { Section { Text(problem).foregroundStyle(.red) } }
                    Section {
                        if busy {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Button(channel.configured ? "Save changes" : "Connect \(channel.name)") {
                                Task { await save() }
                            }
                            .frame(maxWidth: .infinity)
                            .disabled(!ready || app.api == nil)
                        }
                    } footer: {
                        Text(
                            "What you paste goes to your Hermes only. Nothing is kept on this iPhone. The channel starts working after Hermes restarts."
                        )
                    }
                }
                if let help = channel.help {
                    Section { Button("Read Hermes’s full guide", systemImage: "book") { openURL(help) } }
                }
            }
            .navigationTitle(channel.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .interactiveDismissDisabled(busy || !given.isEmpty)
        }
        .task(id: pairing?.id) { await wait() }
        .onDisappear {
            // A setup nobody is waiting for would block the next try.
            if let p = pairing, bot == nil, let api = app.api { Task { try? await api.cancelTelegram(p.id) } }
        }
    }

    // MARK: One thing to paste

    private func entry(_ k: KeyField, labelled: Bool = false) -> some View {
        let text = Binding(get: { values[k.name] ?? "" }, set: { values[k.name] = $0 })
        let label = Wording.field(k.label, channel: channel.id)
        let prompt = k.isSet ? "Saved. Type to replace" : labelled ? label : k.secret ? "Paste it here" : "Type it here"
        return HStack(spacing: 8) {
            Group {
                if k.secret {
                    SecureField(prompt, text: text)
                } else {
                    TextField(prompt, text: text, axis: .vertical).lineLimit(1...3)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(label)
            if (values[k.name] ?? "").isEmpty {
                PasteButton(payloadType: String.self) { found in
                    if let s = found.first { values[k.name] = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .accessibilityLabel("Paste \(label)")
            } else if k.isSet || !k.secret {
                EmptyView()
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            }
        }
    }

    /// Hermes's own explanation of where a value comes from, with the page to get it.
    @ViewBuilder private func hint(_ k: KeyField) -> some View {
        let words = k.steps.isEmpty ? k.help : k.steps
        VStack(alignment: .leading, spacing: 6) {
            if !words.isEmpty { Text(Inline.render(words)) }
            // Hermes's longer note, such as the exact permissions to tick, for whoever wants it.
            if !k.steps.isEmpty, !k.help.isEmpty, k.help != k.steps {
                if detail.contains(k.name) { Text(Inline.render(k.help)) }
                Button(detail.contains(k.name) ? "Hide the details" : "Show the details") {
                    if !detail.insert(k.name).inserted { detail.remove(k.name) }
                }
                .font(.footnote)
            }
            if let page = k.page, guide.before.isEmpty || k.page != channel.needed.first?.page {
                Button("Get it at \(page.host() ?? "the website")") { openURL(page) }.font(.footnote)
            }
        }
    }

    private func save() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.setChannel(channel.id, on: true, keys: given)
            values = [:]
            app.toast("\(channel.name) is saved. It starts after Hermes restarts.")
            done()
            dismiss()
        } catch { if !error.isCancellation { problem = error.friendly } }
    }

    // MARK: Telegram's quick way

    private var telegram: some View {
        Section {
            if let bot {
                Label(
                    bot.isEmpty ? "Your bot is ready" : "Your bot is ready: @\(bot)",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
                Text("Hermes is restarting to switch it on. Then say hello to your bot in Telegram.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let pairing {
                Button("Open Telegram and press Start", systemImage: "paperplane.fill") { openURL(pairing.link) }
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Waiting for you to press Start…").font(.subheadline).foregroundStyle(.secondary)
                }
            } else if busy {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Button("Make my bot for me", systemImage: "wand.and.stars") { Task { await begin() } }
                    .disabled(app.api == nil)
            }
        } header: {
            Text("The quick way")
        } footer: {
            Text(
                "Telegram opens, you press Start, and the bot is yours. Only you may talk to it. Hermes makes the bot through Nous Research’s setup service and then restarts for a few seconds. To leave that service out, do it by hand below."
            )
        }
    }

    private func begin() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            guard let p = try await api.startTelegram() else {
                problem = "Hermes didn’t return a Telegram link. Do it by hand below."
                return
            }
            pairing = p
            openURL(p.link)
        } catch { if !error.isCancellation { problem = error.friendly } }
    }

    /// Asks Hermes every two seconds whether Start was pressed, for as long as this screen is open.
    private func wait() async {
        guard let p = pairing, bot == nil, let api = app.api else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(2))
                guard let ready = try await api.telegramReady(p.id) else { continue }
                guard let owner = ready.owner, !owner.isEmpty else {
                    problem = "Telegram didn’t say which account is yours. Do it by hand below."
                    pairing = nil
                    return
                }
                try await api.finishTelegram(p.id, owner: owner)
                bot = ready.bot
                done()
                return
            } catch {
                if error.isCancellation { return }
                problem = error.friendly
                pairing = nil
                return
            }
        }
    }
}
