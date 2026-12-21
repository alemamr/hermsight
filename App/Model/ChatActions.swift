import Foundation
import HermsightKit

/// Everything a chat can be told to do besides answering: commands, how to send, and its settings.
extension ChatStore {
    // MARK: Commands

    /// Does what a "/command" says. False when the text is an ordinary message.
    func runCommand(_ text: String) -> Bool {
        let route = CommandRoute.of(text, known: app.commands.all)
        if case .message = route { return false }
        app.commands.used(String(text.prefix { !$0.isWhitespace }).lowercased())
        switch route {
        case .message: return false
        case .newChat(let t): app.newChat(draft: t)
        case .stop: Task { await stop() }
        case .retry: retryLast()
        case .undo(let n): Task { await undo(n) }
        case .compress(let focus): Task { await compress(focus) }
        case .rename(let t): rename(t)
        case .background(let t): Task { await side("prompt.background", t, "Working on it in the background") }
        case .aside(let t): Task { await side("prompt.btw", t, "Asked on the side") }
        case .steer(let t): Task { await steer(t) }
        case .queue(let t): send(text: t)
        case .model: app.router.chatPanel = .model
        case .activity: app.router.chatPanel = .activity
        case .help: app.router.chatPanel = .commands
        case .run(let t): Task { await execute(t) }
        }
        return true
    }

    /// Run by Hermes itself. The answer is shown in the chat.
    private func execute(_ text: String, depth: Int = 0) async {
        let item = "cmd-" + UUID().uuidString
        if depth == 0 { mutate { $0.addCommand(id: item, text) } }
        guard !app.isDemo else {
            mutate { $0.finishCommand(item, output: "Connected to your own Hermes, its answer appears here.") }
            return
        }
        do {
            let sid = try await ensureSession()
            guard let socket = app.socket else { throw HermesError.closed }
            let r = try await socket.call(
                "slash.exec", ["session_id": .string(sid), "command": .string(text)], timeout: 90)
            switch CommandResult(r, command: text) {
            case .output(let o):
                mutate { $0.finishCommand(item, output: o) }
                await readSettings()
            case .submit(let message, _):
                mutate { $0.remove(item) }
                send(steps: [message])
            case .fill(let t):
                mutate { $0.remove(item) }
                draft = t
            case .again(let target):
                mutate { $0.remove(item) }
                if depth < 3, !target.isEmpty { await execute(target, depth: depth + 1) }
            }
        } catch {
            let why =
                if case HermesError.rpc(_, "unsupported_command", _) = error {
                    "Hermes can’t run that one from here."
                } else { error.friendly }
            mutate { $0.finishCommand(item, output: why) }
        }
    }

    private func retryLast() {
        let last = transcript.items.last { if case .user = $0.content { true } else { false } }
        guard let last, case .user(let t, _, _) = last.content, !t.isEmpty else {
            app.toast("There’s nothing to send again")
            return
        }
        send(text: t)
    }

    func rename(_ t: String) {
        titleOverride = t
        if let s = sessionID { Task { await app.chats.rename(s, t) } }
    }

    // MARK: Ways to send

    /// Answers beside the conversation, without interrupting it.
    func side(_ method: String, _ text: String, _ done: String) async {
        guard !app.isDemo else {
            app.toast(done)
            return
        }
        do {
            let sid = try await ensureSession()
            guard let socket = app.socket else { throw HermesError.closed }
            try await socket.call(method, ["session_id": .string(sid), "text": .string(text)])
            app.toast(done)
        } catch { app.toast(error.friendly) }
    }

    func steer(_ text: String) async {
        guard let sid = sessionID, let socket = app.socket, transcript.isRunning else {
            send(text: text)
            return
        }
        do {
            let r = try await socket.call("session.steer", correction(sid, text))
            if r["status"].string == "rejected" { send(text: text) } else { app.toast("Added to the current task") }
        } catch { send(text: text) }
    }

