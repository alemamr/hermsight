import Foundation

/// Answers an approval from an alert or the Lock Screen card, with the app in the background.
///
/// iOS closes an app's connections while it sleeps and doesn't say so. Woken for one button, the app would find a
/// connection that looks open, send into it, and wait out one timeout after another until iOS put it back to sleep.
/// So the answer starts on a new connection, and each step that goes unanswered starts another.
public enum AlertAnswer {
    static func words(_ e: Error) -> String { (e as? LocalizedError)?.errorDescription ?? e.localizedDescription }

    public struct Failed: Error, Sendable {
        public var step: String, why: String
    }

    /// Every step is said to `note`, so a failure on a real iPhone can be read afterwards on the computer.
    public static func send(
        _ socket: GatewaySocket, session: String, prompt: String, generation: Int, choice: String,
        fresh: Bool = true, budget: TimeInterval = 25, retries: Bool = true,
        note: @Sendable (String) async -> Void = { _ in }
    ) async throws {
        let end = Date(timeIntervalSinceNow: budget)
        if fresh {
            await note("connect: starting a new connection")
            await socket.restart()
        }
        var last: Error = HermesError.closed
        var tries = 0
        while Date.now < end {
            tries += 1
            while await !socket.isOnline, Date.now < end { try? await Task.sleep(for: .milliseconds(100)) }
            guard await socket.isOnline else { break }
            await note("connect: online (try \(tries))")
            do {
                // Hermes only takes an answer from a client that has joined the chat.
                _ = try await socket.call(
                    "session.resume", ["session_id": .string(session), "omit_messages": true], timeout: 6)
                await note("resume: joined the chat")
                _ = try await socket.call(
                    "approval.respond",
                    [
                        "session_id": .string(session), "execution_generation": .number(Double(generation)),
                        "prompt_id": .string(prompt), "choice": .string(choice),
                    ], timeout: 6)
                await note("respond: Hermes took the answer")
                return
            } catch let e as HermesError where e.isRetryable {
                last = e
                await note("retry: \(words(e))")
                // With the app open, a chat may be streaming on this connection: it is never pulled down from here.
                if retries, fresh { await socket.restart() }
                try? await Task.sleep(for: .milliseconds(300))
            } catch {
                await note("refused: \(words(error))")
                throw Failed(step: "respond", why: words(error))
            }
        }
        await note("gave up: \(words(last))")
        throw Failed(step: "connect", why: words(last))
    }
}
