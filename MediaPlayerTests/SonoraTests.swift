#if os(iOS) || os(macOS)
import AuthenticationServices
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import SonoraKit
import AVFoundation
import MediaPlayer
import Foundation
import Testing
import Synchronization
@testable import PlayerApp

@MainActor
private func makeTestCover(width: Int = 2) throws -> Data {
#if os(iOS)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let size = CGSize(width: width, height: width / 2)
    return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
        UIColor.gray.setFill()
        context.fill(CGRect(origin: .zero, size: size))
    }
#else
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: width / 2,
        bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    let pixels = try #require(bitmap.bitmapData)
    pixels.initialize(repeating: 128, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    return try #require(bitmap.representation(using: .png, properties: [:]))
#endif
}

private final class SeekRecorder: AVPlayer, @unchecked Sendable {
    let calls = Mutex<[(CMTime, CMTime, CMTime)]>([])

    override func seek(to time: CMTime) {
        calls.withLock { $0.append((time, .positiveInfinity, .positiveInfinity)) }
    }

    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
        calls.withLock { $0.append((time, toleranceBefore, toleranceAfter)) }
    }
}

@MainActor
private final class TestSystemPlayback: SonoraSystemPlayback {
    var handler: SonoraCommandHandler?
    var info: [String: Any] = [:]
    weak var lastPlayer: AVPlayer?
    var starts = 0
    var canAdvance = false

    func begin(player: AVPlayer, send: @escaping SonoraCommandHandler) {
        lastPlayer = player
        starts += 1
        handler = send
    }
    func update(_ info: [String: Any], canAdvance: Bool) {
        self.info = info
        self.canAdvance = canAdvance
    }
    func end() {
        handler = nil
        info = [:]
    }
}

private final class BufferedItem: AVPlayerItem, @unchecked Sendable {
    private let ranges = Mutex<[(Double, Double)]>([])

    override var loadedTimeRanges: [NSValue] {
        ranges.withLock { pairs in
            pairs.map { start, end in
                NSValue(timeRange: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                end: CMTime(seconds: end, preferredTimescale: 600)))
            }
        }
    }

    func buffer(_ pairs: [(Double, Double)]) {
        ranges.withLock { $0 = pairs }
    }

    func dropConnection() {
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: self,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: URLError(.networkConnectionLost)])
    }
}

private final class SystemTestPlayer: AVPlayer, @unchecked Sendable {
    // Observe the state at handoff, before AVPlayer itself can start loading.
    let installedWithTimeRange = Mutex(false)
    override func replaceCurrentItem(with item: AVPlayerItem?) {
        var ready = false
        if let item, case .loaded(let tracks) = item.asset.status(of: .tracks),
           let audio = tracks.first(where: { $0.mediaType == .audio }),
           case .loaded(let range) = audio.status(of: .timeRange) {
            ready = range.duration.seconds > 0
        }
        installedWithTimeRange.withLock { $0 = ready }
        super.replaceCurrentItem(with: item)
    }

    let clock = Mutex<Double?>(nil)
    override func currentTime() -> CMTime {
        guard let seconds = clock.withLock({ $0 }) else { return super.currentTime() }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private let failed = Mutex(false)
    override var status: AVPlayer.Status {
        failed.withLock { $0 ? .failed : .readyToPlay }
    }
    func simulateFailure() {
        willChangeValue(forKey: "status")
        failed.withLock { $0 = true }
        didChangeValue(forKey: "status")
    }
    private let playing = Mutex(false)
    let seeks = Mutex<[Double]>([])
    override func play() { playing.withLock { $0 = true } }
    override func pause() { playing.withLock { $0 = false } }
    override var timeControlStatus: AVPlayer.TimeControlStatus {
        playing.withLock { $0 ? .playing : .paused }
    }
    override var rate: Float {
        get { playing.withLock { $0 ? 1 : 0 } }
        set { playing.withLock { $0 = newValue > 0 } }
    }
    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
        seeks.withLock { $0.append(time.seconds) }
    }
}

@MainActor
private final class FakeMusicSource: SonoraSource {
    var systemPlayback: (any SonoraSystemPlayback)?
    var tracks: [SonoraTrack]
    var active = true
    var failLogout = false
    var rejectLibrary = false
    var requests: [String] = []
    var blockFirst = false
    var gate: CheckedContinuation<Void, Never>?
    var artworkCalls = 0
    var picture: Data
    var artworkIDs: [String] = []
    var artworkFailure: SonoraFailure?
    var pausePicture = false
    var artGate: CheckedContinuation<Void, Never>?
    var offline = false
    var expireDuringRequest = false

    private func checkRequest() throws {
        if expireDuringRequest {
            active = false
            throw SonoraFailure.localSessionExpired
        }
    }

    var recording: Data?
    var short = false
    var limited = false
    var slowArt = false
    var blockedTransfer = false
    var transferCount = 0
    private let audioFile = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")

    deinit { try? FileManager.default.removeItem(at: audioFile) }

    func transfer(_ track: SonoraTrack, write: @MainActor (Data) throws -> Void) async throws {
        transferCount += 1
        if let recording { try write(recording); return }
        try write(Data("fLaC".utf8))
        try checkRequest()
        if blockedTransfer { await withCheckedContinuation { gate = $0 } }
        if !short { try write(Data(repeating: 0, count: Int(track.size) - 4)) }
    }

    init() throws {
        picture = try makeTestCover()
        tracks = try (1...3).map { number in
            let raw = """
            {"id":"t-\(number)","title":"Song \(number)","album":"Same title","artist":"Café","number":\(number),"size":1800,"hz":48000,"bits":24,"seconds":20,"cover":"art","folder":"\(number == 3 ? "b" : "a")"}
            """
            return try JSONDecoder().decode(SonoraTrack.self, from: Data(raw.utf8))
        }
    }

    var streamRejection: SonoraFailure?
    var simulatedStream = false
    var delayNext = false
    var lateCancellation: Bool?
    var rejectNext = false
    var failStarts = 0
    var demoStream: SonoraClient?
    var useBuffer = false

    func hasSession() async throws -> Bool {
        if let streamRejection { throw streamRejection }
        return active
    }
    var signIns = 0
    var cancelLogin = false
    var loginFailure: SonoraFailure?
    var onCredentialWrite: (() throws -> Void)?
    var audioActivations = 0
    var denyAudio = false

    func signIn(window: ASPresentationAnchor, beforeCommit: @MainActor @Sendable () async throws -> Void) async throws {
        signIns += 1
        if cancelLogin { throw CancellationError() }
        if let loginFailure { throw loginFailure }
        try await beforeCommit()
        try onCredentialWrite?()
        active = true
    }

    func activatePlayback() throws {
        audioActivations += 1
        if denyAudio { throw URLError(.cannotLoadFromNetwork) }
    }
    func library() async throws -> [SonoraTrack] {
        requests.append("library")
        try checkRequest()
        if offline { throw URLError(.notConnectedToInternet) }
        if rejectLibrary { throw SonoraFailure.signInRequired }
        return limited ? Array(tracks.dropFirst()) : tracks
    }
    func prepare(_ track: SonoraTrack, fromStart: Bool = true) async throws -> AVPlayerItem {
        requests.append(track.id)
        try checkRequest()
        if delayNext {
            delayNext = false
            await withCheckedContinuation { gate = $0 }
            lateCancellation = Task.isCancelled
            if Task.isCancelled { throw SonoraFailure.forbidden }
        }
        if rejectNext { throw SonoraFailure.forbidden }
        if failStarts > 0 {
            failStarts -= 1
            throw URLError(.notConnectedToInternet)
        }
        if let demoStream {
            if fromStart { return try await demoStream.startingItem(for: track) }
            return try await demoStream.playerItem(for: track)
        }
        if useBuffer {
            let asset = AVMutableComposition()
            asset.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 20, preferredTimescale: 1)))
            return BufferedItem(asset: asset)
        }
        if simulatedStream {
            let asset = AVMutableComposition()
            asset.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 20, preferredTimescale: 1)))
            return AVPlayerItem(asset: asset)
        }
        if blockFirst && track.id == "t-1" {
            await withCheckedContinuation { gate = $0 }
        }
        // An empty composition ends immediately and can advance the queue before the test does.
        if !FileManager.default.fileExists(atPath: audioFile.path) {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
            let frames: AVAudioFrameCount = 20 * 8_000
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let channels = try #require(buffer.floatChannelData)
            channels[0].update(repeating: 0, count: Int(frames))
            let file = try AVAudioFile(forWriting: audioFile, settings: format.settings)
            try file.write(from: buffer)
        }
        return AVPlayerItem(url: audioFile)
    }
    func artwork(_ track: SonoraTrack) async throws -> Data? {
        guard active else { throw SonoraFailure.signInRequired }
        artworkCalls += 1
        try checkRequest()
        artworkIDs.append(track.cover)
        if let artworkFailure { throw artworkFailure }
        let reply = picture
        if pausePicture { await withCheckedContinuation { artGate = $0 } }
        if slowArt { try await Task.sleep(for: .milliseconds(50)) }
        return reply
    }
    func logout() async throws {
        active = false
        if failLogout { throw URLError(.notConnectedToInternet) }
    }
}

@MainActor
struct SonoraTests {
    static func isolatedDemo() throws -> SonoraPlayer {
        let engine = AVPlayer()
        engine.isMuted = true
        return try SonoraPlayer(source: FakeMusicSource(), player: engine)
    }

    private func fixture(root: URL? = nil) throws -> (SonoraPlayer, FakeMusicSource, AVPlayer) {
        let source = try FakeMusicSource()
        let engine = AVPlayer()
        engine.isMuted = true
        let model = SonoraPlayer(source: source, player: engine, root: root)
        model.isSelected = true
        return (model, source, engine)
    }

    @Test(arguments: ["next", "jump", "wrap", "repeat", "shuffle"])
    func nextOpeningUsesOnlyTheAudibleQueueOrder(action: String) async throws {
        let (model, source, player, system) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        let tracks = source.tracks + [source.tracks[0]]
        await model.play(tracks, at: action == "wrap" ? 3 : 0)
        if action == "wrap" { model.setMode(PlaybackMode(repeatMode: .queue)) }
        if action == "repeat" { model.setMode(PlaybackMode(repeatMode: .one)) }
        if action == "shuffle" { model.setMode(PlaybackMode(shuffle: true)) }
        let queue = try #require(model.queue)
        let expected = action == "repeat" ? queue.current : (queue.upcoming.first ?? queue.entries[0])
        let first = try #require(player.currentItem as? BufferedItem)
        player.clock.withLock { $0 = 16 }
        first.buffer([(14, 20)])
        try await waitForCondition { source.requests.count >= 3 }
        try await Task.sleep(for: .milliseconds(310))
        #expect(player.currentItem === first)
        #expect(model.queue?.current.id == queue.current.id)
        #expect(source.audioActivations == 1 && system.starts == 1)
        #expect(!model.isPreparing && !model.isBuffering)
        #expect(player.rate == 1)
        #expect(source.requests == ["library", queue.current.track.id, expected.track.id])
        player.clock.withLock { $0 = 0 }
        if action == "jump" { await model.playUpcoming(id: expected.id, revision: model.queueRevision) }
        else { await model.finished(first) }
        #expect(model.queue?.current.id == expected.id)
        #expect(player.currentItem !== first)
        #expect(source.requests == ["library", queue.current.track.id, expected.track.id])
        #expect(player.rate == 1 && source.audioActivations == 2)
        #expect(model.playbackTime.value == 0)
        await model.disconnect()
    }

