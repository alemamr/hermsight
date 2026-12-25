import Foundation

/// Every event Hermes's gateway can send, and what the app does with it. Hermes lists its events in
/// tui_gateway/contracts/events.py; a test reads that list and fails when one is missing here, so a new kind of
/// event is decided on instead of falling through to a guess.
public enum GatewayEvents {
    /// Shown in the chat, or used to say how it stands.
    public static let shown: Set<String> = [
        "message.start", "message.delta", "message.interim", "message.complete", "thinking.delta", "reasoning.delta",
        "reasoning.available", "tool.generating", "tool.start", "tool.progress", "tool.output_risk", "tool.complete",
        "todo.updated", "status.update", "notification.show", "notice", "agent.print", "error", "approval.request",
        "clarify.request", "sudo.request", "secret.request", "approval.settled", "clarify.settled",
        "approval.cancelled",
        "request.cancel",
        "subagent.spawn_requested", "subagent.start", "subagent.progress", "subagent.thinking", "subagent.tool",
        "subagent.complete", "subagent.text", "moa.progress", "moa.phase", "moa.aggregating", "moa.reference",
        "session.info", "session.usage", "session.title", "session.control.update", "session.resume_progress",
        "session.reclaimed", "review.summary", "btw.complete", "background.complete", "browser.progress",
        "plugin.card", "free_tier.challenge", "billing.step_up.verification", "connection.request",
        "gateway.ready", "agent.step",
    ]

    /// Not shown, and why: each is for Hermes's own desktop window or says nothing a phone can act on.
    public static let ignored: [String: String] = [
        "notification.clear": "takes back a desktop toast; the chat keeps what it said",
        "connection.update": "the connected apps list is read when that screen opens",
        "terminal.close": "the desktop's terminal pane",
        "agent.terminal.output": "the desktop's terminal pane; a step's output comes with the step",
        "voice.partial": "the desktop's microphone", "voice.status": "the desktop's microphone",
        "voice.transcript": "the desktop's microphone", "voice.interrupted": "the desktop's microphone",
        "wake.detected": "the desktop's wake word",
        "provider.auth.changed": "a sign-in at an AI provider went stale or came back; a task that needs it says so",
        "pet.changed": "the desktop pet", "pet.generate.progress": "the desktop pet",
        "pet.hatch.progress": "the desktop pet",
        "preview.close": "the desktop's preview pane", "preview.restart.complete": "the desktop's preview pane",
        "preview.restart.progress": "the desktop's preview pane",
        "pane.reveal": "the desktop's layout", "skin.changed": "the desktop's theme", "tip.show": "desktop tips",
        "onboarding.ended": "the desktop's first run", "setup.ready": "the desktop's first run",
        "reaction": "a desktop animation", "message.reaction": "a desktop animation",
        "prompt.suggestion": "ghost text for the desktop's composer",
        "groups.changed": "read again when the list opens", "pairing.changed": "read again when the list opens",
        "platforms.changed": "read again when the list opens", "projects.changed": "read again when the list opens",
        "skills.changed": "read again when the list opens", "model_catalog.changed": "read again when the list opens",
        "bot_relay.outbox.pending": "the desktop's relay bot",
        "cron.changed": "automations are read again when that screen opens",
        "sessions.changed": "the chat list is read again on its own schedule",
        "preview.open": "the desktop's preview pane",
        "shutdown.ack": "the gateway answering a shutdown", "control.error": "answered on the call that caused it",
    ]

    public static func isKnown(_ type: String) -> Bool { shown.contains(type) || ignored[type] != nil }
}
