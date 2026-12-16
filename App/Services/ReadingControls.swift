import MediaPlayer

/// Pause, carry on and skip from the Lock Screen, Control Centre and headphones while a reply is read aloud.
/// It shows where the reading has reached and none of its words, since a locked phone is in public view.
enum ReadingControls {
    private static var targets: [(MPRemoteCommand, Any)] = []

    static func show(part: Int, of count: Int, paused: Bool) {
        if targets.isEmpty {
            let c = MPRemoteCommandCenter.shared()
            targets = [
                (c.playCommand, on(c.playCommand) { $0.resume() }),
                (c.pauseCommand, on(c.pauseCommand) { $0.pause() }),
                (c.togglePlayPauseCommand, on(c.togglePlayPauseCommand) { $0.toggle() }),
                (c.nextTrackCommand, on(c.nextTrackCommand) { $0.skip(1) }),
                (c.previousTrackCommand, on(c.previousTrackCommand) { $0.skip(-1) }),
            ]
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: String(localized: "Reading aloud"),
            MPMediaItemPropertyArtist: "Hermsight",
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : 1.0,
        ]
        if count > 1 { info[MPMediaItemPropertyArtist] = String(localized: "Paragraph \(part + 1) of \(count)") }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    static func hide() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // The system may call these away from the main thread, so the handler itself belongs to no actor.
    nonisolated private static func on(
        _ command: MPRemoteCommand, _ act: @escaping @MainActor @Sendable (Speaker) -> Void
    ) -> Any {
        command.isEnabled = true
        return command.addTarget { _ in
            Task { @MainActor in act(Speaker.shared) }
            return .success
        }
    }
}