    @Test func onlyAContiguousEndWithinFiveSecondsCanWarmTheNextStream() async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let first = try #require(player.currentItem as? BufferedItem)
        player.clock.withLock { $0 = 14.5 }
        first.buffer([(10, 20)])
        try await waitForCondition { model.playbackTime.value == 14.5 }
        #expect(source.requests == ["library", "t-1"])
        first.buffer([(14, 18), (18.5, 20)])
        player.clock.withLock { $0 = 16 }
        try await waitForCondition { model.playbackTime.value == 16 }
        #expect(source.requests == ["library", "t-1"])
        first.buffer([(14, 18), (18, 20)])
        try await waitForCondition { source.requests.count == 3 }
        #expect(source.requests == ["library", "t-1", "t-2"])
        await model.disconnect()
    }

    @Test func endArrivingAfterPauseCannotAdvanceOrStartAudio() async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let first = try #require(player.currentItem as? BufferedItem)
        model.toggle()
        player.clock.withLock { $0 = 19 }
        first.buffer([(15, 20)])
        try await waitForCondition { model.playbackTime.value == 19 }
        await model.finished(first)
        #expect(player.rate == 0 && player.currentItem === first)
        #expect(model.queue?.current.id == 0)
        #expect(source.requests == ["library", "t-1"])
        await model.disconnect()
    }

    @Test(arguments: ["pause", "handoffPause", "seek", "remove", "refresh", "replace", "leave", "logout"])
    func abandonedOpeningCannotAlterThePlayer(action: String) async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let first = try #require(player.currentItem as? BufferedItem)
        source.delayNext = true
        player.clock.withLock { $0 = 17 }
        first.buffer([(14, 20)])
        try await waitForCondition { source.gate != nil }
        let gate = try #require(source.gate)
        player.clock.withLock { $0 = 0 }
        var transition: Task<Void, Never>?
        switch action {
        case "pause": model.toggle()
        case "handoffPause":
            transition = Task { await model.finished(first) }
            try await waitForCondition { model.isPreparing }
            model.toggle()
        case "seek": model.seek(0)
        case "remove": model.removeUpcoming(ids: [1], revision: model.queueRevision)
        case "refresh": await model.refresh()
        case "replace": await model.play(source.tracks, at: 0)
        case "leave": model.leave()
        default:
            await model.disconnect()
            source.active = true
            await model.refresh()
            model.isSelected = true
            await model.play(source.tracks, at: 0)
        }
        let current = player.currentItem
        let starts = source.audioActivations
        let rate = player.rate
        gate.resume()
        await transition?.value
        try await waitForCondition { source.lateCancellation != nil }
        #expect(source.lateCancellation == true)
        #expect(player.currentItem === current)
        #expect(player.rate == rate && source.audioActivations == starts)
        #expect(model.errorMessage == nil)
        #expect(model.connected)
        if action == "remove" {
            await model.finished(first)
            #expect(model.current?.id == "t-3")
        }
        await model.disconnect()
    }

    @Test func advancingJoinsThePendingOpeningOnceAndRepeatsAccessChecks() async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let first = try #require(player.currentItem as? BufferedItem)
        source.delayNext = true
        player.clock.withLock { $0 = 16 }
        first.buffer([(15, 20)])
        try await waitForCondition { source.gate != nil }
        let gate = try #require(source.gate)
        let advance = Task { await model.step(1) }
        try await waitForCondition { model.isPreparing }
        player.clock.withLock { $0 = 0 }
        source.active = false
        gate.resume()
        await advance.value
        #expect(source.requests == ["library", "t-1", "t-2"])
        #expect(source.audioActivations == 1)
        #expect(!model.connected)
        #expect(player.rate == 0 && player.currentItem == nil)
        await model.disconnect()
    }

    @Test func nextOpeningFailureDoesNotInterruptMusicOrRetryOnEveryTick() async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let first = try #require(player.currentItem as? BufferedItem)
        source.failStarts = 1
        player.clock.withLock { $0 = 17 }
        first.buffer([(15, 20)])
        try await waitForCondition { source.failStarts == 0 }
        try await Task.sleep(for: .milliseconds(550))
        #expect(source.requests == ["library", "t-1", "t-2"])
        #expect(model.errorMessage == nil && !model.isBuffering)
        #expect(player.currentItem === first && player.rate == 1)
        player.clock.withLock { $0 = 0 }
        await model.finished(first)
        #expect(source.requests == ["library", "t-1", "t-2", "t-2"])
        #expect(player.rate == 1 && model.current?.id == "t-2")
        await model.disconnect()
    }

    @Test func accessDeniedDuringNextOpeningClearsOnlyTheCurrentSession() async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let first = try #require(player.currentItem as? BufferedItem)
        source.rejectNext = true
        player.clock.withLock { $0 = 16 }
        first.buffer([(15, 20)])
        try await waitForCondition { !model.connected }
        #expect(model.queue == nil && player.currentItem == nil)
        #expect(player.rate == 0)
        #expect(model.errorMessage?.contains("access") == true)
    }

    @Test(arguments: ["before", "during", "local"])
    func aDownloadedFileAlwaysWinsAtTheBoundary(when: String) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player, _) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 20)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        await model.refresh()
        // The edition fixture uses the supplied FLAC size for its first song.
        let tracks = when == "local" ? [source.tracks[0], source.tracks[1]] : [source.tracks[1], source.tracks[0]]
        source.useBuffer = true
        if when == "before" { await model.download([tracks[1]]) }
        if when == "local" { await model.download([tracks[0]]) }
        await model.play(tracks, at: 0)
        let first = try #require(player.currentItem)
        player.clock.withLock { $0 = 17 }
        (first as? BufferedItem)?.buffer([(15, 20)])
        try await waitForCondition { model.playbackTime.value == 17 }
        if when == "local" {
            #expect(source.requests == ["library"])
            await model.disconnect()
            return
        }
        if when == "during" {
            try await waitForCondition { source.requests.count == 3 }
            await model.download([tracks[1]])
        } else {
            #expect(source.requests == ["library", tracks[0].id])
        }
        let file = try #require(model.localFile(tracks[1]))
        let before = source.requests
        player.clock.withLock { $0 = 0 }
        await model.finished(first)
        #expect((player.currentItem?.asset as? AVURLAsset)?.url == file)
        #expect(source.requests == before)
        #expect(player.rate == 1)
        await model.disconnect()
    }

    @Test func theLastSecondWaitsForContiguousAudioAndResumesWithoutATap() async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play([source.tracks[0], source.tracks[0]], at: 1)
        let item = try #require(engine.currentItem as? BufferedItem)
        engine.clock.withLock { $0 = 5 }
        item.buffer([(0, 9)])
        try await waitForCondition { model.playbackTime.value == 5 }
        #expect(engine.rate == 1)
        item.buffer([(0, 5.9), (7, 20)])
        try await waitForCondition { engine.rate == 0 }
        #expect(model.errorMessage == nil)
        #expect(model.queue?.current.id == 1)
        #expect(model.playbackTime.value == 5)
        item.buffer([(0, 8.5)])
        try await Task.sleep(for: .milliseconds(500))
        #expect(engine.rate == 0)
        item.buffer([(0, 7), (7, 9.5)])
        try await waitForCondition { engine.rate == 1 }
        #expect(engine.currentItem === item)
        #expect(system.starts == 1)
        #expect(source.requests == ["library", "t-1"])
        engine.clock.withLock { $0 = 19.25 }
        item.buffer([(18, 20)])
        try await waitForCondition { model.playbackTime.value == 19.25 }
        #expect(engine.rate == 1)
        await model.disconnect()
    }

    @Test(arguments: ["button", "system", "leave", "disconnect"])
    func deliberatePauseDuringBufferingNeverAutoStarts(action: String) async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play(source.tracks, at: 0)
        let item = try #require(engine.currentItem as? BufferedItem)
        engine.clock.withLock { $0 = 5 }
        item.buffer([(4, 6)])
        try await waitForCondition { engine.rate == 0 }
        switch action {
        case "button": model.toggle()
        case "system":
            let send = try #require(system.handler)
            await send(.pause)
        case "leave": model.leave()
        default: await model.disconnect()
        }
        item.buffer([(4, 12)])
        try await Task.sleep(for: .milliseconds(600))
        #expect(engine.rate == 0)
        #expect(source.requests == ["library", "t-1"])
    }

    @Test(arguments: ["resume", "seek", "pause", "disconnect"])
    func automaticStreamReopenKeepsTheOriginalClientAndCheckpoint(action: String) async throws {
        let (model, source, engine, system) = try systemFixture()
        let client = try SonoraDemo.makeClient()
        source.tracks = try await client.library()
        source.demoStream = client
        let track = try #require(source.tracks.first)
        await model.refresh()
        await model.play([track, track], at: 1)
        if action == "seek" { model.seek(7.25) }
        let old = try #require(engine.currentItem)
        engine.clock.withLock { $0 = 7.25 }
        try await waitForCondition { model.playbackTime.value == 7.25 }
        // A fresh start would pick a different login for the very same song.
        source.demoStream = try SonoraDemo.makeClient()
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: old,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: URLError(.notConnectedToInternet)])
        try await waitForCondition { model.isBuffering }
        if action == "pause" {
            let handler = try #require(system.handler)
            await handler(.pause)
        }
        if action == "disconnect" { await model.disconnect() }
        if action == "pause" || action == "disconnect" {
            try await Task.sleep(for: .milliseconds(850))
            #expect(engine.rate == 0)
            #expect(engine.currentItem == nil)
        } else {
            for _ in 0..<120 where engine.currentItem === old || engine.currentItem == nil {
                try await Task.sleep(for: .milliseconds(25))
            }
            let restored = try #require(engine.currentItem)
            #expect(restored !== old)
            #expect(restored.preferredForwardBufferDuration == 6)
            #expect(try await restored.asset.load(.providesPreciseDurationAndTiming))
            // The test clock is already at 7.25 s. AVFoundation can still be
            // filling the new item's ranges when its timing metadata is ready.
            for _ in 0..<120 where model.isBuffering {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(!model.isBuffering)
            #expect(engine.rate == 1)
            #expect(engine.seeks.withLock { $0.last } == 7.25)
            #expect(model.queue?.current.id == 1)
            #expect(model.errorMessage == nil)
        }
        #expect(source.requests == ["library", track.id])
        await model.disconnect()
    }

    @Test func droppedConnectionReopensTheSameOccurrenceAtTheLastSecond() async throws {
        let (model, source, engine, _) = try systemFixture()
        await model.refresh()
        source.useBuffer = true
        await model.play([source.tracks[0], source.tracks[0]], at: 1)
        let old = try #require(engine.currentItem as? BufferedItem)
        engine.clock.withLock { $0 = 7.25 }
        old.buffer([(0, 18)])
        try await waitForCondition { model.playbackTime.value == 7.25 }
        old.dropConnection()
        try await Task.sleep(for: .milliseconds(120))
        #expect(model.playbackTime.value == 7.25)
        for _ in 0..<80 where source.requests.count < 3 { try await Task.sleep(for: .milliseconds(25)) }
        try await waitForCondition { engine.currentItem != nil && engine.currentItem !== old && engine.rate == 1 }
        old.dropConnection()
        #expect(engine.seeks.withLock { $0 } == [7.25])
        #expect(source.requests == ["library", "t-1", "t-1"])
        #expect(model.queue?.current.id == 1)
        #expect(model.errorMessage == nil)
        await model.disconnect()
    }

    @Test(arguments: ["recover", "pause", "disconnect", "skip", "denied"])
    func lossDuringStartupRechecksTheCurrentIntentAndAccount(action: String) async throws {
        let (model, source, engine, _) = try systemFixture()
        await model.refresh()
        source.failStarts = 1
        await model.play(source.tracks, at: 0)
        switch action {
        case "pause": model.toggle()
        case "disconnect": await model.disconnect()
        case "skip": await model.step(1)
        case "denied": source.streamRejection = .forbidden
        default: break
        }
        try await Task.sleep(for: .milliseconds(1500))
        if action == "recover" {
            #expect(source.requests == ["library", "t-1", "t-1"])
            #expect(engine.rate == 1)
        } else if action == "skip" {
            #expect(source.requests == ["library", "t-1", "t-2"])
            #expect(model.current?.id == "t-2")
        } else {
            #expect(source.requests == ["library", "t-1"])
            #expect(engine.rate == 0)
            if action != "pause" { #expect(!model.hasLibrary) }
        }
        await model.disconnect()
    }

    @Test(arguments: [true, false])
    func draggingPreparesExactOfflineAudioWithoutInterruptingTheCurrentItem(paused: Bool) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player, system) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 9)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        source.offline = true
        await model.play([track, track], at: 1)
        let initial = try #require(player.currentItem)
        let control = model.seekControl
        let first = control.begin()
        let again = control.begin()
        if paused { model.toggle() }
        await first?.value
        #expect(player.currentItem === initial)
        #expect(player.seeks.withLock { $0 }.isEmpty)
        #expect(player.rate == (paused ? 0 : 1))
        model.enqueue(track, at: .last)
        control.commit(3.75)
        #expect(player.installedWithTimeRange.withLock { $0 })
        #expect(player.currentItem !== initial)
        #expect(player.rate == (paused ? 0 : 1))
        #expect(player.seeks.withLock { $0 } == [3.75])
        #expect(model.queue?.current.id == 1)
        #expect(source.audioActivations == 1)
        #expect(source.requests == ["library"])
        #expect(system.starts == 1)
        #expect(first != nil && first == again)
        #expect(control.begin() == nil)
        control.commit(1.5)
        #expect(player.seeks.withLock { $0 } == [3.75, 1.5])
        await model.disconnect()
    }

    @Test(arguments: ["duplicate", "restart", "leave", "logout", "reset"])
    func anOldSliderCannotSeekAnotherPlaybackRequest(change: String) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player, system) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 9)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        await model.play([track, track], at: 0)
        let old = model.seekControl
        let work = old.begin()
        switch change {
        case "duplicate": await model.step(1)
        case "restart": await model.play([track], at: 0)
        case "leave": model.leave()
        case "logout": await model.disconnect()
        default:
            player.simulateFailure()
            try await waitForCondition { system.handler == nil }
        }
        let actual = player.currentItem
        let before = model.playbackTime.value
        await work?.value
        old.commit(3.75)
        #expect(player.seeks.withLock { $0 }.isEmpty)
        #expect(player.currentItem === actual)
        #expect(model.playbackTime.value == before)
        #expect(old.begin() == nil)
        if change == "duplicate" || change == "restart" {
            let current = model.seekControl
            #expect(current.id != old.id)
            let pending = current.begin()
            current.commit(2.5)
            #expect(pending != nil)
            let adopted = try #require(player.currentItem)
            #expect(adopted !== actual)
            #expect(current.begin() == nil)
            await pending?.value
            #expect(player.currentItem === adopted)
            #expect(player.seeks.withLock { $0 } == [2.5])
        }
        await model.disconnect()
    }

    @Test(arguments: [true, false])
    func streamStartsSequentiallyAndSwitchesToExactTimingOnlyForANonzeroSeek(paused: Bool) async throws {
        let (model, _, player, _) = try systemFixture()
        await model.tryDemo()
        let song = try #require(model.catalog.first)
        model.isSelected = true
        await model.play([song, song], at: 1)
        let first = try #require(player.currentItem)
        #expect(first.forwardPlaybackEndTime == CMTime(seconds: 18, preferredTimescale: 48_000))
        #expect(model.duration == 18)
        #expect(first.preferredForwardBufferDuration == 6)
        if paused { model.toggle() }
        let slider = model.seekControl
        #expect(slider.begin() == nil)
        slider.commit(0)
        #expect(player.currentItem === first)
        slider.commit(8.25)
        let exact = try #require(player.currentItem)
        #expect(exact !== first)
        #expect(exact.preferredForwardBufferDuration == 6)
        #expect(player.rate == (paused ? 0 : 1))
        #expect(try await exact.asset.load(.providesPreciseDurationAndTiming))
        await model.finished(first)
        slider.commit(2.5)
        #expect(player.currentItem === exact)
        #expect(player.seeks.withLock { $0 } == [0, 8.25, 2.5])
        #expect(model.queue?.current.id == 1)
        await model.disconnect()
    }

    @Test func draggingAStreamUsesNoLocalPreparationAndKeepsTheDecoder() async throws {
        let (model, source, player, _) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 0)
        let item = try #require(player.currentItem)
        let control = model.seekControl
        #expect(control.begin() == nil)
        control.commit(1.75)
        #expect(player.seeks.withLock { $0 } == [1.75])
        #expect(player.currentItem === item)
        #expect(source.requests == ["library", "t-1"])
        await model.disconnect()
    }

    @Test(arguments: [true, false])
    func downloadedStartDefersPreciseItemUntilFirstSeek(paused: Bool) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player, system) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 8)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        source.offline = true
        await model.play([track, track], at: 1)
        let initial = try #require(player.currentItem)
        let send = try #require(system.handler)
        let file = try #require(model.localFile(track))
        #expect((initial.asset as? AVURLAsset)?.url == file)
        if paused { await send(.pause) }
        model.seek(0)
        #expect(player.currentItem === initial)
        await send(.seek(3.5))
        let precise = try #require(player.currentItem)
        #expect(precise !== initial)
        #expect((precise.asset as? AVURLAsset)?.url == file)
        #expect(player.rate == (paused ? 0 : 1))
        #expect(model.playbackTime.value == 3.5)
        model.seek(1.25)
        #expect(player.currentItem === precise)
        #expect(player.seeks.withLock { $0 } == [0, 3.5, 1.25])
        #expect(try await precise.asset.load(.providesPreciseDurationAndTiming))
        await model.finished(initial)
        #expect(player.currentItem === precise)
        #expect(model.queue?.current.id == 1)
        #expect(system.starts == 1)
        #expect(source.audioActivations == 1)
        #expect(source.requests == ["library"])
        await model.disconnect()
        await send(.seek(2))
        #expect(player.currentItem == nil)
        #expect(system.handler == nil)
    }

    @Test(arguments: [true, false], [true, false])
    func downloadedSeekCannotReopenARemovedOrReplacedFile(replace: Bool, prepared: Bool) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player, system) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 6)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        await model.play([track], at: 0)
        let file = try #require(model.localFile(track))
        if prepared {
            let work = try #require(model.seekControl.begin())
            await work.value
        }
        if replace { try bytes.write(to: file, options: .atomic) }
        else { try FileManager.default.removeItem(at: file) }
        model.seek(2)
        #expect(player.currentItem == nil)
        #expect(player.seeks.withLock { $0 }.isEmpty)
        #expect(model.errorMessage != nil)
        #expect(system.handler == nil)
        #expect(source.requests == ["library"])
        await model.disconnect()
    }

    @Test(arguments: [true, false])
    func downloadedSeekKeepsTheRealDecoderPausedThenAdvancesFromTheNewPosition(prepared: Bool) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player) = try fixture(root: root)
        let bytes = try testRecording(seconds: 8)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        await model.play([track], at: 0)
        try await waitForCondition { player.currentTime().seconds > 0 }
        let initial = try #require(player.currentItem)
        let control = model.seekControl
        if prepared {
            let work = try #require(control.begin())
            await work.value
        }
        model.toggle()
        control.commit(4.5)
        let next = try #require(player.currentItem)
        #expect(initial !== next)
        try await waitForCondition { abs(player.currentTime().seconds - 4.5) < 0.02 }
        #expect(player.rate == 0)
        model.toggle()
        try await waitForCondition { player.currentTime().seconds > 4.6 }
        model.seek(1.25)
        #expect(player.currentItem === next)
        try await waitForCondition { (1.25..<3).contains(player.currentTime().seconds) }
        #expect(source.requests == ["library"])
        await model.disconnect()
    }

    @Test(arguments: ["valid", "unknown", "badBlock", "zeroRate"])
    func downloadedStartUsesTheExactFLACEndOrFallsBackToPreciseTiming(header: String) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, player, _) = try systemFixture(root: root)
        var bytes = try testRecording(seconds: 6)
        switch header {
        case "unknown":
            bytes[21] &= 0xf0
            bytes.replaceSubrange(22..<26, with: [0, 0, 0, 0])
        case "zeroRate":
            bytes[18] = 0
            bytes[19] = 0
            bytes[20] &= 0x0f
        case "badBlock": bytes[7] = 33
        default: break
        }
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        await model.play([track], at: 0)
        let item = try #require(player.currentItem)
        if header == "valid" {
            #expect(item.forwardPlaybackEndTime == CMTime(value: 288_000, timescale: 48_000))
            #expect(model.duration == 6)
        } else {
            #expect(!item.forwardPlaybackEndTime.isValid)
            model.seek(2)
            #expect(player.currentItem === item)
        }
        #expect(source.requests == ["library"])
        await model.disconnect()
    }

    @Test func downloadedFLACStartsWithoutStallPredictionOrNetworkRequests() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, engine, _) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 6)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        source.offline = true
        engine.automaticallyWaitsToMinimizeStalling = true
        await model.play([track], at: 0)
        let item = try #require(engine.currentItem)
        #expect((item.asset as? AVURLAsset)?.url == model.localFile(track))
        #expect(!engine.automaticallyWaitsToMinimizeStalling)
        #expect(!model.isBuffering)
        #expect(engine.rate == 1)
        #expect(source.requests == ["library"])
        await model.disconnect()
    }

    @Test func downloadedFLACResumesOnAFreshPlayerAfterMediaServiceFailureWithoutS3() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (online, source, _, _) = try systemFixture(root: root)
        let bytes = try testRecording(seconds: 8)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await online.refresh()
        await online.download([track])
        let (model, server, engine, output) = try systemFixture(root: root)
        engine.isMuted = true
        server.active = false
        await model.play([track, track], at: 1)
        let file = try #require(model.localFile(track))
        let item = try #require(engine.currentItem)
        #expect((item.asset as? AVURLAsset)?.url == file)
        #expect(item.preferredForwardBufferDuration == 0)
        engine.clock.withLock { $0 = 2.25 }
        try await waitForCondition { model.playbackTime.value == 2.25 }
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: AVFoundationErrorDomain, code: -11819)])
        try await waitForCondition { output.handler == nil }
        #expect(model.errorMessage?.contains("Play") == true)
        #expect(model.playbackTime.value == 2.25)
        #expect(model.queue?.current.id == 1)
        #expect(server.audioActivations == 1)
        model.toggle()
        try await waitForCondition { output.starts == 2 }
        let fresh = try #require(output.lastPlayer)
        #expect(fresh !== engine)
        #expect((fresh.currentItem?.asset as? AVURLAsset)?.url == file)
        let restored = try #require(fresh.currentItem)
        let exact = try await restored.asset.load(.providesPreciseDurationAndTiming)
        #expect(exact)
        for _ in 0..<150 where !(fresh.currentTime().seconds > 2.4) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fresh.currentTime().seconds > 2.4)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(server.requests.isEmpty)
        #expect(server.transferCount == 0)
        await model.disconnect()
    }

