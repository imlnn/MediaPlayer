#if os(iOS) || os(macOS)
import AVFoundation
import Foundation
import MediaPlayer
import SonoraKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

enum SonoraRemoteCommand: Sendable {
    case play, pause, toggle, previous, next
    case seek(TimeInterval)
}

typealias SonoraCommandHandler = @MainActor @Sendable (SonoraRemoteCommand) async -> Void

@MainActor
protocol SonoraSystemPlayback: AnyObject {
    func begin(player: AVPlayer, send: @escaping SonoraCommandHandler)
    func update(_ info: [String: Any], canAdvance: Bool)
    func end()
}

/// A fresh binding for each prepared item. Scheduled commands and artwork belong
/// to this binding even when the queue has more than one copy of the same song.
@MainActor
final class SonoraNowPlaying {
    private weak var model: SonoraPlayer?
    private let player: AVPlayer
    private let output: any SonoraSystemPlayback
    private var coverKey: SonoraPlayer.ArtworkKey?
    private var artwork: MPMediaItemArtwork?
    private var coverTask: Task<Void, Never>?

    init(model: SonoraPlayer, player: AVPlayer, output: any SonoraSystemPlayback) {
        self.model = model
        self.player = player
        self.output = output
        output.begin(player: player) { [weak self] command in
            await self?.receive(command)
        }
    }

    func end() {
        model = nil
        coverTask?.cancel()
        output.end()
    }

    private var canAdvance: Bool {
        guard let queue = model?.queue else { return false }
        return !queue.upcoming.isEmpty || queue.mode.repeatMode == .queue
    }

    private func receive(_ command: SonoraRemoteCommand) async {
        guard let model, model.isSelected, player.currentItem != nil else { return }
        switch command {
        case .play:
            if !model.showsPause, player.timeControlStatus == .paused { model.toggle() }
        case .pause:
            if model.showsPause || player.timeControlStatus != .paused { model.toggle() }
        case .toggle:
            model.toggle()
        case .previous:
            await model.step(-1)
        case .next:
            if canAdvance { await model.step(1) }
        case .seek(let seconds):
            if seconds.isFinite { model.seek(seconds) }
        }
    }

    func update(elapsed: TimeInterval? = nil) {
        guard let model, model.isSelected, let queue = model.queue, player.currentItem != nil else { return }
        let track = queue.current.track
        let key = model.artworkKey(for: track)
        if key != coverKey {
            coverTask?.cancel()
            coverKey = key
            artwork = nil
            coverTask = Task { [weak self] in
                await model.showCover(track) { data in
                    guard let self, self.model != nil, self.coverKey == key else { return }
                    self.artwork = Self.makeArtwork(data)
                    self.update()
                }
            }
        }

        let duration = model.duration
        let time = PlaybackProgress.normalizedTime(elapsed ?? player.currentTime().seconds, duration: duration)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: queue.index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.entries.count,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? Double(player.rate) : 0.0
        ]
        if let duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        output.update(info, canAdvance: canAdvance)
    }

    nonisolated private static func makeArtwork(_ data: Data) -> MPMediaItemArtwork? {
#if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
#else
        guard let image = NSImage(data: data) else { return nil }
#endif
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
#endif
