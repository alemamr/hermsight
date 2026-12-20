import HermsightKit
import SwiftUI

struct AutomationsView: View {
    @Environment(AppModel.self) private var app
    @Environment(AutomationsModel.self) private var model
    @State private var editing: Draft?
    @State private var renaming: CronJob?
    struct Draft: Identifiable {
        var id = UUID()
        var jobID: String?, name = "", prompt = "", schedule = "0 8 * * *"
    }

    var body: some View {
        @Bindable var router = app.router
        NavigationStack(path: $router.automationPath) {
            List {
                Section {
                    NavigationLink {
                        PlaybooksList()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Playbooks")
                                Text("Tasks you run again and again")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "bolt.fill")
                        }
                    }
                    NavigationLink {
                        BlueprintsView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Ready-made")
                                Text("Briefings, reminders and price watches")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "sparkles")
                        }
                    }
                }
                let active = model.jobs.filter { !$0.isPaused }
                let paused = model.jobs.filter(\.isPaused)
                if !active.isEmpty { Section("Active") { ForEach(active) { row($0) } } }
                if !paused.isEmpty { Section("Paused") { ForEach(paused) { row($0) } } }
            }
            .overlay {
                if model.jobs.isEmpty {
                    if model.isLoading {
                        ProgressView()
                    } else if let e = model.error {
                        ContentUnavailableView {
                            Label("Couldn’t load automations", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(e)
                        } actions: {
                            Button("Try again") { Task { await model.refresh() } }
                        }
                    } else {
                        ContentUnavailableView {
                            Label("No automations", systemImage: "clock.arrow.2.circlepath")
                        } description: {
                            Text("Have Hermes do something on a schedule, even while your phone is off.")
                        } actions: {
                            Button("New automation") { editing = Draft() }.buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            .id(app.pro.namesVersion)
            .navigationTitle("Automations")
            .safeAreaInset(edge: .bottom, spacing: 0) { ConnectionBar() }
            .refreshable { await model.refresh() }
            .task { await model.refresh() }
            .toolbar { Button("New automation", systemImage: "plus") { editing = Draft() } }
            .navigationDestination(for: CronJob.self) {
                AutomationDetail(
                    id: $0.id,
                    edit: { j in editing = Draft(jobID: j.id, name: j.name, prompt: j.prompt, schedule: j.schedule) })
            }
            .sheet(item: $editing) { AutomationEditor(draft: $0) }
            .modifier(
                JobRenameAlert(
                    job: renaming?.name ?? "",
                    asking: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })))
        }
    }

    private func row(_ j: CronJob) -> some View {
        NavigationLink(value: j) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(j.displayName).font(.headline).lineLimit(1)
                    if j.isRunning || model.busy.contains(j.id) { ProgressView().controlSize(.mini) }
                    if j.failing && !j.isPaused {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel("Failing")
                    }
                }
                Text(j.line())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let f = j.failure, !j.isPaused {
                    Text(f.line).font(.subheadline).foregroundStyle(.red).lineLimit(2)
                }
            }
        }
        // What can be done with a job, without opening it.
        .contextMenu {
            Button("Run now", systemImage: "play.fill") { Task { await model.run(j) } }
            Button(j.isPaused ? "Resume" : "Pause", systemImage: j.isPaused ? "play" : "pause") {
                Task { await model.toggle(j) }
            }
            if let f = j.failure {
                Button("Ask Hermes to fix it", systemImage: "wrench.and.screwdriver") {
                    app.newChat(draft: f.prompt(job: j.displayName), send: true).titleOverride =
                        "Fix “\(j.displayName)”"
                }
            }
            Button("Rename", systemImage: "pencil") { renaming = j }
            if PlainName.chosenName(for: j.name) != nil {
                Button("Use the automatic name", systemImage: "arrow.uturn.backward") {
                    app.pro.rename(job: j.name, to: "")
                }
            }
            Button("Edit", systemImage: "slider.horizontal.3") {
                editing = Draft(jobID: j.id, name: j.name, prompt: j.prompt, schedule: j.schedule)
            }
        }
        .swipeActions(edge: .leading) {
            Button("Run", systemImage: "play.fill") { Task { await model.run(j) } }.tint(.green)
        }
        .swipeActions(edge: .trailing) {
            Button(j.isPaused ? "Resume" : "Pause", systemImage: j.isPaused ? "play" : "pause") {
                Task { await model.toggle(j) }
            }.tint(.orange)
        }
    }
}