#if os(iOS)
    @Test(arguments: ["resume", "denied", "pause", "leave"])
    func audioSessionInterruptionResumesOnlyAnEligibleItem(action: String) async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 1)
        let item = try #require(engine.currentItem)
        let send = try #require(system.handler)
        func interrupt(_ type: AVAudioSession.InterruptionType) {
            NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(), userInfo: [
                    AVAudioSessionInterruptionTypeKey: type.rawValue,
                    AVAudioSessionInterruptionOptionKey: action == "denied" ? UInt(0) : AVAudioSession.InterruptionOptions.shouldResume.rawValue
                ])
        }
        interrupt(.began)
        try await waitForCondition { engine.rate == 0 }
        if action == "pause" { await send(.pause) }
        if action == "leave" { model.leave() }
        interrupt(.ended)
        try await Task.sleep(for: .milliseconds(80))
        #expect(engine.rate == (action == "resume" ? 1 : 0))
        #expect(source.audioActivations == (action == "resume" ? 2 : 1))
        #expect(engine.currentItem === item)
        #expect(source.requests == ["library", "t-2"])
        await model.disconnect()
    }
#endif

    @Test func failedPlayerReleasesCommandsAndRetriesTheExactOccurrenceOnANewEngine() async throws {
        let (model, source, broken, system) = try systemFixture()
        await model.refresh()
        broken.isMuted = true
        broken.volume = 0.25
        broken.clock.withLock { $0 = 5.25 }
        let track = source.tracks[0]
        await model.play([track, track, source.tracks[1]], at: 1)
        let oldCommand = try #require(system.handler)
        let oldItem = try #require(broken.currentItem)
        try await waitForCondition { model.playbackTime.value == 5.25 }
        broken.simulateFailure()
        try await waitForCondition { system.handler == nil && model.errorMessage != nil }
        #expect(!model.isPlaying)
        #expect(model.playbackTime.value == 5.25)
        #expect(model.errorMessage?.contains("Play") == true)
        #expect(model.queue?.current.id == 1)
        #expect(source.audioActivations == 1)
        await oldCommand(.next)
        model.toggle()
        try await waitForCondition { system.starts == 2 }
        let fresh = try #require(system.lastPlayer)
        #expect(fresh !== broken)
        #expect(fresh.currentItem != nil)
        #expect(fresh.isMuted)
        #expect(fresh.volume == 0.25)
        for _ in 0..<150 where !(fresh.currentTime().seconds > 5.3) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fresh.currentTime().seconds > 5.3)
        try await waitForCondition { model.playbackTime.value > 5.3 }
        #expect(model.errorMessage == nil)
        #expect(source.requests == ["library", track.id, track.id])
        await model.finished(oldItem)
        await oldCommand(.pause)
        broken.simulateFailure()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.queue?.current.id == 1)
        #expect(system.lastPlayer === fresh)
        #expect(system.handler != nil)
        #expect(source.audioActivations == 2)
        await model.disconnect()
    }

    @Test func newSelectionBeforeTheFailureCallbackNeverUsesTheFailedPlayer() async throws {
        let (model, source, broken, system) = try systemFixture()
        await model.refresh()
        broken.isMuted = true
        await model.play(source.tracks, at: 0)
        broken.simulateFailure()
        await model.play(source.tracks, at: 2)
        try await Task.sleep(for: .milliseconds(30))
        let fresh = try #require(system.lastPlayer)
        #expect(fresh !== broken)
        #expect(fresh.currentItem != nil)
        #expect(model.current?.id == "t-3")
        #expect(model.errorMessage == nil)
        #expect(source.audioActivations == 2)
        await model.disconnect()
    }

    @Test func failedPlayerCannotFinishAnOldPreparationOrResumeAfterLogout() async throws {
        let (model, source, broken, system) = try systemFixture()
        await model.refresh()
        source.blockFirst = true
        let loading = Task { await model.play(source.tracks, at: 0) }
        try await waitForCondition { source.gate != nil }
        broken.simulateFailure()
        try await Task.sleep(for: .milliseconds(60))
        source.gate?.resume()
        await loading.value
        #expect(!model.isPreparing)
        #expect(source.audioActivations == 0)
        #expect(system.handler == nil)
        #expect(model.current?.id == "t-1")
        await model.disconnect()
        broken.simulateFailure()
        model.toggle()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.errorMessage == nil)
        #expect(model.current == nil)
        #expect(system.starts == 0)
    }