    /// Stops what is running and does this instead, keeping what was learned so far.
    func redirect(_ text: String) async {
        guard let sid = sessionID, let socket = app.socket, transcript.isRunning else {
            send(text: text)
            return
        }
        do {
            let r = try await socket.call("session.redirect", correction(sid, text))
            if r["status"].string == "rejected" { send(text: text) } else { app.toast("Changed direction") }
        } catch { send(text: text) }
    }

    private func correction(_ sid: String, _ text: String) -> JSONValue {
        [
            "session_id": .string(sid), "execution_generation": .number(Double(transcript.generation)),
            "text": .string(text),
        ]
    }

    // MARK: Conversation

    private func change(_ operation: String, _ payload: JSONValue, timeout: Double = 30) async throws -> JSONValue {
        guard let sid = sessionID, let api = app.api, let socket = app.socket else { throw HermesError.closed }
        let v = try await api.call("GET", "/api/sessions/\(sid)/mutation-snapshot")
        var p: [String: JSONValue] = [
            "session_id": .string(sid), "request_id": .string(UUID().uuidString.lowercased()),
            "expected_revision": .number(Double(v["runtime_revision"].int ?? 0)), "operation": .string(operation),
            "payload": payload,
        ]
        if let g = v["runtime_generation"].int { p["expected_generation"] = .number(Double(g)) }
        return try await socket.call("session.mutate", .object(p), timeout: timeout)
    }

    /// Goes back to before one of the last things the person said.
    func undo(_ n: Int) async {
        guard !transcript.isRunning else {
            app.toast("Stop the task first")
            return
        }
        let said = transcript.items.filter { if case .user = $0.content { true } else { false } }
        guard said.count >= n, case .user(let text, _, _) = said[said.count - n].content else {
            app.toast("There’s nothing to undo")
            return
        }
        do {
            guard let row = try await rowID(back: n) else { throw HermesError.http(0, "That message can’t be undone.") }
            _ = try await change("rewind", ["target_message_id": .number(Double(row))])
            draft = text
            await reload()
            app.toast("Undone. The message is back in the box.")
        } catch { app.toast(error.friendly) }
    }

    private func rowID(back n: Int) async throws -> Int? {
        guard let sid = sessionID, let socket = app.socket else { return nil }
        let snap = try await socket.call(
            "session.resume", ["session_id": .string(sid), "display_projection": true], timeout: 60)
        let rows = (snap["display_messages"].array ?? []).filter { $0["role"].string == "user" }
        return rows.count >= n ? rows[rows.count - n]["row_id"].int : nil
    }

    func compress(_ focus: String) async {
        app.toast("Summarizing earlier messages…")
        do {
            _ = try await change("compress", focus.isEmpty ? [:] : ["focus": .string(focus)], timeout: 180)
            await reload()
            await readContext()
            app.toast("Done. There’s more room in this chat.")
        } catch { app.toast(error.friendly) }
    }

    func branch() async {
        do {
            let r = try await change("branch", [:], timeout: 60)
            guard let id = r["branched_session_id"].string else { throw HermesError.closed }
            app.chats.refreshSoon()
            app.openChat(id)
            app.toast("This is a copy. The original is untouched.")
        } catch { app.toast(error.friendly) }
    }

    // MARK: Settings

    func readSettings() async {
        guard let sid = sessionID, let socket = app.socket, app.connection == .online else { return }
        func value(_ key: String) async -> String? {
            try? await socket.call("config.get", ["session_id": .string(sid), "key": .string(key)])["value"].string
        }
        if let v = await value("show_reasoning") { showsThinking = v == "1" }
        if let v = await value("approvals.mode") { approvals = v }
    }

    func setThinking(_ on: Bool) async {
        let before = showsThinking
        showsThinking = on
        do {
            let sid = try await ensureSession()
            try await app.socket?.call(
                "config.set", ["session_id": .string(sid), "key": "show_reasoning", "value": on ? "1" : "0"])
        } catch {
            showsThinking = before
            app.toast(error.friendly)
        }
    }