private struct AutomationDetail: View {
    let id: String
    let edit: (CronJob) -> Void
    @Environment(AppModel.self) private var app
    @Environment(AutomationsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var runs: [CronRun] = []
    @State private var deleting = false
    @State private var boarding: BoardIdeas.Idea?
    var body: some View {
        List {
            if let j = model.jobs.first(where: { $0.id == id }) {
                Section {
                    LabeledContent("Schedule", value: j.scheduleText)
                    if let n = j.nextRun, !j.isPaused {
                        LabeledContent("Next run", value: n.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let l = j.lastRun {
                        LabeledContent("Last run", value: l.formatted(date: .abbreviated, time: .shortened))
                    }
                    Toggle("Active", isOn: Binding(get: { !j.isPaused }, set: { _ in Task { await model.toggle(j) } }))
                    AlertModePicker(job: j) { Text("Alerts") }
                }
                if let skip = j.skipped(by: runs) {
                    // A slot that passed while the computer was asleep: no chat, so say what happened here.
                    Section {
                        Label {
                            Text(skip.sentence())
                        } icon: {
                            Image(systemName: "moon.zzz.fill").foregroundStyle(.orange)
                        }
                        Button("Run it now", systemImage: "play.fill") {
                            Task {
                                await model.run(j)
                                await load()
                            }
                        }
                    } footer: {
                        Text("Keep your computer awake and Hermes running so it runs on time.")
                    }
                }
                if let f = j.failure {
                    Section("Last problem") {
                        FailureCard(name: j.displayName, failure: f, outlook: j.outlook()) {
                            Task {
                                await model.run(j)
                                await load()
                            }
                        }
                        .listRowInsets(.init())
                        .listRowBackground(Color.clear)
                    }
                }
                Section("What it does") { Text(j.prompt).font(.subheadline).textSelection(.enabled) }
                Section {
                    LabeledContent("Shown as", value: j.displayName).renames(job: j.name)
                    if j.displayName != j.name {
                        LabeledContent("Name on your computer", value: j.name).font(.subheadline)
                    }
                } footer: {
                    Text(
                        "Touch and hold “Shown as” to call it something else. The automation on your computer is not changed."
                    )
                }
                Section("Recent runs") {
                    let shown = j.skipped(by: runs)?.id
                    ForEach(runs) { r in
                        RunRow(run: r, explains: r.id != shown) { if let s = r.sessionID { app.openChat(s) } }
                    }
                    if runs.isEmpty { Text("No runs yet").foregroundStyle(.secondary) }
                }
                Section {
                    Button("Run now", systemImage: "play.fill") {
                        Task {
                            await model.run(j)
                            await load()
                        }
                    }
                    Button("Edit", systemImage: "pencil") { edit(j) }
                    // Offered for any job without a board, whether or not the suggestion was turned down.
                    if let idea = BoardIdeas.ideas(jobs: model.jobs, dismissed: []).first(where: { $0.id == j.id }) {
                        Button("Make a board from this", systemImage: "square.grid.2x2") { boarding = idea }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
                }
                .confirmationDialog("Delete “\(j.displayName)”?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        Task {
                            await model.delete(j)
                            dismiss()
                        }
                    }
                } message: {
                    Text("It stops running. Past results stay in your chats.")
                }
            }
        }
        .id(app.pro.namesVersion)
        .navigationTitle(model.jobs.first { $0.id == id }?.displayName ?? "Automation")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $boarding) { BoardFromJob(idea: $0) }
        .refreshable {
            await model.refresh()
            await load()
        }
    }

    private func load() async {
        if app.isDemo { return runs = DemoData.runs(for: id) }
        if let api = app.api, let r = try? await api.cronRuns(id) { runs = r }
    }
}

/// One run: how it went and when. Only a run that had a chat opens one; a skipped slot or a script's run is read here.
private struct RunRow: View {
    let run: CronRun
    /// Whether to say why a skipped slot was skipped. The newest one already says it above the list.
    var explains = true
    let open: () -> Void