#if os(iOS)
    @Test func mediaServicesResetWaitsForExplicitPlayAndRebindsControls() async throws {
        let (model, source, old, system) = try systemFixture()
        await model.refresh()
        old.isMuted = true
        await model.play(source.tracks, at: 2)
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification,
                                        object: AVAudioSession.sharedInstance())
        try await waitForCondition { system.handler == nil }
        #expect(source.audioActivations == 1)
        #expect(model.current?.id == "t-3")
        model.toggle()
        try await waitForCondition { system.starts == 2 }
        #expect(system.lastPlayer !== old)
        #expect(source.audioActivations == 2)
        await model.disconnect()
    }
#endif

    @Test func streamedPlaybackUsesAShortBufferAndStartsWithoutWaitingForAFullTrack() async throws {
        let (model, source, engine, _) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 0)
        let item = try #require(engine.currentItem)
        #expect((1...8).contains(item.preferredForwardBufferDuration))
        #expect(!engine.automaticallyWaitsToMinimizeStalling)
        model.toggle()
        model.toggle()
        #expect(engine.currentItem === item)
        #expect(source.requests == ["library", "t-1"])
        await model.disconnect()
    }

    @Test func editingUpcomingDuplicatesKeepsThePausedItemAndSystemQueue() async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 1)
        let current = try #require(engine.currentItem)
        model.toggle()
        let song = source.tracks[1]
        model.enqueue(song, at: .next)
        model.enqueue(song, at: .last)
        #expect(model.queue?.entries.map(\.id) == [0, 1, 3, 2, 4])
        let first = model.queueRevision
        model.moveUpcoming(from: [2], to: 0, revision: first)
        #expect(model.queue?.entries.map(\.id) == [0, 1, 4, 3, 2])
        model.removeUpcoming(ids: [4], revision: first)
        #expect(model.queue?.upcoming.map(\.id) == [4, 3, 2])
        model.removeUpcoming(ids: [0, 1, 3, 2], revision: model.queueRevision)
        #expect(model.queue?.entries.map(\.id) == [0, 1, 4])
        #expect(system.info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 3)
        #expect(system.canAdvance)
        model.removeUpcoming(ids: [4], revision: model.queueRevision)
        #expect(!system.canAdvance)
        #expect(model.queue?.current.id == 1)
        #expect(engine.currentItem === current)
        #expect(engine.rate == 0)
        #expect(source.audioActivations == 1)
        #expect(source.requests == ["library", song.id])
        #expect(model.pi == nil)
    }

    @Test func jumpToDuplicateCommitsOnceAndIgnoresEventsFromPreviousRows() async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        let song = source.tracks[0]
        await model.play([song, song, song, song], at: 0)
        let previous = try #require(engine.currentItem)
        let revision = model.queueRevision
        await model.playUpcoming(id: 2, revision: revision)
        await model.playUpcoming(id: 3, revision: revision)
        await model.finished(previous)
        #expect(model.queue?.current.id == 2)
        #expect(model.queue?.upcoming.map(\.id) == [3])
        #expect(engine.currentItem !== previous)
        #expect(engine.rate == 1)
        #expect(source.requests == ["library", song.id, song.id])
        #expect(system.info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int == 2)
        await model.playUpcoming(id: 0, revision: model.queueRevision)
        await model.playUpcoming(id: 2, revision: model.queueRevision)
        #expect(source.requests.count == 3)
    }

    @Test(arguments: ["advance", "edit", "refresh", "shuffle", "replace", "leave", "account"])
    func olderQueueActionsCannotChangeTheActivePlayer(change: String) async throws {
        let (model, source, engine) = try fixture()
        await model.refresh()
        let tracks = source.tracks + source.tracks
        await model.play(tracks, at: 0)
        let revision = model.queueRevision
        switch change {
        case "advance": await model.finished(try #require(engine.currentItem))
        case "edit": model.enqueue(tracks[0], at: .last)
        case "refresh": await model.refresh()
        case "shuffle": model.setMode(PlaybackMode(shuffle: true))
        case "replace": await model.play(tracks, at: 0)
        case "leave":
            model.leave()
            model.isSelected = true
        default:
            await model.disconnect()
            source.active = true
            await model.refresh()
            model.isSelected = true
            await model.play(tracks, at: 0)
        }
        let current = try #require(engine.currentItem)
        let entries = try #require(model.queue).entries
        let upcoming = try #require(model.queue).upcoming
        let requests = source.requests
        model.moveUpcoming(from: [0], to: 2, revision: revision)
        model.removeUpcoming(ids: [3], revision: revision)
        await model.playUpcoming(id: 4, revision: revision)
        #expect(model.queue?.entries == entries)
        #expect(model.queue?.upcoming == upcoming)
        #expect(engine.currentItem === current)
        #expect(source.requests == requests)
    }

    @Test func queueJumpUsesTheUsualAudioFailureAndRetryPath() async throws {
        let (model, source, engine, _) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 0)
        source.denyAudio = true
        await model.playUpcoming(id: 2, revision: model.queueRevision)
        #expect(model.current?.id == "t-3")
        #expect(engine.rate == 0)
        #expect(model.errorMessage?.contains("Play to retry") == true)
        source.denyAudio = false
        model.toggle()
        #expect(engine.rate == 1)
        #expect(model.errorMessage == nil)
        #expect(source.requests == ["library", "t-1", "t-3"])
    }

    @Test func localQueueKeepsDuplicatesAndIgnoresActionsAfterExit() async throws {
        let (library, _, engine) = try fixture()
        await library.refresh()
        #expect(library.pi == nil)
        await library.tryDemo()
        #expect(!library.isDemo)
        let song = try #require(library.catalog.first)
        library.isSelected = true
        await library.play([song, song], at: 0)
        library.enqueue(song, at: .next)
        library.enqueue(song, at: .last)
        let queue = try #require(library.queue)
        #expect(queue.entries.map(\.id) == [0, 2, 1, 3])
        #expect(queue.current.id == 0)
        library.setMode(PlaybackMode(repeatMode: .one))
        let item = try #require(engine.currentItem)
        await library.finished(item)
        #expect(library.queue?.current.id == 0)
        #expect(library.pi?.state == nil)
        await library.disconnect()
        library.enqueue(song, at: .next)
        #expect(library.queue == nil)
        #expect(engine.currentItem == nil)
        #expect(library.playbackTime.value == 0)
    }

    // Same track IDs as the pre-album cache. Only disc two supplies the release tags and cover.
    private func edition(size: Int = 1800) throws -> [SonoraTrack] {
        let data = """
        [
          {"id":"t-1","size":\(size),"title":"Encore","artist":"Guest","album":"Coast","folder":"a","cover":"art",
           "number":1,"disc":2,"discs":2,"album_artist":"Orchéstra","year":2024,"original_year":1991,
           "label":"Blue Door","genre":"Jazz","total_tracks":9,"hz":48000,"bits":24,"seconds":20},
          {"id":"t-2","size":1800,"title":"Intro","artist":"Solo","album":"Coast","folder":"a","cover":"",
           "number":7,"disc":0,"year":0,"hz":48000,"bits":24,"seconds":20},
          {"id":"t-3","size":1800,"title":"Encore","artist":"Guest","album":"Coast","folder":"b","cover":"b",
           "number":1,"year":2015,"hz":48000,"bits":24,"seconds":20}
        ]
        """
        return try JSONDecoder().decode([SonoraTrack].self, from: Data(data.utf8))
    }

    private func thumbnails(_ root: URL) -> [URL] {
        let folder = root.appendingPathComponent("Artwork")
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private func replacingCover(_ track: SonoraTrack, with id: String) throws -> SonoraTrack {
        let data = try JSONEncoder().encode(track)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["cover"] = id
        return try JSONDecoder().decode(SonoraTrack.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func systemFixture(root: URL? = nil) throws
        -> (SonoraPlayer, FakeMusicSource, SystemTestPlayer, TestSystemPlayback) {
        let engine = SystemTestPlayer()
        let source = try FakeMusicSource()
        let system = TestSystemPlayback()
        source.systemPlayback = system
        let model = SonoraPlayer(source: source, player: engine, root: root)
        model.isSelected = true
        return (model, source, engine, system)
    }

    @Test func systemPlaybackUsesOfflineCoverWithoutRequestingMusicOrS3() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (online, source, _, system) = try systemFixture(root: root)
        let bytes = try testRecording()
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        await online.refresh()
        let song = source.tracks[0]
        await online.download([song])
        #expect(system.starts == 0)
        let (offline, server, _, output) = try systemFixture(root: root)
        server.active = false
        await offline.refresh()
        await offline.play([song], at: 0)
        #expect(output.info[MPMediaItemPropertyTitle] as? String == song.title)
        try await waitForCondition { output.info[MPMediaItemPropertyArtwork] is MPMediaItemArtwork }
        #expect(server.artworkCalls == 0)
        #expect(server.requests.isEmpty)
        offline.removeDownload(song)
        #expect(output.info.isEmpty)
        #expect(output.handler == nil)
    }

    @Test func systemPlaybackPublishesOnlyAfterActivationAndFollowsRetagging() async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        #expect(system.starts == 0)
        source.denyAudio = true
        await model.play(source.tracks, at: 1)
        #expect(system.handler == nil)
        source.denyAudio = false
        model.toggle()
        #expect(system.starts == 1)
        #expect(system.info[MPMediaItemPropertyTitle] as? String == "Song 2")
        #expect(system.info[MPMediaItemPropertyArtist] as? String == "Café")
        #expect(system.info[MPMediaItemPropertyAlbumTitle] as? String == "Same title")
        #expect(system.info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int == 1)
        #expect(system.info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 3)
        #expect(system.info[MPMediaItemPropertyPlaybackDuration] as? Double == 20)
        #expect(system.info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(system.info[MPNowPlayingInfoPropertyAssetURL] == nil)
        #expect(system.info[MPNowPlayingInfoPropertyExternalContentIdentifier] == nil)
        let item = try #require(engine.currentItem)
        source.tracks = try edition()
        await model.refresh()
        #expect(system.info[MPMediaItemPropertyTitle] as? String == "Intro")
        #expect(system.info[MPMediaItemPropertyArtist] as? String == "Solo")
        #expect(system.info[MPMediaItemPropertyAlbumTitle] as? String == "Coast")
        #expect(system.starts == 1)
        #expect(engine.currentItem === item)
        try await waitForCondition { system.info[MPMediaItemPropertyArtwork] is MPMediaItemArtwork }
        model.leave()
        #expect(system.handler == nil)
        #expect(system.info.isEmpty)
    }

    @Test func systemPlaybackHandlesTransportAndIgnoresOldCommands() async throws {
        let (model, source, engine, system) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 1)
        let send = try #require(system.handler)
        await send(.play)
        #expect(source.audioActivations == 1)
        await send(.pause)
        await send(.pause)
        #expect(engine.rate == 0)
        #expect(system.info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        await send(.seek(.nan))
        await send(.seek(900))
        await send(.seek(4.5))
        #expect(engine.seeks.withLock { $0 } == [20, 4.5])
        #expect(system.info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 4.5)
        await send(.play)
        await send(.play)
        #expect(source.audioActivations == 2)
        await send(.toggle)
        #expect(engine.rate == 0)
        await send(.toggle)
        #expect(engine.rate == 1)
        await send(.next)
        #expect(model.current?.id == "t-3")
        #expect(!system.canAdvance)
        let last = try #require(system.handler)
        await send(.previous)
        await send(.pause)
        #expect(engine.rate == 1)
        #expect(model.current?.id == "t-3")
        await last(.next)
        #expect(model.current?.id == "t-3")
        model.setMode(PlaybackMode(repeatMode: .queue))
        #expect(system.canAdvance)
        await last(.next)
        #expect(model.current?.id == "t-1")
        let first = try #require(system.handler)
        await first(.previous)
        #expect(model.current?.id == "t-3")
        let stale = try #require(system.handler)
        model.leave()
        await stale(.play)
        await stale(.next)
        #expect(engine.rate == 0)
        #expect(system.info.isEmpty)
        #expect(system.handler == nil)
    }

    @Test func systemPlaybackCannotRestartWhenASlowSkipLosesOwnership() async throws {
        let (model, source, player, system) = try systemFixture()
        await model.refresh()
        await model.play(source.tracks, at: 1)
        let old = try #require(system.handler)
        source.blockFirst = true
        let pending = Task { await old(.previous) }
        try await waitForCondition { source.gate != nil }
        model.leave()
        #expect(system.info.isEmpty)
        model.isSelected = true
        await model.play(source.tracks, at: 2)
        source.gate?.resume()
        source.gate = nil
        await pending.value
        await old(.pause)
        #expect(model.current?.id == "t-3")
        #expect(player.rate == 1)
        #expect(system.starts == 2)
        #expect(system.info[MPMediaItemPropertyTitle] as? String == "Song 3")
        model.leave()
    }

    @Test(arguments: ["logout", "denial", "end", "leave"])
    func systemPlaybackRetiresLateArtworkAndCommands(reason: String) async throws {
        let (model, source, player, system) = try systemFixture()
        await model.refresh()
        source.pausePicture = true
        await model.play(source.tracks, at: 2)
        let old = try #require(system.handler)
        try await waitForCondition { source.artGate != nil }
        switch reason {
        case "logout": await model.disconnect()
        case "denial":
            source.rejectLibrary = true
            await model.refresh()
        case "end": await model.finished(try #require(player.currentItem))
        default: model.leave()
        }
        source.artGate?.resume()
        source.artGate = nil
        await old(.play)
        await old(.previous)
        try await Task.sleep(for: .milliseconds(50))
        #expect(system.info.isEmpty)
        #expect(system.handler == nil)
        #expect(player.rate == 0)
        #expect(source.audioActivations == 1)
    }

    @Test func activateAudioOnlyOnPlayAndResumeAndAllowRetry() async throws {
        let (model, source, engine) = try fixture()
        await model.refresh()
        #expect(source.audioActivations == 0)
        source.denyAudio = true
        await model.play(source.tracks, at: 0)
        #expect(source.audioActivations == 1)
        #expect(model.errorMessage?.contains("audio") == true)
        #expect(!model.isPreparing)
        #expect(engine.timeControlStatus == .paused)
        source.denyAudio = false
        model.toggle()
        #expect(source.audioActivations == 2)
        #expect(model.errorMessage == nil)
        engine.pause()
        model.toggle()
        #expect(source.audioActivations == 3)
        model.leave()
        model.toggle()
        #expect(source.audioActivations == 3)
    }

    private func signInAnchor() throws -> ASPresentationAnchor {
#if os(iOS)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        return UIWindow(windowScene: scene)
#else
        _ = NSApplication.shared
        return NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
#endif
    }

    @Test func replacementSignInFencesOldDownloadsBeforeCredentialWrite() async throws {
        let root = storage()
        let otherRoot = storage()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: otherRoot)
        }
        let (model, source, _) = try fixture(root: root)
        let (other, second, _) = try fixture(root: otherRoot)
        await model.refresh()
        await other.refresh()
        let song = source.tracks[0]
        await model.download([song])
        await other.download([second.tracks[0]])
        source.active = false
        await model.refresh()
        var observed = false
        source.onCredentialWrite = { [weak model] in
            observed = true
            #expect(model?.saved.isEmpty == true)
            #expect(model?.catalog.isEmpty == true)
            #expect(model?.localFile(song) == nil)
            // Model a cold launch with the new credentials before the sign-in task returns.
            let (reopened, _, _) = try fixture(root: root)
            #expect(reopened.saved.isEmpty)
            #expect(reopened.localFile(song) == nil)
            #expect(reopened.catalog.isEmpty)
            #expect(try fixture(root: otherRoot).0.saved.count == 1)
        }
        await model.refresh(signingInFrom: try signInAnchor())
        #expect(observed)
        #expect(model.connected)
        #expect(model.saved.isEmpty)
        #expect(!model.isLoading)
    }

    @Test func rejectedSignInOrFailedKeychainWriteRetainsOfflineLibrary() async throws {
        for failure in [SonoraFailure.forbidden, .signInRequired, .keychain(-1)] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, server, _) = try fixture(root: root)
            await model.refresh()
            let track = server.tracks[0]
            await model.download([track])
            let original = try #require(model.localFile(track))
            server.active = false
            await model.refresh()
            var attempted = false
            if failure != .keychain(-1) { server.loginFailure = failure }
            server.onCredentialWrite = {
                attempted = true
                #expect(SonoraOfflineStore(root: root).file(track) == nil)
                throw failure
            }
            await model.refresh(signingInFrom: try signInAnchor())
            #expect(attempted == (failure == .keychain(-1)))
            #expect(!model.connected)
            #expect(!model.isLoading)
            #expect(model.errorMessage != nil)
            #expect(model.localFile(track) == original)
            let (reopened, _, _) = try fixture(root: root)
            #expect(reopened.localFile(track) == original)
            #expect(await reopened.cover(track) != nil)
        }
    }

    @Test func replacementSignInMustRefuseAnUnwritableBoundaryAndAllowRetry() async throws {
        let root = storage()
        let files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? files.removeItem(at: root)
        }
        let (model, server, _) = try fixture(root: root)
        await model.refresh()
        let song = server.tracks[0]
        await model.download([song])
        server.active = false
        await model.refresh()
        var writes = 0
        server.onCredentialWrite = { writes += 1 }
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        await model.refresh(signingInFrom: try signInAnchor())
        #expect(writes == 0)
        #expect(model.localFile(song) != nil)
        #expect(!model.connected)
        #expect(model.errorMessage != nil)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        await model.refresh(signingInFrom: try signInAnchor())
        #expect(writes == 1)
        #expect(model.connected)
        #expect(model.saved.isEmpty)
    }

    @Test func interruptedRemovalFollowsDownloadsWhenTheContainerMoves() async throws {
        let root = storage()
        let moved = storage()
        let files = FileManager.default
        defer {
            try? files.removeItem(at: root)
            try? files.removeItem(at: moved)
        }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download(source.tracks)
        let track = source.tracks[0]
        let relative = try #require(model.localFile(track)).deletingLastPathComponent().lastPathComponent
        let album = root.appendingPathComponent(relative)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: album.path)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: album.path)
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: moved.appendingPathComponent(relative).path)
        }
        await model.disconnect()
        #expect(model.errorMessage != nil)
        try files.moveItem(at: root, to: moved)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: moved.appendingPathComponent(relative).path)
        let (reopened, _, _) = try fixture(root: moved)
        #expect(reopened.saved.isEmpty)
        #expect(reopened.localFile(track) == nil)
        #expect(!files.fileExists(atPath: moved.path))
        try SonoraOfflineStore(root: root).clear()
    }

    @Test func replacementSignInRemovesUnlistedFilesBeforeTheNextCatalog() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        let unlisted = root.appendingPathComponent("unlisted", isDirectory: true)
        try FileManager.default.createDirectory(at: unlisted, withIntermediateDirectories: true)
        let file = unlisted.appendingPathComponent("audio.flac")
        try Data("fLaC".utf8).write(to: file)
        #expect(model.saved.isEmpty)
        await model.refresh(signingInFrom: try signInAnchor())
        #expect(source.signIns == 1)
        #expect(source.requests == ["library"])
        #expect(model.connected)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func cancelledLoginPreservesDownloadsAndNewLoginSeparatesAccounts() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, server, engine) = try fixture(root: root)
        await model.refresh()
        let song = server.tracks[0]
        await model.download([song])
        let local = try #require(model.localFile(song))
        server.active = false
        await model.refresh()
        #expect(!model.connected)
        let anchor = try signInAnchor()
        server.cancelLogin = true
        await model.refresh(signingInFrom: anchor)
        #expect(model.localFile(song) == local)
        #expect(!model.connected)
        server.cancelLogin = false
        await model.refresh(signingInFrom: anchor)
        #expect(server.signIns == 2)
        #expect(model.connected)
        #expect(model.saved.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: local.path))
        #expect(engine.currentItem == nil)
        #expect(!model.isLoading)
    }

    @Test func refreshRetagsTheLiveQueueWithoutReopeningThePlayerItem() async throws {
        let (model, source, engine) = try fixture()
        await model.refresh()
        let old = source.tracks
        await model.play([old[0], old[1], old[0], old[2]], at: 1)
        engine.pause()
        let item = try #require(engine.currentItem)
        let mode = PlaybackMode(shuffle: true, repeatMode: .queue)
        model.setMode(mode)
        let before = try #require(model.queue)
        source.tracks = try edition()
        source.tracks[0] = try replacingCover(source.tracks[0], with: "art-release-v2")
        await model.refresh()
        let after = try #require(model.queue)
        #expect(after.entries.map(\.id) == before.entries.map(\.id))
        #expect(after.current.id == before.current.id)
        #expect(after.originalIndices == before.originalIndices)
        #expect(after.mode == mode)
        #expect(model.current?.title == "Intro")
        #expect(model.current?.artist == "Solo")
        #expect(model.current?.albumArtist == "Orchéstra")
        #expect(model.current?.cover == "art-release-v2")
        #expect(after.entries.filter { $0.track.id == "t-1" }.map(\.track.title) == ["Encore", "Encore"])
        #expect(after.entries.first { $0.track.id == "t-3" }?.track.cover == "b")
        #expect(engine.currentItem === item)
        #expect(engine.rate == 0)
        #expect(source.requests == ["library", "t-2", "library"])
        #expect(source.artworkCalls == 0)
        await model.refresh()
        #expect(engine.currentItem === item)
        #expect(model.queue?.entries.map(\.id) == before.entries.map(\.id))
    }

    @Test func refreshDropsOnlyObsoleteOccurrencesAroundThePlayingSong() async throws {
        for removed in [true, false] {
            let (model, source, engine) = try fixture()
            await model.refresh()
            let old = source.tracks
            await model.play([old[0], old[1], old[0], old[2], old[1], old[2]], at: 1)
            let item = try #require(engine.currentItem)
            model.setMode(PlaybackMode(shuffle: true, repeatMode: .queue))
            let before = try #require(model.queue)
            source.tracks = try edition(size: removed ? 1800 : 2100)
            source.limited = removed
            await model.refresh()
            let after = try #require(model.queue)
            #expect(after.entries.map(\.id) == before.entries.filter { $0.track.id != "t-1" }.map(\.id))
            #expect(after.current.id == 1)
            #expect(after.index == 0)
            #expect(after.mode == before.mode)
            #expect(after.originalIndices.map { after.entries[$0].id } == [1, 3, 4, 5])
            #expect(model.isSelected)
            #expect(engine.currentItem === item)
            #expect(source.requests == ["library", "t-2", "library"])
            model.setMode(PlaybackMode())
            #expect(model.queue?.entries.map(\.id) == [1, 3, 4, 5])
            await model.step(1)
            #expect(model.current?.id == "t-3")
            #expect(model.current?.artist == "Guest")
            model.leave()
        }
    }

    @Test func refreshDistinguishesUnavailableCatalogFromLostCurrentVersion() async throws {
        for removed in [true, false] {
            let (model, source, engine) = try fixture()
            await model.refresh()
            await model.play(source.tracks, at: 0)
            let item = try #require(engine.currentItem)
            source.offline = true
            await model.refresh()
            #expect(engine.currentItem === item)
            #expect(model.queue?.entries.count == 3)
            source.offline = false
            source.tracks = try edition(size: removed ? 1800 : 2100)
            source.limited = removed
            await model.refresh()
            #expect(model.queue == nil)
            #expect(engine.currentItem == nil)
            #expect(!model.isSelected)
        }
    }

    private func waitForCondition(_ ready: () -> Bool) async throws {
        for _ in 0..<200 where !ready() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }

    @Test func refreshRepairsClosedDownloadedAlbumsAndRevertsToOriginalArtwork() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        let release = try edition()
        source.tracks = release
        await model.refresh()
        await model.download(Array(release.prefix(2)))
        let original = source.picture
        let file = try #require(model.localFile(release[1]))
        let audio = try Data(contentsOf: file)
        let initialInode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        let store = SonoraOfflineStore(root: root)
        let custom = "art-" + String(repeating: "7", count: 64) + "-ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        source.picture = try makeTestCover(width: 4)
        source.tracks = try release.map { $0.folder == "a" ? try replacingCover($0, with: custom) : $0 }
        await model.refresh()
        try await waitForCondition { FileManager.default.fileExists(atPath: store.artworkFile(custom).path) }
        #expect(source.artworkIDs == ["art", custom])
        #expect(thumbnails(root).count == 1)
        let (cold, offline, _) = try fixture(root: root)
        offline.active = false
        await cold.refresh()
        #expect(await cold.cover(release[1]) == source.picture)
        #expect(offline.artworkCalls == 0)
        #expect(await cold.cover(release[2]) == nil)
        source.tracks = release
        source.picture = original
        await model.refresh()
        try await waitForCondition { FileManager.default.fileExists(atPath: store.artworkFile("art").path) }
        #expect(source.artworkIDs == ["art", custom, "art"])
        #expect(try Data(contentsOf: store.artworkFile("art")) == original)
        #expect(thumbnails(root).count == 1)
        source.tracks[0] = try replacingCover(release[0], with: "")
        await model.refresh()
        #expect(thumbnails(root).isEmpty)
        #expect(model.saved["t-2"]?.cover == "")
        #expect(try Data(contentsOf: file) == audio)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == initialInode)
        #expect(source.transferCount == 2)
    }

    @Test func refreshRetriesMissingOrCorruptThumbnailsWithoutAnotherAudioTransfer() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        source.tracks = try edition()
        await model.refresh()
        let song = source.tracks[1]
        source.artworkFailure = .serviceUnavailable
        await model.download([song])
        #expect(thumbnails(root).isEmpty)
        await model.refresh()
        try await waitForCondition { source.artworkCalls >= 2 }
        #expect(model.errorMessage == nil)
        #expect(model.localFile(song) != nil)
        source.artworkFailure = nil
        await model.refresh()
        try await waitForCondition { !thumbnails(root).isEmpty }
        let thumb = try #require(thumbnails(root).first)
        #expect(try Data(contentsOf: thumb) == source.picture)
        try Data("invalid".utf8).write(to: thumb)
        await model.refresh()
        try await waitForCondition { (try? Data(contentsOf: thumb)) == source.picture }
        #expect(source.artworkIDs == ["art", "art", "art", "art"])
        #expect(source.transferCount == 1)
        #expect(try fixture(root: storage()).0.saved.isEmpty)
    }

    @Test func refreshSharesOneRepairWithVisibleRowsAndIgnoresOldArtwork() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        let song = source.tracks[0]
        await model.refresh()
        await model.download([song])
        source.pausePicture = true
        source.tracks[0] = try replacingCover(song, with: "art-delayed")
        await model.refresh()
        #expect(!model.isLoading)
        try await waitForCondition { source.artGate != nil }
        let gate = try #require(source.artGate)
        let visible = Task { await model.cover(song) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(source.artworkIDs == ["art", "art-delayed"])
        source.pausePicture = false
        source.picture = try makeTestCover(width: 8)
        source.tracks[0] = try replacingCover(song, with: "art-current")
        await model.refresh()
        gate.resume()
        #expect(await visible.value == nil)
        let target = SonoraOfflineStore(root: root).artworkFile("art-current")
        try await waitForCondition { FileManager.default.fileExists(atPath: target.path) }
        #expect(source.artworkIDs == ["art", "art-delayed", "art-current"])
        #expect(thumbnails(root).count == 1)
        #expect(try Data(contentsOf: target) == source.picture)
        #expect(source.transferCount == 1)
    }

    @Test func refreshRepairRespectsRemovalLogoutAndExplicitDenial() async throws {
        for action in ["remove", "disconnect", "deny", "offline"] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, source, _) = try fixture(root: root)
            let song = source.tracks[0]
            await model.refresh()
            await model.download([song])
            source.tracks[0] = try replacingCover(song, with: "art-changed")
            if action == "deny" {
                source.artworkFailure = .forbidden
                await model.refresh()
                try await waitForCondition { !model.hasLibrary }
                #expect(!FileManager.default.fileExists(atPath: root.path))
                continue
            }
            source.pausePicture = true
            await model.refresh()
            try await waitForCondition { source.artGate != nil }
            let gate = try #require(source.artGate)
            let visible = Task { await model.cover(song) }
            try await Task.sleep(for: .milliseconds(25))
            switch action {
            case "remove": model.removeDownload(song)
            case "disconnect": await model.disconnect()
            default:
                source.offline = true
                await model.refresh()
            }
            gate.resume()
            _ = await visible.value
            #expect(thumbnails(root).isEmpty)
            #expect(try fixture(root: root).0.saved.isEmpty == (action != "offline"))
            #expect(source.artworkIDs == ["art", "art-changed"])
        }
    }

    @Test func recentArtworkStaysBoundedAndEvictedDownloadsUseDisk() async throws {
        for limit in [128, 32] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, source, _) = try fixture(root: root)
            if limit == 32 {
                // Use a full MiB per thumbnail to exercise the byte budget independently of the count.
                let extra = (1 << 20) - source.picture.count
                source.picture.append(Data(repeating: 0, count: extra))
                try #require(SonoraThumbnail.make(source.picture)?.count == 1 << 20)
            }
            source.tracks = try (0...limit).map { number in
                let raw = """
                {"id":"p-\(number)","title":"A","album":"B","artist":"C","number":1,"size":1800,"hz":48000,"bits":24,"seconds":20,"cover":"art-\(number)","folder":"release-\(number)"}
                """
                return try JSONDecoder().decode(SonoraTrack.self, from: Data(raw.utf8))
            }
            let songs = source.tracks
            await model.refresh()
            await model.download([songs[1]])
            for song in songs.prefix(limit) { _ = await model.cover(song) }
            #expect(source.artworkCalls == limit)
            _ = await model.cover(songs[0])
            _ = await model.cover(songs[limit])
            _ = await model.cover(songs[0])
            #expect(source.artworkCalls == limit + 1)
            // The oldest image belongs to a downloaded track, so the file is sufficient.
            #expect(await model.cover(songs[1]) == source.picture)
            #expect(source.artworkCalls == limit + 1)
            // Loading the on-disk image promotes it and evicts the oldest unsaved release.
            _ = await model.cover(songs[2])
            #expect(source.artworkIDs.filter { $0 == "art-2" }.count == 2)
            #expect(source.transferCount == 1)
        }
    }

    @Test func oneReleaseThumbnailServesLibraryPlayerAndPartialOfflineAlbums() async throws {
        for ownCover in ["", "per-track-id"] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, server, _) = try fixture(root: root)
            server.tracks = try edition()
            server.tracks[0] = try replacingCover(server.tracks[0], with: ownCover)
            server.tracks[1] = try replacingCover(server.tracks[1], with: "front")
            await model.refresh()
            let chosen = server.tracks[0]
            await model.download([chosen])
            #expect(server.artworkIDs == ["front"])
            #expect(model.saved[chosen.id]?.cover == "front")
            #expect(thumbnails(root).count == 1)
            #expect(await model.cover(chosen) == server.picture)
            #expect(server.artworkCalls == 1)
            for expired in [true, false] {
                let (offline, source, _) = try fixture(root: root)
                source.offline = true
                source.active = !expired
                await offline.refresh()
                let only = try #require(offline.catalog.first)
                #expect(only.id == chosen.id)
                #expect(await offline.cover(only) == server.picture)
                #expect(source.artworkCalls == 0)
                #expect(await offline.cover(server.tracks[2]) == nil)
            }
            let (otherRoot, _, _) = try fixture(root: storage())
            #expect(await otherRoot.cover(chosen) == nil)
        }
    }

    @Test func browsingDoesNotWriteAndLastRemovalCollectsSharedArtwork() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, server, _) = try fixture(root: root)
        server.tracks = try edition()
        await model.refresh()
        #expect(await model.cover(server.tracks[0]) == server.picture)
        #expect(thumbnails(root).isEmpty)
        await model.download(Array(server.tracks.prefix(2)))
        #expect(server.artworkCalls == 1)
        #expect(thumbnails(root).count == 1)
        await model.download([server.tracks[2]])
        #expect(server.artworkIDs == ["art", "b"])
        #expect(thumbnails(root).count == 2)
        model.removeDownload(server.tracks[0])
        #expect(thumbnails(root).count == 2)
        let (cold, _, _) = try fixture(root: root)
        #expect(await cold.cover(server.tracks[1]) == server.picture)
        model.removeDownload(server.tracks[1])
        #expect(thumbnails(root).count == 1)
        await model.disconnect()
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(await model.cover(server.tracks[2]) == nil)
    }

    @Test func coverChangesAndOfflineFallbackDoNotRedownloadTheFLAC() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, server, _) = try fixture(root: root)
        await model.refresh()
        let song = server.tracks[0]
        await model.download([song])
        let first = server.picture
        let image = try #require(thumbnails(root).first)
        server.artworkFailure = .serviceUnavailable
        await model.refresh()
        #expect(await model.cover(song) == first)
        #expect(model.errorMessage == nil)
        server.artworkFailure = nil
        server.picture = try makeTestCover(width: 4)
        await model.refresh()
        #expect(await model.cover(song) == server.picture)
        #expect(try Data(contentsOf: image) == server.picture)
        #expect(server.artworkCalls == 3)
        server.tracks[0] = try replacingCover(song, with: "next")
        await model.refresh()
        #expect(!FileManager.default.fileExists(atPath: image.path))
        #expect(await model.cover(song) == server.picture)
        #expect(server.artworkIDs.last == "next")
        #expect(thumbnails(root).count == 1)
        #expect(server.transferCount == 1)
        #expect(model.localFile(song) != nil)
    }

    @Test func offlineArtworkCanBeRepairedAndInvalidImagesDoNotBlockAudio() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        source.picture = Data("invalid".utf8)
        await model.refresh()
        let track = source.tracks[0]
        await model.download([track])
        #expect(model.localFile(track) != nil)
        #expect(model.errorMessage == nil)
        #expect(thumbnails(root).isEmpty)
        #expect(await model.cover(track) == nil)
        source.picture = try makeTestCover(width: 1024)
        let data = try #require(await model.cover(track))
