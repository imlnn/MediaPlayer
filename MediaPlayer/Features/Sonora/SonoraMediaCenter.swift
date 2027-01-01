#if os(iOS) || os(macOS)
import AVFoundation
import Foundation
import MediaPlayer

@MainActor
final class SonoraMediaCenter: SonoraSystemPlayback {
#if os(iOS)
    private var session: MPNowPlayingSession?
#endif
    private var center: MPNowPlayingInfoCenter?
    private var commands: MPRemoteCommandCenter?
    private var targets: [(command: MPRemoteCommand, token: Any, wasEnabled: Bool)] = []

    func begin(player: AVPlayer, send: @escaping SonoraCommandHandler) {
        end()
#if os(iOS)
        // Reuse a session across songs only while the same player owns it.
        if session?.players.first !== player { session = nil }
        let session = self.session ?? MPNowPlayingSession(players: [player])
        session.automaticallyPublishesNowPlayingInfo = false
        self.session = session
        center = session.nowPlayingInfoCenter
        let remote = session.remoteCommandCenter
#else
        center = .default()
        let remote = MPRemoteCommandCenter.shared()
#endif
        commands = remote
        bind(remote.playCommand, .play, send)
        bind(remote.pauseCommand, .pause, send)
        bind(remote.togglePlayPauseCommand, .toggle, send)
        bind(remote.nextTrackCommand, .next, send)
        bind(remote.previousTrackCommand, .previous, send)
        bind(remote.changePlaybackPositionCommand, nil, send)
#if os(iOS)
        session.becomeActiveIfPossible(completion: nil)
#endif
    }

    private func bind(_ command: MPRemoteCommand, _ action: SonoraRemoteCommand?, _ send: @escaping SonoraCommandHandler) {
        let token = Self.register(command, action, send)
        targets.append((command, token, command.isEnabled))
        command.isEnabled = true
    }

    // MediaPlayer can deliver events off the main thread. Copy only the value
    // we need before returning to the main actor that owns the queue.
    nonisolated private static func register(
        _ command: MPRemoteCommand, _ action: SonoraRemoteCommand?, _ send: @escaping SonoraCommandHandler
    ) -> Any {
        command.addTarget { event in
            let value: SonoraRemoteCommand
            if let action {
                value = action
            } else if let seek = event as? MPChangePlaybackPositionCommandEvent, seek.positionTime.isFinite {
                value = .seek(seek.positionTime)
            } else { return .commandFailed }
            Task { @MainActor in await send(value) }
            return .success
        }
    }

    func update(_ info: [String: Any], canAdvance: Bool) {
        commands?.nextTrackCommand.isEnabled = canAdvance
        center?.nowPlayingInfo = info
#if os(macOS)
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0
        center?.playbackState = rate > 0 ? .playing : .paused
#endif
    }

    func end() {
        for target in targets {
            target.command.removeTarget(target.token)
            target.command.isEnabled = target.wasEnabled
        }
        targets.removeAll()
        commands = nil
#if os(macOS)
        center?.playbackState = .stopped
#endif
        center?.nowPlayingInfo = nil
        center = nil
    }
}
#endif