    var body: some View {
        if run.opensChat {
            Button(action: open) { content }.tint(.primary)
        } else {
            content
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            mark
            VStack(alignment: .leading, spacing: 2) {
                Text(run.headline)
                let more = run.isMissed ? (explains ? run.sentence() : "") : run.detail
                if !more.isEmpty {
                    Text(more).font(.subheadline).foregroundStyle(.secondary).lineLimit(run.isMissed ? nil : 3)
                }
            }
            Spacer(minLength: 8)
            if !(run.isMissed && explains) {
                Ticking { Text(run.time()).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var mark: some View {
        switch run.outcome {
        case .running: ProgressView().controlSize(.mini)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .stopped: Image(systemName: "stop.circle").foregroundStyle(.secondary)
        case .ran: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
        case .missed(_, .caughtUp): Image(systemName: "arrow.clockwise.circle").foregroundStyle(.secondary)
        case .missed: Image(systemName: "moon.zzz.fill").foregroundStyle(.orange)
        }
    }
}

private struct AutomationEditor: View {
    @State var draft: AutomationsView.Draft
    @Environment(AutomationsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    init(draft: AutomationsView.Draft) { _draft = State(initialValue: draft) }
    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Morning brief", text: $draft.name) }
                Section {
                    TextField(
                        "Summarize my calendar, the weather and anything urgent", text: $draft.prompt, axis: .vertical
                    ).lineLimit(4...12)
                } header: {
                    Text("What should Hermes do?")
                }
                Section("When") { SchedulePicker(schedule: $draft.schedule, allowNever: false) }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle(draft.jobID == nil ? "New automation" : "Edit automation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            busy = true
                            error = nil
                            defer { busy = false }
                            do {
                                try await model.save(
                                    id: draft.jobID, name: draft.name, prompt: draft.prompt, schedule: draft.schedule)
                                dismiss()
                            } catch { self.error = error.friendly }
                        }
                    }
                    .disabled(busy || draft.name.isEmpty || draft.prompt.isEmpty || draft.schedule.isEmpty)
                }
            }
        }
    }
}

struct SchedulePicker: View {
    @Binding var schedule: String
    let allowNever: Bool
    @State private var mode: SchedulePreset = .daily
    @State private var time = Calendar.current.date(from: DateComponents(hour: 8)) ?? .now
    @State private var weekday = 1
    @State private var custom = ""
    @State private var ready = false

    var body: some View {
        Picker("Repeat", selection: $mode) {
            ForEach(SchedulePreset.allCases.filter { allowNever || $0 != .never }) { Text($0.title).tag($0) }
        }
        .onAppear {
            if !ready {
                read()
                ready = true
            }
        }
        .onChange(of: [mode.rawValue, "\(time.timeIntervalSince1970)", "\(weekday)", custom]) { if ready { write() } }
        .onChange(of: schedule) { _, s in if !SchedulePreset.same(s, text) { read() } }
        if mode.hasTime {
            DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
        }
        if mode == .weekly {
            Picker("Day", selection: $weekday) {
                ForEach(0..<7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0]).tag($0) }
            }
        }
        if mode == .custom {
            TextField("every 2h, or weekdays at 9am", text: $custom)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !custom.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(ScheduleWords.describe(custom)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var text: String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        return mode.schedule(hour: c.hour ?? 8, minute: c.minute ?? 0, weekday: weekday, custom: custom)
    }

    /// Leaves a schedule that already says the same thing as it was, so saving an hourly job keeps its own line.
    private func write() { if schedule != text, !SchedulePreset.same(schedule, text) { schedule = text } }
    private func read() {
        let r = SchedulePreset.read(schedule)
        mode = r.preset == .never && !allowNever ? .daily : r.preset
        if let h = r.hour, let m = r.minute {
            time = Calendar.current.date(from: DateComponents(hour: h, minute: m)) ?? time
        }
        if let d = r.weekday { weekday = d }
        // Choosing Custom starts from the schedule it has.
        if !schedule.isEmpty { custom = schedule }
    }
}