#if os(iOS)
        let thumbnail = try #require(UIImage(data: data)?.cgImage)
        #expect(thumbnail.width == 512)
        #expect(thumbnail.height == 256)
#else
        let thumbnail = try #require(NSBitmapImageRep(data: data))
        #expect(thumbnail.pixelsWide == 512)
        #expect(thumbnail.pixelsHigh == 256)
#endif
        let stored = try #require(thumbnails(root).first)
        #expect(try Data(contentsOf: stored) == data)
        try Data("bad".utf8).write(to: stored)
        let (reopened, server, _) = try fixture(root: root)
        #expect(await reopened.cover(track) == nil)
        #expect(server.artworkCalls == 0)
        await reopened.refresh()
        #expect(await reopened.cover(track) == server.picture)
        #expect(try Data(contentsOf: stored) == server.picture)
        #expect(server.transferCount == 0)
    }

    @Test func explicitCoverDenialClearsLocalDataAndActivePlayback() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download([source.tracks[0]])
        await model.play(source.tracks, at: 0)
        source.artworkFailure = .forbidden
        await model.refresh()
        #expect(await model.cover(source.tracks[0]) == nil)
        #expect(!model.hasLibrary)
        #expect(model.queue == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func downloadedArtworkAppearsBeforeSlowRefreshAndUpdatesOnce() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (initial, original, _) = try fixture(root: root)
        await initial.refresh()
        let song = original.tracks[0]
        await initial.download([song])
        let (cold, server, _) = try fixture(root: root)
        server.picture = try makeTestCover(width: 4)
        server.pausePicture = true
        await cold.refresh()
        var shown: [Data] = []
        let render = Task { await cold.showCover(song) { shown.append($0) } }
        for _ in 0..<200 where server.artGate == nil { try await Task.sleep(for: .milliseconds(5)) }
        let gate = try #require(server.artGate)
        #expect(shown == [original.picture])
        server.pausePicture = false
        gate.resume()
        await render.value
        #expect(shown == [original.picture, server.picture])
        #expect(server.artworkCalls == 1)
        #expect(server.transferCount == 0)
        var repeatView: [Data] = []
        await cold.showCover(song) { repeatView.append($0) }
        #expect(repeatView == [server.picture])
        #expect(server.artworkCalls == 1)
    }

    @Test func artworkResponseMustBelongToTheLatestCatalog() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, server, _) = try fixture(root: root)
        await model.refresh()
        let song = server.tracks[0]
        server.pausePicture = true
        let job = Task { await model.cover(song) }
        for _ in 0..<100 where server.artGate == nil { try await Task.sleep(for: .milliseconds(5)) }
        let gate = try #require(server.artGate)
        server.pausePicture = false
        server.tracks[0] = try replacingCover(song, with: "new")
        await model.refresh()
        gate.resume()
        #expect(await job.value == nil)
        #expect(await model.cover(song) == server.picture)
        #expect(server.artworkIDs == ["art", "new"])
    }

    @Test func latePictureCannotRestoreDeletedDownloadsOrCrossSessions() async throws {
        for signOut in [false, true] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, server, _) = try fixture(root: root)
            server.artworkFailure = .serviceUnavailable
            await model.refresh()
            let track = server.tracks[0]
            await model.download([track])
            server.artworkFailure = nil
            server.pausePicture = true
            let job = Task { await model.cover(track) }
            for _ in 0..<100 where server.artGate == nil { try await Task.sleep(for: .milliseconds(5)) }
            let gate = try #require(server.artGate)
            if signOut { await model.disconnect() } else { model.removeDownload(track) }
            gate.resume()
            let reply = await job.value
            if signOut { #expect(reply == nil) }
            #expect(thumbnails(root).isEmpty)
            #expect(try fixture(root: root).0.saved.isEmpty)
        }
    }

    @Test func staleRemovalCannotHideANewerOnlineCatalog() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        let old = source.tracks[0]
        await model.download([old])
        source.limited = true
        await model.refresh()
        model.removeDownload(old)
        #expect(model.catalog.map(\.id) == ["t-2", "t-3"])
        #expect(model.releases.flatMap(\.tracks).map(\.id) == ["t-2", "t-3"])
        await model.download([source.tracks[1]])
        #expect(model.saved.keys.sorted() == ["t-2"])
    }

    @Test func refreshRepairsAStaleDownloadBadgeWhenAudioIsGone() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        let track = source.tracks[0]
        await model.download([track])
        try FileManager.default.removeItem(at: #require(model.localFile(track)))
        await model.refresh()
        #expect(model.saved[track.id] == nil)
        #expect(model.catalog.count == 3)
        await model.download([track])
        #expect(model.localFile(track) != nil)
        #expect(source.transferCount == 2)
    }

    @Test func filteredAlbumHeaderRetainsCompleteDownloadAndCover() throws {
        let tracks = try edition()
        func header(_ query: String, _ input: [SonoraTrack]) throws -> SharedGroup {
            let rows = SharedCatalog.songs(music: [], remote: input, saved: [], scope: .s3,
                                           query: query, sort: .title)
            return try #require(SharedCatalog.groups(rows, byArtist: false).first)
        }
        let group = try header("intro", tracks)
        #expect(group.songs.map(\.id) == ["s3:t-2"])
        #expect(group.albumTracks.map(\.id) == ["t-2", "t-1"])
        #expect(group.albumArtist == "Orchéstra")
        #expect(group.albumDetails == "1991 · 2024 edition · Jazz · Blue Door · 2 discs")
        #expect(group.songs.first?.release?.coverTrack?.id == "t-1")
        #expect(group.songs.first?.albumPosition == "1.07")
        #expect(try header("guest jazz", tracks).songs.first?.albumPosition == "2.01")
        #expect(try header("2015", tracks).albumDetails == "2015")
        let older = try header("song 1", FakeMusicSource().tracks)
        #expect(older.albumArtist == "Café")
        #expect(older.albumDetails.isEmpty)
        #expect(older.songs.first?.albumPosition == "1")
    }

    @Test func partialAlbumOfflineKeepsReleaseTagsAndOnlyTheRequestedTrack() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        source.tracks = try edition()
        await model.refresh()
        await model.download([source.tracks[1]])
        #expect(source.transferCount == 1)
        let (offline, _, _) = try fixture(root: root)
        offline.query = "orchestra solo 1991"
        #expect(offline.albums.flatMap(\.tracks).map(\.id) == ["t-2"])
        #expect(offline.catalog.map(\.artist) == ["Solo"])
    }

    @Test func failedMetadataRefreshRetainsTheOriginalAndCanRetry() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        let old = source.tracks[0]
        await model.download([old])
        let file = try #require(model.localFile(old))
        let folder = file.deletingLastPathComponent()
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        source.tracks = try edition()
        await model.refresh()
        #expect(model.errorMessage != nil)
        #expect(model.localFile(old) == file)
        #expect(try fixture(root: root).0.saved[old.id] == old)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await model.refresh()
        #expect(model.errorMessage == nil)
        #expect(try fixture(root: root).0.saved[old.id] == source.tracks[0])
        #expect(source.transferCount == 1)
    }

    @Test func multiDiscQueueAndSearchRespectReleaseAndPerformer() async throws {
        let (model, source, _) = try fixture()
        source.tracks = try edition()
        await model.refresh()
        func rows(_ query: String, _ scope: CatalogScope = .s3) -> [SharedSong] {
            SharedCatalog.songs(music: [], remote: model.catalog, saved: ["t-2"], scope: scope,
                                query: query, sort: .album)
        }
        let album = try #require(SharedCatalog.groups(rows(""), byArtist: false).first { $0.id == "s3:a" })
        #expect(album.songs.map(\.id) == ["s3:t-2", "s3:t-1"])
        #expect(rows("").filter { $0.remote?.folder == "a" }.map(\.id) == ["s3:t-2", "s3:t-1"])
        #expect(SharedCatalog.groups(rows(""), byArtist: true).map(\.title) == ["Guest", "Solo"])
        #expect(rows("1991 2024 blue orchestra jazz").map(\.id) == ["s3:t-2", "s3:t-1"])
        #expect(rows("solo jazz", .downloaded).map(\.id) == ["s3:t-2"])
        #expect(rows("guest 2015").map(\.id) == ["s3:t-3"])
        #expect(rows("solo 2015").isEmpty)
        model.query = "orchestra"
        #expect(model.albums.flatMap(\.tracks).map(\.id) == ["t-2", "t-1"])
        await model.play(album.songs.compactMap(\.remote), at: 0)
        #expect(model.current?.id == "t-2")
        await model.step(1)
        #expect(model.current?.id == "t-1")
    }

    @Test func refreshUpgradesLegacyDownloadsWithoutRewritingAudio() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download(source.tracks)
        let file = try #require(model.localFile(source.tracks[0]))
        let json = file.deletingLastPathComponent().appendingPathComponent("track.json")
        let bytes = try Data(contentsOf: file)
        let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        let (online, server, _) = try fixture(root: root)
        #expect(online.saved["t-1"]?.title == "Song 1")
        server.tracks = try edition()
        await online.refresh()
        #expect(online.saved["t-1"] == server.tracks[0])
        let first = try Data(contentsOf: json)
        let dict = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(dict["album_artist"] as? String == "Orchéstra")
        #expect(dict["total_tracks"] as? Int == 9)
        let stamp = try FileManager.default.attributesOfItem(atPath: json.path)[.modificationDate] as? Date
        await online.refresh()
        #expect(try FileManager.default.attributesOfItem(atPath: json.path)[.modificationDate] as? Date == stamp)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == inode)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(server.transferCount == 0)
        let (offline, disconnected, _) = try fixture(root: root)
        disconnected.offline = true
        await offline.refresh()
        #expect(offline.catalog.map(\.id) == ["t-2", "t-1", "t-3"])
        offline.query = "1991 blue"
        #expect(offline.albums.flatMap(\.tracks).map(\.id) == ["t-2", "t-1"])
        #expect(try fixture(root: storage()).0.saved.isEmpty)
    }

    @Test func refreshDuringTransferPublishesOnlyCurrentVersion() async throws {
        for changedSize in [false, true] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, source, _) = try fixture(root: root)
            await model.refresh()
            let old = source.tracks[0]
            source.blockedTransfer = true
            let task = Task { await model.download([old]) }
            for _ in 0..<100 where source.gate == nil { try await Task.sleep(for: .milliseconds(5)) }
            let gate = try #require(source.gate)
            source.tracks = try edition(size: changedSize ? 1900 : 1800)
            await model.refresh()
            gate.resume()
            await task.value
            let wanted: SonoraTrack? = changedSize ? nil : source.tracks[0]
            #expect(model.saved["t-1"] == wanted)
            #expect(try fixture(root: root).0.saved["t-1"] == wanted)
            #expect(model.progress.isEmpty)
            #expect(source.transferCount == 1)
        }
    }

    @Test func groupsByFolderAndFindsAccentedArtists() async throws {
        let (model, source, _) = try fixture()
        source.active = false
        await model.refresh()
        #expect(source.requests.isEmpty)
        source.active = true
        await model.refresh()
        #expect(model.connected)
        #expect(model.albums.map(\.tracks.count) == [2, 1])
        model.query = "cafe 2"
        #expect(model.albums.flatMap(\.tracks).map(\.id) == ["t-2"])
        #expect(source.requests == ["library"])
    }

    @Test func queueRespectsRepeatAndIgnoresOldEndEvents() async throws {
        let (model, source, engine) = try fixture()
        await model.refresh()
        await model.play(source.tracks, at: 1)
        let first = try #require(engine.currentItem)
        #expect(model.current?.id == "t-2")
        await model.finished(first)
        #expect(model.current?.id == "t-3")
        await model.finished(first)
        #expect(source.requests == ["library", "t-2", "t-3"])
        model.setMode(PlaybackMode(repeatMode: .queue))
        await model.step(1)
        #expect(model.current?.id == "t-1")
        model.setMode(PlaybackMode(repeatMode: .one))
        let item = try #require(engine.currentItem)
        await model.finished(item)
        #expect(model.current?.id == "t-1")
        await model.step(1)
        #expect(model.current?.id == "t-2")
        model.leave()
        #expect(engine.rate == 0)
    }

    @Test func preparedQueueFixtureHasAPlayableTwentySecondAudioTrack() async throws {
        let source = try FakeMusicSource()
        let item = try await source.prepare(source.tracks[0])
        let audio = try await item.asset.loadTracks(withMediaType: .audio)
        let duration = try await item.asset.load(.duration)
        #expect(audio.count == 1)
        #expect(abs(duration.seconds - 20) < 0.001)
    }

    @Test func olderPreparationCannotReplaceNewSongOrRestartAfterLeaving() async throws {
        for leave in [false, true] {
            let (model, source, engine) = try fixture()
            await model.refresh()
            source.blockFirst = true
            let slow = Task { await model.play(source.tracks, at: 0) }
            for _ in 0..<100 where source.gate == nil { try await Task.sleep(for: .milliseconds(5)) }
            let gate = try #require(source.gate)
            if leave { model.leave() } else { await model.play(source.tracks, at: 1) }
            let item = engine.currentItem
            gate.resume()
            await slow.value
            #expect(engine.currentItem === item)
            if leave { #expect(engine.rate == 0) } else { #expect(model.current?.id == "t-2") }
        }
    }

    @Test func leavingPausesAndRejectsLateActionsUntilReselected() async throws {
        let (model, source, engine) = try fixture()
        await model.refresh()
        await model.play(source.tracks, at: 1)
        let item = try #require(engine.currentItem)
        model.leave()
        #expect(engine.currentItem === item)
        #expect(engine.rate == 0)
        await model.finished(item)
        await model.step(1)
        await model.play(source.tracks, at: 0)
        #expect(source.requests == ["library", "t-2"])
        #expect(model.current?.id == "t-2")
        model.isSelected = true
        #expect(engine.rate == 0)
        #expect(engine.currentItem === item)
    }

    @Test func expiredSessionBlocksReopeningLibrary() async throws {
        let (model, source, engine) = try fixture()
        await model.refresh()
        await model.play(source.tracks, at: 0)
        model.leave()
        source.active = false
        model.isSelected = true
        await model.refresh()
        #expect(engine.currentItem == nil)
        #expect(model.albums.isEmpty)
        #expect(model.queue == nil)
        #expect(!model.connected)
    }

    @Test func disconnectAndExpiryClearPlaybackAndArtwork() async throws {
        for expires in [true, false] {
            let (model, source, engine) = try fixture()
            await model.refresh()
            await model.play(source.tracks, at: 1)
            let data = await model.cover(source.tracks[0])
            #expect(data == source.picture)
            _ = await model.cover(source.tracks[1])
            #expect(source.artworkCalls == 1)
            if expires {
                source.rejectLibrary = true
                await model.refresh()
            } else {
                source.failLogout = true
                await model.disconnect()
            }
            #expect(!model.connected)
            #expect(engine.currentItem == nil)
            #expect(model.queue == nil)
            #expect(model.albums.isEmpty)
            #expect(model.errorMessage != nil)
            let after = await model.cover(source.tracks[0])
            #expect(after == nil)
        }
    }

    @Test func oneLibrarySearchAndSourceFilters() throws {
        let source = try FakeMusicSource()
        let song = try libraryTestSong(1, "Song 10", "Café", "Same title")
        func list(_ scope: CatalogScope, _ query: String = "") -> [SharedSong] {
            SharedCatalog.songs(music: [song], remote: source.tracks, saved: ["t-2"], scope: scope,
                                query: query, sort: .title)
        }
        #expect(list(.all).map(\.title) == ["Song 1", "Song 2", "Song 3", "Song 10"])
        #expect(list(.s3, "cafe 2").map(\.id) == ["s3:t-2"])
        #expect(list(.downloaded).map(\.id) == ["s3:t-2"])
        #expect(list(.music).map(\.id) == ["music:s1"])
        #expect(list(.all, "cafe same").count == 4)
    }

    @Test func albumsKeepTheirSourceAndFolderWhileArtistsMerge() throws {
        let source = try FakeMusicSource()
        let song = try libraryTestSong(1, "Song 10", "Café", "Same title")
        let rows = SharedCatalog.songs(music: [song], remote: source.tracks.reversed(),
                                       saved: [], scope: .all, query: "", sort: .title)
        let albums = SharedCatalog.groups(rows, byArtist: false)
        #expect(albums.map(\.songs.count).sorted() == [1, 1, 2])
        #expect(albums.first { $0.songs.count == 2 }?.songs.map(\.id) == ["s3:t-1", "s3:t-2"])
        #expect(SharedCatalog.groups(rows, byArtist: true).map(\.songs.count) == [4])
    }

    @Test(arguments: ["batch", "single", "stream", "library", "artwork"])
    func expiryAfterSessionCheckKeepsCompletedDownloads(operation: String) async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, engine) = try fixture(root: root)
        source.tracks = try edition()
        await model.refresh()
        let saved = source.tracks[0]
        await model.download([saved])
        let file = try #require(model.localFile(saved))
        let original = try Data(contentsOf: file)
        source.expireDuringRequest = true
        switch operation {
        case "single":
            await model.download([source.tracks[1]])
            #expect(source.transferCount == 2)
        case "batch":
            await model.download(Array(source.tracks.dropFirst()))
            #expect(source.transferCount == 2)
        case "stream": await model.play(source.tracks, at: 1)
        case "library": await model.refresh()
        default: _ = await model.cover(source.tracks[2])
        }
        #expect(!model.connected)
        #expect(model.errorMessage?.contains("offline") == true)
        #expect(model.queue == nil)
        #expect(engine.currentItem == nil)
        #expect(model.progress.isEmpty)
        #expect(model.catalog.map(\.id) == [saved.id])
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!entries.contains { $0.hasPrefix(".partial-") })
        let (offline, server, _) = try fixture(root: root)
        server.active = false
        await offline.refresh()
        #expect(offline.saved.keys.sorted() == [saved.id])
        #expect(try Data(contentsOf: #require(offline.localFile(saved))) == original)
        #expect(await offline.cover(saved) != nil)
        #expect(server.requests.isEmpty)
        #expect(server.artworkCalls == 0)
    }

    @Test func localExpiryWhileBrowsingDoesNotDeleteSavedFiles() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download([source.tracks[0]])
        source.active = false
        _ = await model.cover(source.tracks[1])
        #expect(!model.connected)
        #expect(model.saved.count == 1)
        #expect(model.localFile(source.tracks[0]) != nil)
        #expect(model.catalog.map(\.id) == ["t-1"])
    }

    @Test func onlineCatalogCannotResurrectMissingDownloads() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download([source.tracks[0], source.tracks[1]])
        let (reopened, server, _) = try fixture(root: root)
        server.limited = true
        await reopened.refresh()
        #expect(reopened.catalog.map(\.id) == ["t-2", "t-3"])
        #expect(reopened.saved.keys.sorted() == ["t-2"])
        #expect(reopened.localFile(source.tracks[0]) == nil)
        #expect(try fixture(root: root).0.saved.keys.sorted() == ["t-2"])
    }

    @Test func visibleRowsShareArtworkRequests() async throws {
        let (model, source, _) = try fixture()
        source.slowArt = true
        await model.refresh()
        let tasks = source.tracks.map { track in Task { await model.cover(track) } }
        for task in tasks { #expect(await task.value != nil) }
        #expect(source.artworkCalls == 1)
    }

    @Test func serverDenialRemovesTheLocalCatalogAndTrack() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download([source.tracks[0]])
        let file = try #require(model.localFile(source.tracks[0]))
        source.rejectLibrary = true
        await model.refresh()
        #expect(!model.hasLibrary)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    private func storage() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test func originalsSurviveRestartAndPlayWithoutNetwork() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download([source.tracks[0], source.tracks[0], source.tracks[1]])
        #expect(source.transferCount == 2)
        let url = try #require(model.localFile(source.tracks[0]))
        #expect(try Data(contentsOf: url).count == 1800)
        #expect(url.pathExtension == "flac")
        #expect(model.saved.count == 2)
        let (another, _, _) = try fixture(root: storage())
        #expect(another.saved.isEmpty)
        for expired in [true, false] {
            let (reopened, server, engine) = try fixture(root: root)
            server.offline = true
            server.active = !expired
            await reopened.refresh()
            #expect(reopened.catalog.count == 2)
            await reopened.play([server.tracks[0]], at: 0)
            #expect((engine.currentItem?.asset as? AVURLAsset)?.url == url)
            #expect(!server.requests.contains("t-1"))
            reopened.leave()
        }
        model.removeDownload(source.tracks[0])
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(model.saved.count == 1)
        #expect(model.catalog.count == 3)
        await model.disconnect()
        #expect(model.saved.isEmpty)
        #expect(try fixture(root: root).0.saved.isEmpty)
    }

    @Test func sliderRequestsAnExactTimeInBothDirections() throws {
        let player = SeekRecorder()
        let model = SonoraPlayer(source: try FakeMusicSource(), player: player)
        model.seek(19.25)
        model.seek(2.5)
        let calls = player.calls.withLock { $0 }
        #expect(calls.map { $0.0.seconds } == [19.25, 2.5])
        #expect(calls.allSatisfy { $0.1 == .zero && $0.2 == .zero })
    }

    private func testRecording(seconds: Int = 1) throws -> Data {
        let file = storage().appendingPathExtension("flac")
        defer { try? FileManager.default.removeItem(at: file) }
        let audio = try AVAudioFile(forWriting: file, settings: [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1
        ])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let samples = try #require(buffer.floatChannelData)[0]
        for frame in 0..<48_000 { samples[frame] = Float(0.05 * sin(Double(frame) / 30)) }
        for _ in 0..<seconds { try audio.write(from: buffer) }
        audio.close()
        return try Data(contentsOf: file)
    }

    @Test func savedFLACUsesPreciseTimingWithoutNetwork() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = try testRecording()
        let (model, source, _) = try fixture(root: root)
        source.recording = bytes
        source.tracks = try edition(size: bytes.count)
        let track = source.tracks[0]
        await model.refresh()
        await model.download([track])
        let (offline, disconnected, player) = try fixture(root: root)
        disconnected.active = false
        disconnected.denyAudio = true
        await offline.play([track], at: 0)
        let start = try #require(player.currentItem)
        #expect(start.forwardPlaybackEndTime == CMTime(value: 48_000, timescale: 48_000))
        #expect(offline.duration == 1)
        offline.seek(0.5)
        let item = try #require(player.currentItem)
        let precise = try await item.asset.load(.providesPreciseDurationAndTiming)
        #expect(precise)
        #expect((item.asset as? AVURLAsset)?.url == offline.localFile(track))
        #expect(disconnected.requests.isEmpty)
        offline.leave()
    }

    @Test func removingLastOfflineSongReleasesPlayerAndQueue() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, engine) = try fixture(root: root)
        await model.refresh()
        let song = source.tracks[0]
        await model.download([song])
        source.active = false
        await model.refresh()
        model.isSelected = true
        await model.play([song], at: 0)
        #expect(engine.currentItem != nil)
        model.removeDownload(song)
        #expect(!model.hasLibrary)
        #expect(!model.isSelected)
        #expect(model.queue == nil)
        #expect(engine.currentItem == nil)
    }

    @Test func streamDenialRemovesDownloadsButIgnoresOldItem() async throws {
        for reason in [SonoraFailure.signInRequired, .forbidden] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, source, player) = try fixture(root: root)
            await model.refresh()
            await model.download([source.tracks[0]])
            source.simulatedStream = true
            source.denyAudio = true
            await model.play(source.tracks, at: 1)
            let previous = try #require(player.currentItem)
            await model.play(source.tracks, at: 2)
            let item = try #require(player.currentItem)
            source.streamRejection = reason
            NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: previous)
            await Task.yield()
            #expect(model.connected)
            NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: item)
            for _ in 0..<100 where model.connected { try await Task.sleep(for: .milliseconds(5)) }
            #expect(!model.connected)
            #expect(model.saved.isEmpty)
            #expect(try fixture(root: root).0.saved.isEmpty)
            #expect(player.currentItem == nil)
        }
    }

    @Test func failedPurgeDoesNotRestoreAnotherAccountsDownloads() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        await model.download([source.tracks[0]])
        let file = try #require(model.localFile(source.tracks[0]))
        let album = file.deletingLastPathComponent()
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: album.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: album.path) }
        await model.disconnect()
        #expect(model.saved.isEmpty)
        #expect(model.errorMessage != nil)
        #expect(try fixture(root: root).0.saved.isEmpty)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: album.path)
        let (next, _, _) = try fixture(root: root)
        await next.refresh()
        #expect(next.saved.isEmpty)
        #expect(!files.fileExists(atPath: file.path))
    }

    @Test func failedWriteCanBeRetriedWithDeviceSpecificAdvice() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        try Data().write(to: root)
        await model.download([source.tracks[0]])
        #expect(model.errorMessage?.contains("device") == true)
        #expect(model.saved.isEmpty)
        try FileManager.default.removeItem(at: root)
        await model.download([source.tracks[0]])
        #expect(model.saved.count == 1)
    }

    @Test func truncatedFileIsNeverPublishedAndCanBeRetried() async throws {
        let root = storage()
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, source, _) = try fixture(root: root)
        await model.refresh()
        source.short = true
        await model.download([source.tracks[0]])
        #expect(model.errorMessage != nil)
        #expect(model.progress.isEmpty)
        #expect(model.saved.isEmpty)
        source.short = false
        await model.download([source.tracks[0]])
        let file = try #require(model.localFile(source.tracks[0]))
        try Data([1]).write(to: file)
        #expect(try fixture(root: root).0.saved.isEmpty)
    }

    @Test func cancelledOrSignedOutTransferCannotPublish() async throws {
        for logout in [true, false] {
            let root = storage()
            defer { try? FileManager.default.removeItem(at: root) }
            let (model, source, _) = try fixture(root: root)
            await model.refresh()
            source.blockedTransfer = true
            let task = Task { await model.download([source.tracks[0]]) }
            for _ in 0..<100 where source.gate == nil { try await Task.sleep(for: .milliseconds(5)) }
            let gate = try #require(source.gate)
            #expect(model.progress["t-1"] != nil)
            await model.download([source.tracks[0]])
            #expect(source.transferCount == 1)
            if logout { await model.disconnect() } else { model.cancelDownload("t-1") }
            gate.resume()
            await task.value
            #expect(model.saved.isEmpty)
            #expect(model.progress.isEmpty)
            #expect(try fixture(root: root).0.saved.isEmpty)
        }
    }
}
#endif
