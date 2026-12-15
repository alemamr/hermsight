import Foundation

/// Something shared to Hermes from another app. Saved before it is sent, with fixed ids, so the share sheet and the app
/// can both try to deliver it and Hermes still only sees it once.
public struct Capture: Codable, Identifiable, Sendable, Hashable {
    public struct File: Codable, Sendable, Hashable {
        public var name: String, mime: String, file: String
        public init(name: String, mime: String, file: String) {
            self.name = name
            self.mime = mime
            self.file = file
        }
    }
    public var id: String, steps: [String], stepIDs: [String], files: [File], title: String, createdAt: Date
    public init(steps: [String], files: [File] = [], title: String = "") {
        id = UUID().uuidString.lowercased()
        self.steps = steps
        stepIDs = steps.map { _ in UUID().uuidString.lowercased() }
        self.files = files
        self.title = title
        createdAt = .now
    }

    /// Same name the app uses for a chat it hasn't created yet.
    public var chatID: String { "new-" + id }
    public var requestID: String { "hermsight-" + chatID }
}

/// The way to this phone's Hermes for the share sheet: an access token that can't be renewed from there,
/// because renewing in two places at once would sign the person out.
public struct SharePass: Codable, Sendable {
    public var base: URL, tokens: HermesTokens
    public init(base: URL, tokens: HermesTokens) {
        self.base = base
        self.tokens = tokens
        self.tokens.refreshToken = ""
    }

    public var usable: Bool { !tokens.needsRefresh() }
}

public enum CaptureSender {
    /// Throws unless every step was accepted.
    public static func send(
        _ c: Capture, pass: SharePass, seconds: Double = 12, data: @Sendable (Capture.File) -> Data?
    ) async throws {
        let api = HermesAPI(base: pass.base, store: MemoryTokenStore(pass.tokens))
        let socket = GatewaySocket(api: api)
        await socket.start()
        let online = await withTaskGroup(of: Bool.self) { g in
            g.addTask {
                for await m in socket.messages {
                    if case .state(let s) = m {
                        if s == .online { return true }
                        if s == .signInRequired { return false }
                    }
                }
                return false
            }
            g.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return false
            }
            let r = await g.next() ?? false
            g.cancelAll()
            return r
        }
        do {
            guard online else { throw HermesError.closed }
            let snap = try await socket.call("session.create", ["source": "gui", "request_id": .string(c.requestID)])
            guard let sid = snap["session_id"].string else { throw HermesError.closed }
            var images: [JSONValue] = []
            var refs: [String] = []
            for f in c.files {
                guard let d = data(f) else { throw HermesError.http(0, "“\(f.name)” could not be read.") }
                if f.mime.hasPrefix("image/") {
                    let r = try await socket.call(
                        "image.attach_bytes",
                        [
                            "session_id": .string(sid), "content_base64": .string(d.base64EncodedString()),
                            "filename": .string(f.name),
                        ], timeout: 60)
                    if let p = r["path"].string {
                        images.append(["path": .string(p), "mime": .string(r["mime"].string ?? f.mime)])
                    }
                } else {
                    let r = try await socket.call(
                        "file.attach",
                        [
                            "session_id": .string(sid), "name": .string(f.name),
                            "data_url": .string("data:\(f.mime);base64,\(d.base64EncodedString())"),
                        ], timeout: 60)
                    if let t = r["ref_text"].string { refs.append(t) }
                }
            }
            for (i, s) in c.steps.enumerated() {
                let text = i == 0 ? ([s] + refs).filter { !$0.isEmpty }.joined(separator: "\n\n") : s
                var p: [String: JSONValue] = [
                    "session_id": .string(sid), "input_id": .string(c.stepIDs[i]), "clarify_batch": true,
                    "text": .string(text),
                ]
                if i == 0, !images.isEmpty { p["attachments"] = .array(images) }
                do { try await socket.call("prompt.submit", .object(p), timeout: 20) } catch let e as HermesError
                    where e.alreadyDelivered
                {}
            }
        } catch {
            await socket.stop()
            throw error
        }
        await socket.stop()
    }
}