    func setAllowAll(_ on: Bool) async {
        do {
            let sid = try await ensureSession()
            try await app.socket?.call(
                "config.set", ["session_id": .string(sid), "key": "yolo", "value": on ? "on" : "off"])
            mutate {
                $0.apply(GatewayEvent(type: "session.info", sessionID: sid, payload: ["yolo": .bool(on)]))
            }
            app.toast(on ? "Hermes won’t ask in this chat" : "Hermes asks before risky commands")
        } catch { app.toast(error.friendly) }
    }

    /// "manual" asks, "smart" asks only when it matters, "off" never asks. Applies to every chat.
    func setApprovals(_ mode: String) async {
        let before = approvals
        approvals = mode
        do {
            let sid = try await ensureSession()
            guard let socket = app.socket else { throw HermesError.closed }
            // Saved as a setting, which Hermes takes at any time. Its /approvals command is refused while any chat
            // is working, which is just when someone wants this changed.
            do {
                try await socket.call(
                    "config.set", ["session_id": .string(sid), "key": "approvals.mode", "value": .string(mode)])
            } catch HermesError.rpc {  // an older Hermes without the setting
                let r = try await socket.call(
                    "slash.exec", ["session_id": .string(sid), "command": .string("/approvals \(mode)")])
                if let said = r["output"].string, !said.contains(": \(mode)") {
                    throw HermesError.rpc(
                        code: 0, reason: "refused",
                        message: said.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            await readSettings()
            if approvals != mode {
                approvals = before
                app.toast("Hermes kept its earlier setting. Try again in a moment.")
            }
        } catch {
            approvals = before
            app.toast(error.friendly)
        }
    }

    func setEffort(_ level: String) async {
        do {
            let sid = try await ensureSession()
            try await app.socket?.call(
                "slash.exec", ["session_id": .string(sid), "command": .string("/reasoning \(level)")])
            mutate {
                $0.apply(
                    GatewayEvent(type: "session.info", sessionID: sid, payload: ["reasoning_effort": .string(level)]))
            }
        } catch { app.toast(error.friendly) }
    }

    func setFast(_ on: Bool) async {
        do {
            let sid = try await ensureSession()
            try await app.socket?.call(
                "config.set", ["session_id": .string(sid), "key": "service_tier", "value": on ? "fast" : "normal"])
        } catch { app.toast(error.friendly) }
    }

    // MARK: Behind the scenes

    /// Helpers, processes left running and how full the chat is.
    func readActivity() async {
        guard let sid = sessionID, let socket = app.socket, app.connection == .online else { return }
        let s: JSONValue = ["session_id": .string(sid)]
        await syncHelpers()
        if let v = try? await socket.call("process.list", s) {
            processes = (v["processes"].array ?? []).compactMap(ProcessRow.init)
        }
        await readContext()
    }

    func readContext() async {
        guard let sid = sessionID, let socket = app.socket else { return }
        if let v = try? await socket.call("session.context_breakdown", ["session_id": .string(sid)]) {
            context = ContextUse(v)
        }
    }

    func stopProcess(_ p: ProcessRow) async {
        guard let sid = sessionID, let socket = app.socket else { return }
        await app.attempt {
            try await socket.call("process.kill", ["session_id": .string(sid), "process_id": .string(p.id)])
        }
        await readActivity()
    }

    func stopHelper(_ a: AgentRun) async {
        guard let sid = sessionID, let socket = app.socket else { return }
        await app.attempt {
            try await socket.call("subagent.interrupt", ["session_id": .string(sid), "subagent_id": .string(a.id)])
        }
    }

    func tail(_ a: AgentRun) async -> String? {
        guard let sid = sessionID, let socket = app.socket else { return nil }
        let v = try? await socket.call(
            "subagent.tail", ["session_id": .string(sid), "subagent_id": .string(a.id)])
        return v?["text"].string
    }
}
