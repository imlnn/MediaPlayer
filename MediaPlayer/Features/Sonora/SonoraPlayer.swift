#if os(iOS) || os(macOS)
import AuthenticationServices
import Foundation
import AVFoundation
import Combine
#if DEBUG
import OSLog
#endif
import SonoraKit

typealias SonoraTrack = SonoraKit.Track
typealias SonoraFailure = SonoraKit.SonoraError

// AVFoundation can scan the recording before the first sample when precise
// timing is requested. Sequential playback only needs the exact last frame.
private struct SequentialFLAC: Equatable {
    let url: URL
    let end: CMTime
    private let fileNumber: UInt64
    private let modified: Date

    init?(_ file: URL) {
        guard file.isFileURL,
              let info = try? FileManager.default.attributesOfItem(atPath: file.path),
              let number = info[.systemFileNumber] as? NSNumber,
              let date = info[.modificationDate] as? Date,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 42),
              let duration = SonoraClient.flacDuration(from: header) else { return nil }
        url = file
        fileNumber = number.uint64Value
        modified = date
        end = duration
    }
}

@MainActor
protocol SonoraSource {
    var systemPlayback: (any SonoraSystemPlayback)? { get }
    func hasSession() async throws -> Bool
    func piController() async throws -> SonoraClient.PiController?
    func activatePlayback() throws
    func transfer(_ track: SonoraTrack, write: @MainActor (Data) throws -> Void) async throws
    func signIn(window: ASPresentationAnchor, beforeCommit: @MainActor @Sendable () async throws -> Void) async throws
    func library() async throws -> [SonoraTrack]
    func artwork(_ track: SonoraTrack) async throws -> Data?
    func prepare(_ track: SonoraTrack, fromStart: Bool) async throws -> AVPlayerItem
    func logout() async throws
}

extension SonoraSource {
    func piController() async throws -> SonoraClient.PiController? { nil }
}

struct SonoraAlbum: Identifiable {
    let id: String
    let tracks: [SonoraTrack]
}

@MainActor
private final class LiveSonoraSource: SonoraSource {
    private let client: SonoraClient
    init(client: SonoraClient = SonoraClient()) { self.client = client }
    func piController() async throws -> SonoraClient.PiController? { try await client.piController() }
    let systemPlayback: (any SonoraSystemPlayback)? = SonoraMediaCenter()

    func activatePlayback() throws {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
#endif
    }

    func transfer(_ track: SonoraTrack, write: @MainActor (Data) throws -> Void) async throws {
        try await client.copyOriginal(for: track, write: write)
    }

    func hasSession() async throws -> Bool { try await client.isSignedIn() }
    func signIn(window: ASPresentationAnchor, beforeCommit: @MainActor @Sendable () async throws -> Void) async throws {
        try await client.signIn(presenting: window, beforeCommit: beforeCommit)
    }
    func library() async throws -> [SonoraTrack] { try await client.library() }
    func artwork(_ track: SonoraTrack) async throws -> Data? { try await client.cover(for: track) }
    func prepare(_ track: SonoraTrack, fromStart: Bool = true) async throws -> AVPlayerItem {
        if fromStart { return try await client.startingItem(for: track) }
        return try await client.playerItem(for: track)
    }
    func logout() async throws { try await client.logout() }
}

// Only audio contiguous with the playhead can keep a stream playing.
// Loading the end of a FLAC for metadata can leave a gap in the middle.
private struct SonoraBuffer {
    let remaining: TimeInterval
    let reachesEnd: Bool

    init?(_ ranges: [NSValue], at position: TimeInterval, duration: TimeInterval?) {
        guard !ranges.isEmpty else { return nil }
        var end = position
        for range in ranges.map(\.timeRangeValue).sorted(by: { $0.start < $1.start }) {
            guard range.start.isNumeric, range.end.isNumeric else { continue }
            if range.start.seconds > end + 0.01 { break }
            end = max(end, range.end.seconds)
        }
        remaining = end - position
        reachesEnd = duration.map { end + 0.01 >= $0 } ?? false
    }
}

@MainActor
final class SonoraPlayer: ObservableObject {
    @Published var isSelected = false
    @Published private(set) var releases: [SonoraKit.Album] = []
    @Published private(set) var connected = false
    @Published private(set) var isLoading = false
    @Published private(set) var isPreparing = false
    @Published private(set) var isPlaying = false
    @Published private(set) var errorMessage: String?
    // Row IDs are local to a queue. Retire gestures for the previous ordering
    // before preparing audio, even when the new row has the same song ID.
    @Published private(set) var queue: PlaybackQueue<SonoraTrack>? {
        didSet {
            queueRevision = UUID()
            cancelNextOpening()
        }
    }
    private(set) var queueRevision = UUID()
    @Published var query = ""
    let playbackTime = PlaybackTimeState()
    var current: SonoraTrack? { queue?.current.track }
    var mode: PlaybackMode { queue?.mode ?? PlaybackMode() }

    private let account: any SonoraSource
    private var demo: LiveSonoraSource?
    private var source: any SonoraSource {
        if let demo { return demo }
        return account
    }
    var isDemo: Bool { demo != nil }
    var canDownload: Bool { connected && !isDemo }
    @Published private(set) var pi: PiRemote?

    func tryDemo() async {
        guard !hasLibrary, !isLoading, !isDemo else { return }
        do {
            demo = LiveSonoraSource(client: try SonoraDemo.makeClient())
            await refresh()
            if !connected { demo = nil }
        } catch { report(error) }
    }

    private func closePi() {
        pi?.invalidate()
        pi = nil
    }

    private var player: AVPlayer
    private var engineObservations = Set<AnyCancellable>()
    private typealias Opening = Task<AVPlayerItem?, Never>
    private var nextOpening: (id: Int, task: Opening)?
    private var isStream = false
    private var sequentialFile: SequentialFLAC?
    private var seekPreparation: (item: AVPlayerItem, task: Task<Void, Never>)?
    private var wantsPlayback = false
    private var retry: Task<Void, Never>?
    private var attempts = 0
    private var waitingSince: ContinuousClock.Instant?
    @Published private(set) var isBuffering = false
    @Published private(set) var isInterrupted = false
    var showsPause: Bool { isPlaying || isPreparing || isBuffering || isInterrupted }

#if DEBUG
    private static let log = Logger(subsystem: "Trackfold", category: "Playback")
    private struct Startup {
        let start: ContinuousClock.Instant
        let position: TimeInterval
        var prepared = 0
        var activated = 0
        var play = 0

        var elapsed: Int {
            let time = start.duration(to: .now).components
            return Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        }
    }
    private var startup: Startup?
#endif
    private var nowPlaying: SonoraNowPlaying?
    private(set) var catalog: [SonoraTrack] = []
    private var artwork = SonoraArtworkCache()
    private var coverJobs: [String: Task<Data?, Never>] = [:]
    private var artworkRepair: Task<Void, Never>?
    private var diskReads: [String: Task<Data?, Never>] = [:]
    private var persistedArtwork = Set<String>()
    private var artworkRevision = UUID()
    private var savedCoverIDs = Set<String>()
    private var sessionID = UUID()
    private var requestID = UUID()
    private var preparation: Task<AVPlayerItem, Error>?
    private var observations = Set<AnyCancellable>()
    private var itemObservations = Set<AnyCancellable>()

    convenience init() {
        let root = URL.applicationSupportDirectory
            .appendingPathComponent("Trackfold/Sonora/music.mlnn.me/Downloads", isDirectory: true)
        self.init(source: LiveSonoraSource(), player: AVPlayer(), root: root)
    }

    private let store: SonoraOfflineStore?
    private var jobs: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var lastTransfer: Task<Void, Never>?
    private var onlineTracks: [String: SonoraTrack] = [:]
    @Published private(set) var saved: [String: SonoraTrack] = [:]
    @Published private(set) var progress: [String: Double] = [:]
    var hasLibrary: Bool { connected || !saved.isEmpty }
    var storageSummary: String {
        if isDemo { return "Offline demo" }
        let bytes = saved.values.reduce(Int64(0)) { $0 + $1.size }
        return "\(saved.count) downloaded · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func dismissError() { errorMessage = nil }

    // Distinguish natural local expiry from an explicit server rejection.
    private func checkLocalSession() async throws {
        let session = sessionID
        let valid = try await source.hasSession()
        try Task.checkCancellation()
        guard session == sessionID else { throw CancellationError() }
        guard valid else {
            report(SonoraFailure.localSessionExpired)
            throw CancellationError()
        }
    }

    func download(_ tracks: [SonoraTrack]) async {
        guard canDownload, let store else { return }
        errorMessage = nil
        let session = sessionID
        var batch: [Task<Void, Never>] = []
        for requested in tracks {
            guard let track = onlineTracks[requested.id], requested.size == track.size,
                  jobs[track.id] == nil, localFile(track) == nil else { continue }
            let previous = lastTransfer
            let id = UUID()
            let task = Task { [weak self] in
                await previous?.value
                guard let self, jobs[track.id]?.id == id else { return }
                defer {
                    if jobs[track.id]?.id == id {
                        jobs[track.id] = nil
                        progress[track.id] = nil
                    }
                }
                do {
                    try await self.checkLocalSession()
                    let current = try await store.save(track, from: source, latest: {
                        guard self.jobs[track.id]?.id == id,
                              let latest = self.onlineTracks[track.id] else { throw CancellationError() }
                        return latest
                    }) { fraction in
                        guard self.jobs[track.id]?.id == id else { throw CancellationError() }
                        self.progress[track.id] = fraction
                    }
                    guard jobs[track.id]?.id == id else { return }
                    saved[track.id] = current
                    if !current.cover.isEmpty { savedCoverIDs.insert(current.cover) }
                } catch {
                    guard jobs[track.id]?.id == id else { return }
                    if error is CocoaError {
                        errorMessage = "Couldn’t save this FLAC. Check free space on this device."
                    } else { report(error) }
                }
            }
            jobs[track.id] = (id, task)
            progress[track.id] = 0
            lastTransfer = task
            batch.append(task)
        }
        for task in batch { await task.value }
        // Never delay an audio transfer waiting for another track's artwork.
        var seen = Set<String>()
        for item in tracks {
            guard session == sessionID, !Task.isCancelled else { break }
            guard let local = saved[item.id], !local.cover.isEmpty, seen.insert(local.cover).inserted else { continue }
            _ = await cover(local)
        }
    }

    func cancelDownload(_ id: String) {
        jobs.removeValue(forKey: id)?.task.cancel()
        progress[id] = nil
    }

    func removeDownload(_ track: SonoraTrack) {
        guard saved[track.id]?.size == track.size else { return }
        cancelDownload(track.id)
        do {
            try store?.remove(track)
            saved[track.id] = nil
            if onlineTracks.isEmpty {
                loadSavedTracks()
                if let queue {
                    self.queue = queue.reconciled { self.saved[$0.id] }
                    if self.queue == nil {
                        stop()
                        isSelected = false
                    } else { nowPlaying?.update() }
                }
            } else {
                reconcileArtwork()
            }
        } catch { errorMessage = "Couldn’t remove the downloaded file." }
    }

    func localFile(_ track: SonoraTrack) -> URL? {
        guard saved[track.id]?.size == track.size else { return nil }
        return store?.file(track)
    }

    init(source: any SonoraSource, player: AVPlayer, root: URL? = nil) {
        store = root.map(SonoraOfflineStore.init)
        self.account = source
        self.player = player
        saved = store?.restore() ?? [:]
        loadSavedTracks()
        bindPlayer()
        Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.samplePlayback() }
            .store(in: &observations)
    }

    private func bindPlayer() {
        let engine = player
        engine.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] _ in
                guard let self, let engine, player === engine else { return }
                isPlaying = engine.timeControlStatus != .paused
                nowPlaying?.update()
            }
            .store(in: &engineObservations)
        engine.publisher(for: \.status)
            .filter { $0 == .failed }
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] _ in
                guard let self, let engine, player === engine else { return }
                retirePlayer()
            }
            .store(in: &engineObservations)
#if os(iOS)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] notification in
                guard let self, let engine, player === engine, isSelected, wantsPlayback,
                      let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    cancelNextOpening()
                    if isPreparing {
                        stop(keeping: playbackTime.value)
                        wantsPlayback = true
                    }
                    isInterrupted = true
                    engine.pause()
                    nowPlaying?.update()
                } else if type == .ended, isInterrupted {
                    isInterrupted = false
                    let flags = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    guard AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume) else {
                        cancelPlaybackIntent()
                        return
                    }
                    if engine.currentItem == nil {
                        toggle()
                    } else if !isBuffering {
                        startPlayback()
                    }
                }
            }
            .store(in: &engineObservations)
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] _ in
                guard let self, let engine, player === engine else { return }
                retirePlayer()
            }
            .store(in: &engineObservations)
#endif
    }

    // A failed AVPlayer cannot accept another item. A media service reset also
    // invalidates its audio session. Only an explicit play action starts again.
    private func retirePlayer() {
        let position = playbackTime.value
        let previous = player
        engineObservations.removeAll()
        stop()
        player = AVPlayer()
        player.isMuted = previous.isMuted
        player.volume = previous.volume
        bindPlayer()
        playbackTime.update(to: position)
        if isSelected, current != nil {
            errorMessage = "Audio was interrupted. Tap Play to continue."
        }
#if DEBUG
        Self.log.notice("TrackfoldPlayback retired player")
#endif
    }

    var duration: TimeInterval? {
        if let sequentialFile { return sequentialFile.end.seconds }
        if isStream, let end = player.currentItem?.forwardPlaybackEndTime.seconds, end.isFinite, end > 0 {
            return end
        }
        if let value = player.currentItem?.duration.seconds, value.isFinite && value > 0 { return value }
        guard let seconds = current?.seconds, seconds > 0 else { return nil }
        return Double(seconds)
    }

    private func loadSavedTracks() {
        onlineTracks = [:]
        resetArtwork()
        reconcileArtwork()
        let local = Array(saved.values).albums
        catalog = local.sorted { $0.folder < $1.folder }.flatMap(\.tracks)
        releases = local
    }

    var albums: [SonoraAlbum] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return releases.compactMap { release in
            let tracks = release.tracks.indices.compactMap { index -> SonoraTrack? in
                guard terms.isEmpty || SharedSong(release: release, index: index).matches(terms) else { return nil }
                return release.tracks[index]
            }
            return tracks.isEmpty ? nil : SonoraAlbum(id: release.id, tracks: tracks)
        }
    }

    private func reconcileDownloads(with releases: [SonoraKit.Album]) {
        let previous = onlineTracks
        onlineTracks = Dictionary(releases.flatMap(\.offlineTracks).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        for id in Array(jobs.keys) where onlineTracks[id] == nil || onlineTracks[id]?.size != previous[id]?.size {
            cancelDownload(id)
        }
        guard let store else { return }
        for old in Array(saved.values) {
            guard let current = onlineTracks[old.id], old.size == current.size else {
                do {
                    try store.remove(old)
                    saved[old.id] = nil
                } catch { errorMessage = "Couldn’t remove the downloaded file." }
                continue
            }
            guard store.file(old) != nil else {
                saved[old.id] = nil
                continue
            }
            guard current != old else { continue }
            do {
                try store.updateMetadata(current)
                saved[old.id] = current
            } catch {
                errorMessage = "Couldn’t update offline details. Refresh to try again."
            }
        }
    }

    private func replaceAccount(from window: ASPresentationAnchor) async -> Bool {
        let previous = sessionID
        let attempt = UUID()
        isLoading = true
        errorMessage = nil
        defer {
            if sessionID == previous || sessionID == attempt { isLoading = false }
        }
        do {
            try await source.signIn(window: window) {
                try Task.checkCancellation()
                guard self.sessionID == previous else { throw CancellationError() }
                try self.store?.beginReplacement()
                self.saved = [:]
                self.clearSession(purge: false)
                self.sessionID = attempt
                self.isLoading = true
            }
        } catch {
            guard sessionID == previous || sessionID == attempt else { return false }
            if sessionID == attempt {
                do {
                    try store?.cancelReplacement()
                    saved = store?.restore() ?? [:]
                    loadSavedTracks()
                } catch {
                    errorMessage = "Couldn’t restore the previous downloads on this device."
                    return false
                }
            }
            // A refused *new* login does not revoke the previous offline account.
            switch error {
            case is CancellationError: break
            case is CocoaError:
                errorMessage = "Couldn’t prepare offline storage. Check this device and try again."
            case SonoraFailure.forbidden, SonoraFailure.signInRequired:
                errorMessage = "Clavis ID didn’t approve this sign-in."
            default: report(error)
            }
            return false
        }
        guard sessionID == attempt else { return false }
        clearSession()
        if errorMessage != nil {
            let failed = sessionID
            isLoading = true
            try? await source.logout()
            if sessionID == failed { isLoading = false }
            return false
        }
        return true
    }

    func refresh(signingInFrom window: ASPresentationAnchor? = nil) async {
        guard !isLoading else { return }
        if isDemo && window != nil { return }
        if let window, !(await replaceAccount(from: window)) { return }
        let session = sessionID
        closePi()
        isLoading = true
        errorMessage = nil
        defer { if session == sessionID { isLoading = false } }
        do {
            let active = try await source.hasSession()
            guard session == sessionID else { return }
            guard active else {
                if connected || saved.isEmpty { clearSession(purge: false) }
                return
            }
            connected = true
            let tracks = try await source.library()
            guard session == sessionID else { return }
            let updated = tracks.albums
            resetArtwork()
            reconcileDownloads(with: updated)
            reconcileArtwork()
            if let queue {
                let refreshed = queue.reconciled { old in
                    guard let version = onlineTracks[old.id], version.size == old.size else { return nil }
                    return version
                }
                if refreshed == nil {
                    stop()
                    isSelected = false
                }
                self.queue = refreshed
                nowPlaying?.update()
            }
            catalog = tracks
            releases = updated
            repairSavedArtwork()
            do {
                guard let controller = try await source.piController(), session == sessionID else { return }
                pi = PiRemote(client: controller, demo: isDemo) { [weak self] error in
                    guard let self, self.sessionID == session else { return }
                    self.closePi()
                    if error != .forbidden { self.report(error) }
                }
            } catch let error as SonoraFailure where [.signInRequired, .forbidden, .localSessionExpired].contains(error) {
                if session == sessionID { report(error) }
            } catch {
                // Older servers and transient access errors leave playback available.
            }
        } catch {
            guard session == sessionID else { return }
            if !saved.isEmpty, (error is URLError || error as? SonoraFailure == .serviceUnavailable) {
                loadSavedTracks()
                errorMessage = "Sonora is offline. Your downloads are available."
            } else { report(error) }
        }
    }

    func disconnect() async {
        if isDemo {
            clearSession(purge: false)
            return
        }
        clearSession()
        isLoading = true
        defer { isLoading = false }
        do { try await source.logout() }
        catch { errorMessage = "Couldn’t confirm sign-out. Check your connection and Keychain." }
    }

    private func clearSession(purge: Bool = true) {
        closePi()
        let clearFiles = purge && !isDemo
        demo = nil
        for job in jobs.values { job.task.cancel() }
        jobs.removeAll()
        lastTransfer = nil
        progress = [:]
        isSelected = false
        sessionID = UUID()
        stop()
        queue = nil
        errorMessage = nil
        if clearFiles {
            saved = [:]
            do { try store?.clear() }
            catch { errorMessage = "Couldn’t remove offline files from this device." }
        }
        loadSavedTracks()
        query = ""
        connected = false
        isLoading = false
    }

    struct ArtworkKey: Hashable {
        let revision: UUID
        let id: String
    }

    private func resetArtwork() {
        artworkRepair?.cancel()
        artworkRepair = nil
        for task in coverJobs.values { task.cancel() }
        coverJobs.removeAll()
        for task in diskReads.values { task.cancel() }
        diskReads.removeAll()
        persistedArtwork.removeAll()
        artwork = SonoraArtworkCache()
        artworkRevision = UUID()
    }

    private func reconcileArtwork() {
        savedCoverIDs = Set(saved.values.map(\.cover).filter { !$0.isEmpty })
        persistedArtwork.formIntersection(savedCoverIDs)
        store?.pruneArtwork(keeping: savedCoverIDs)
    }

    // Visit saved releases serially. A visible row can join the same disk read or network request.
    private func repairSavedArtwork() {
        guard !savedCoverIDs.isEmpty else { return }
        let revision = artworkRevision
        let downloads = Array(saved.values)
        artworkRepair = Task(priority: .utility) { [weak self] in
            var checked = Set<String>()
            for track in downloads {
                guard let self, !Task.isCancelled, self.artworkRevision == revision else { return }
                guard !track.cover.isEmpty, self.saved[track.id]?.cover == track.cover,
                      self.onlineTracks[track.id]?.cover == track.cover,
                      checked.insert(track.cover).inserted else { continue }
                let key = self.artworkKey(for: track)
                guard await self.cachedCover(key) == nil,
                      !Task.isCancelled, self.artworkRevision == revision,
                      self.savedCoverIDs.contains(key.id) else { continue }
                _ = await self.cover(track)
            }
        }
    }

    func artworkKey(for track: SonoraTrack) -> ArtworkKey {
        let current = onlineTracks[track.id] ?? saved[track.id]
        return ArtworkKey(revision: artworkRevision, id: current?.cover ?? "")
    }

    // A cached image can render immediately without suppressing online revalidation.
    func showCover(_ track: SonoraTrack, display: (Data) -> Void) async {
        let key = artworkKey(for: track)
        guard !key.id.isEmpty else { return }
        let preview = await cachedCover(key)
        guard !Task.isCancelled, key == artworkKey(for: track) else { return }
        if let preview { display(preview) }
        guard onlineTracks[track.id] != nil else { return }
        if let data = await cover(track), data != preview,
           !Task.isCancelled, key == artworkKey(for: track) { display(data) }
    }

    private func cachedCover(_ key: ArtworkKey) async -> Data? {
        if let data = artwork.value(for: key.id) { return data }
        guard let store, savedCoverIDs.contains(key.id) else { return nil }
        let pending = diskReads[key.id]
        let url = store.artworkFile(key.id)
        let task = pending ?? Task.detached(priority: .utility) { SonoraThumbnail.read(url) }
        diskReads[key.id] = task
        let data = await task.value
        guard key.revision == artworkRevision else { return nil }
        if pending == nil { diskReads[key.id] = nil }
        guard savedCoverIDs.contains(key.id), !Task.isCancelled else { return nil }
        return artwork.value(for: key.id) ?? data
    }

    func cover(_ track: SonoraTrack) async -> Data? {
        let key = artworkKey(for: track)
        guard !key.id.isEmpty else { return nil }
        if let pending = coverJobs[key.id] { return await pending.value }
        let online = onlineTracks[track.id]
        let task = Task { await loadCover(key, online: online) }
        coverJobs[key.id] = task
        defer {
            if artworkRevision == key.revision { coverJobs[key.id] = nil }
        }
        return await task.value
    }

    private func loadCover(_ key: ArtworkKey, online: SonoraTrack?) async -> Data? {
        guard key.revision == artworkRevision else { return nil }
        if let online {
            do {
                try await checkLocalSession()
                guard key.revision == artworkRevision else { return nil }
                var data = artwork.value(for: key.id)
                // Only trust the disk copy without a network check if this revision already verified it.
                if data == nil, persistedArtwork.contains(key.id) {
                    data = await cachedCover(key)
                    guard key.revision == artworkRevision, !Task.isCancelled else { return nil }
                    if data == nil { persistedArtwork.remove(key.id) }
                }
                if data == nil, let raw = try await source.artwork(online) {
                    data = await Task.detached(priority: .utility) { SonoraThumbnail.make(raw) }.value
                }
                guard key.revision == artworkRevision, !Task.isCancelled else { return nil }
                if let data {
                    artwork.insert(data, for: key.id)
                    if savedCoverIDs.contains(key.id), !persistedArtwork.contains(key.id), let store,
                       (try? store.saveArtwork(data, id: key.id)) != nil {
                        persistedArtwork.insert(key.id)
                    }
                    return data
                }
            } catch {
                guard key.revision == artworkRevision else { return nil }
                switch error as? SonoraFailure {
                case .localSessionExpired, .signInRequired, .forbidden:
                    report(error)
                    return nil
                default: break
                }
            }
        }
        guard let data = await cachedCover(key), key.revision == artworkRevision else { return nil }
        if online == nil { artwork.insert(data, for: key.id) }
        return data
    }

    func play(_ tracks: [SonoraTrack], at index: Int) async {
        guard isSelected, hasLibrary, let next = PlaybackQueue(tracks, startingAt: index, mode: mode) else { return }
        queue = next
        await prepareCurrent()
    }

    private func releaseSystemControls() {
        nowPlaying?.end()
        nowPlaying = nil
    }

    private func cancelNextOpening() {
        nextOpening?.task.cancel()
        nextOpening = nil
    }

    private func cancelPlaybackIntent() {
        cancelNextOpening()
#if DEBUG
        startup = nil
#endif
        wantsPlayback = false
        waitingSince = nil
        isBuffering = false
        isInterrupted = false
        retry?.cancel()
        retry = nil
    }

    private func invalidateSeekControl() {
        requestID = UUID()
        seekPreparation?.task.cancel()
        seekPreparation?.item.asset.cancelLoading()
        seekPreparation = nil
    }

    private func stop(keeping position: TimeInterval = 0) {
        releaseSystemControls()
        cancelPlaybackIntent()
        invalidateSeekControl()
        sequentialFile = nil
        preparation?.cancel()
        preparation = nil
        isPreparing = false
        isPlaying = false
        itemObservations.removeAll()
        if player.status != .failed {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        playbackTime.update(to: position)
    }

    func leave() {
        queueRevision = UUID()
        if isPreparing {
            stop(keeping: playbackTime.value)
        } else {
            invalidateSeekControl()
            cancelPlaybackIntent()
            releaseSystemControls()
            player.pause()
        }
        isSelected = false
    }

    private func prepareCurrent(
        at position: TimeInterval = 0, attempt: Int = 0,
        recovery: SonoraClient.StreamRecovery? = nil, opening: Opening? = nil
    ) async {
        guard isSelected, hasLibrary, let current else { return }
#if DEBUG
        let started = ContinuousClock.now
#endif
        if player.status == .failed { retirePlayer() }
        stop(keeping: position)
#if DEBUG
        startup = Startup(start: started, position: position)
#endif
        let request = requestID
        attempts = attempt
        wantsPlayback = true
        isPreparing = true
        isBuffering = attempt > 0
        errorMessage = nil
        let file = localFile(current)
        isStream = file == nil
        let sequential = position == 0 ? file.flatMap(SequentialFLAC.init) : nil
        let task = Task {
            defer { opening?.cancel() }
            try Task.checkCancellation()
            if let sequential {
                let item = AVPlayerItem(url: sequential.url)
                item.forwardPlaybackEndTime = sequential.end
                return item
            }
            if let file { return try SonoraClient.downloadedItem(at: file) }
            guard connected else { throw SonoraFailure.offline }
            var prepared: AVPlayerItem?
            if let opening {
                prepared = await withTaskCancellationHandler {
                    await opening.value
                } onCancel: { opening.cancel() }
                try Task.checkCancellation()
            }
            // Access may have expired while the opening was in flight.
            try await checkLocalSession()
            if let prepared { return prepared }
            if let recovery {
                return try await recovery.item(for: current, fromStart: position == 0)
            }
            return try await source.prepare(current, fromStart: position == 0)
        }
        preparation = task
        do {
            let item = try await task.value
            guard request == requestID else { return }
            preparation = nil
            isPreparing = false
            isBuffering = false
            guard player.status != .failed else { retirePlayer(); return }
            sequentialFile = sequential
            if isStream { item.preferredForwardBufferDuration = 6 }
            player.automaticallyWaitsToMinimizeStalling = false
            observe(item)
            player.replaceCurrentItem(with: item)
            if position > 0 { seek(position) }
#if DEBUG
            if let elapsed = startup?.elapsed { startup?.prepared = elapsed }
            if isStream { Self.log.notice("TrackfoldPlayback stream") }
            else { Self.log.notice("TrackfoldPlayback downloaded file") }
#endif
            startPlayback()
        } catch {
            guard request == requestID else { return }
            preparation = nil
            isPreparing = false
            isBuffering = false
            if isStream, connected, Self.transient(error) {
                reconnect(using: recovery)
            } else {
                cancelPlaybackIntent()
                report(error)
            }
        }
    }

    private func samplePlayback() {
        guard isSelected, !isPreparing, player.status != .failed,
              let item = player.currentItem, item.status != .failed else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        // A newly installed item can still report zero before its first seek completes.
        if seconds > 0 || playbackTime.value == 0 {
            playbackTime.update(to: PlaybackProgress.normalizedTime(seconds, duration: duration))
        }
        guard wantsPlayback, !isInterrupted else { return }
#if DEBUG
        if let timing = startup, seconds > timing.position, player.timeControlStatus == .playing {
            startup = nil
            let kind = isStream ? "stream" : "file"
            let message = "TrackfoldPlayback startup \(kind) prepared=\(timing.prepared) activated=\(timing.activated)"
                + " play=\(timing.play) advancing=\(timing.elapsed) ms"
            Self.log.notice("\(message, privacy: .public)")
        }
#endif
        guard isStream else { return }
        let buffer = SonoraBuffer(item.loadedTimeRanges, at: seconds, duration: duration)
        if let waitingSince {
            if let buffer, buffer.reachesEnd || buffer.remaining >= 4 {
                resumeStream()
            } else if buffer == nil, item.isPlaybackLikelyToKeepUp {
                resumeStream()
            } else if waitingSince.duration(to: .now) >= .seconds(12) {
                reconnect()
            }
        } else if seconds > 0, let buffer, !buffer.reachesEnd, buffer.remaining <= 1,
                  player.timeControlStatus != .paused {
            holdStream()
        } else if seconds > 0, buffer?.reachesEnd == true, let duration,
                  seconds < duration, duration - seconds <= 5, player.timeControlStatus == .playing {
            prepareNextStream()
        }
    }

    private func prepareNextStream() {
        guard nextOpening == nil, connected, let index = naturalNextIndex,
              let entry = queue?.entries[index], onlineTracks[entry.track.id]?.size == entry.track.size,
              jobs[entry.track.id] == nil, localFile(entry.track) == nil else { return }

        // Keep even a failed attempt until the transition. A timer tick must
        // never turn a temporary failure into a loop of speculative requests.
        let task = Task { [weak self, source, sessionID] () -> AVPlayerItem? in
            do {
                try Task.checkCancellation()
                guard try await source.hasSession() else { return nil }
                try Task.checkCancellation()
                return try await source.prepare(entry.track, fromStart: true)
            } catch {
                guard !Task.isCancelled, self?.sessionID == sessionID else { return nil }
                switch error as? SonoraFailure {
                case .forbidden, .signInRequired: self?.report(error)
                default: break
                }
                return nil
            }
        }
        nextOpening = (entry.id, task)
    }

    private func holdStream() {
        guard isStream, wantsPlayback, !isPreparing, !isInterrupted, waitingSince == nil else { return }
        cancelNextOpening()
        waitingSince = .now
        isBuffering = true
        player.pause()
        nowPlaying?.update()
    }

    private func resumeStream() {
        waitingSince = nil
        isBuffering = false
        player.play()
        nowPlaying?.update()
    }

    private func reconnect(using recovery: SonoraClient.StreamRecovery? = nil) {
        guard isSelected, wantsPlayback, !isInterrupted, retry == nil else { return }
        cancelNextOpening()
        // The next preparation removes the old item. Keep its stream identity
        // through subsequent retries, including failures before item creation.
        let original = recovery ?? player.currentItem.flatMap { SonoraClient.StreamRecovery(item: $0) }
        // Keep the command binding live so Pause can cancel the backoff.
        player.pause()
        itemObservations.removeAll()
        waitingSince = nil
        isBuffering = true
        isPreparing = true
        nowPlaying?.update(elapsed: playbackTime.value)
        let request = requestID
        let delay = min(30, 0.6 * pow(2.0, Double(min(attempts, 6))))
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.requestID == request, self.isSelected, self.wantsPlayback else { return }
            self.retry = nil
            await self.prepareCurrent(at: self.playbackTime.value, attempt: self.attempts + 1, recovery: original)
        }
    }

    private static func transient(_ error: Error) -> Bool {
        switch error as? SonoraFailure {
        case .offline, .serviceUnavailable, .server(500...599): return true
        case .some: return false
        case nil: break
        }
        var cause: NSError? = error as NSError
        for _ in 0..<6 {
            guard let failure = cause else { break }
            if failure.domain == NSURLErrorDomain {
                let code = URLError.Code(rawValue: failure.code)
                return [.networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotFindHost,
                        .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed].contains(code)
            }
            cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func observe(_ item: AVPlayerItem) {
        let notifications = NotificationCenter.default
        let timing = item.publisher(for: \.duration).map { _ in () }
        let jumped = notifications.publisher(for: .AVPlayerItemTimeJumped, object: item).map { _ in () }
        timing.merge(with: jumped)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] in
                guard let self, let item, player.currentItem === item else { return }
                nowPlaying?.update()
            }
            .store(in: &itemObservations)
        notifications.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .sink { [weak self] _ in Task { @MainActor in await self?.finished(item) } }
            .store(in: &itemObservations)
        notifications.publisher(for: .AVPlayerItemPlaybackStalled, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, player.currentItem === item else { return }
                holdStream()
            }
            .store(in: &itemObservations)
        let failed = item.publisher(for: \.status).filter { $0 == .failed }
            .map { [weak item] _ in item?.error }
        let interrupted = notifications.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .map { $0.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error }
        failed.merge(with: interrupted).first()
            .sink { [weak self] error in
                Task { @MainActor in await self?.handleFailure(of: item, error: error ?? item.error) }
            }
            .store(in: &itemObservations)
    }

    private func handleFailure(of item: AVPlayerItem, error: Error?) async {
        guard player.currentItem === item else { return }
        // AVErrorMediaServicesWereReset may arrive on the item before the player fails.
        let failure = error as NSError?
        if player.status == .failed || (failure?.domain == AVFoundationErrorDomain && failure?.code == -11819) {
            retirePlayer()
            return
        }
        let position = playbackTime.value
        guard isStream else {
            stop(keeping: position)
            errorMessage = "Couldn’t play the saved FLAC. Tap Play to retry."
            return
        }
        do {
            try await checkLocalSession()
        } catch {
            guard player.currentItem === item else { return }
            report(error)
            return
        }
        guard player.currentItem === item else { return }
        if wantsPlayback, let error, Self.transient(error) {
            reconnect()
        } else {
            stop(keeping: position)
            report(error ?? SonoraFailure.serviceUnavailable)
        }
    }

    private func stepIndex(_ delta: Int) -> Int? {
        guard let queue else { return nil }
        let next = queue.index + delta
        if queue.entries.indices.contains(next) { return next }
        guard mode.repeatMode == .queue else { return nil }
        let count = queue.entries.count
        return (next + count) % count
    }

    private var naturalNextIndex: Int? {
        mode.repeatMode == .one ? queue?.index : stepIndex(1)
    }

    private func playEntry(_ index: Int) async {
        guard let entry = queue?.entries[index] else { return }
        // Transfer ownership before selection invalidates the previous order.
        var opening: Opening?
        if nextOpening?.id == entry.id, localFile(entry.track) == nil {
            opening = nextOpening?.task
            nextOpening = nil
        }
        queue?.select(index)
        await prepareCurrent(opening: opening)
    }

    func finished(_ item: AVPlayerItem) async {
        guard isSelected, hasLibrary, wantsPlayback, !isInterrupted,
              !isPreparing, item === player.currentItem else { return }
        if let next = naturalNextIndex { await playEntry(next) }
        else { stop() }
    }

    func step(_ delta: Int) async {
        guard isSelected, hasLibrary, queue != nil, delta == -1 || delta == 1 else { return }
        if let next = stepIndex(delta) { await playEntry(next) }
        else if delta < 0 { seek(0) }
        else { stop() }
    }

    func enqueue(_ track: SonoraTrack, at placement: QueuePlacement) {
        guard isSelected, queue != nil, let available = onlineTracks[track.id] ?? saved[track.id],
              available.size == track.size else { return }
        queue?.enqueue([available], at: placement)
        nowPlaying?.update()
    }

    func playUpcoming(id: Int, revision: UUID) async {
        guard isSelected, hasLibrary, revision == queueRevision,
              let index = queue?.upcoming.firstIndex(where: { $0.id == id }) else { return }
        await playEntry(index)
    }

    func moveUpcoming(from offsets: IndexSet, to destination: Int, revision: UUID) {
        guard isSelected, hasLibrary, revision == queueRevision else { return }
        queue?.move(from: offsets, to: destination)
    }

    func removeUpcoming(ids: Set<Int>, revision: UUID) {
        guard isSelected, hasLibrary, revision == queueRevision else { return }
        queue?.remove(ids: ids)
        nowPlaying?.update()
    }

    func setMode(_ mode: PlaybackMode) {
        queue?.setMode(mode)
        nowPlaying?.update()
    }

    private func startPlayback() {
        do {
            try source.activatePlayback()
#if DEBUG
            if let elapsed = startup?.elapsed { startup?.activated = elapsed }
#endif
            wantsPlayback = true
            errorMessage = nil
            player.play()
#if DEBUG
            if let elapsed = startup?.elapsed { startup?.play = elapsed }
#endif
            if nowPlaying == nil, let output = source.systemPlayback {
                nowPlaying = SonoraNowPlaying(model: self, player: player, output: output)
            }
            nowPlaying?.update()
        } catch {
            cancelPlaybackIntent()
            player.pause()
            errorMessage = "Couldn’t start audio. Check the output and tap Play to retry."
        }
    }

    func toggle() {
        guard isSelected, hasLibrary else { return }
        if player.status == .failed { retirePlayer() }
        if isPreparing {
            stop(keeping: playbackTime.value)
        } else if isInterrupted || isBuffering || player.timeControlStatus != .paused {
            cancelPlaybackIntent()
            player.pause()
            nowPlaying?.update()
        } else if player.currentItem == nil {
            let request = requestID
            Task { if request == requestID { await prepareCurrent(at: playbackTime.value) } }
        } else {
            startPlayback()
        }
    }

    // A track ID can repeat in the queue. A drag belongs to one playback request.
    @MainActor
    struct SeekControl {
        let id: UUID
        fileprivate weak var model: SonoraPlayer?

        private var active: SonoraPlayer? {
            guard let model, model.requestID == id, model.isSelected,
                  !model.isPreparing, model.player.currentItem != nil else { return nil }
            return model
        }

        @discardableResult
        func begin() -> Task<Void, Never>? { active?.prepareSeek() }

        func commit(_ seconds: TimeInterval) { active?.seek(seconds) }
    }

    var seekControl: SeekControl { SeekControl(id: requestID, model: self) }

    private func preciseItemForSeek() -> AVPlayerItem? {
        guard let sequentialFile, let current, let file = localFile(current),
              SequentialFLAC(file) == sequentialFile else { return nil }
        if let item = seekPreparation?.item, item.status != .failed { return item }
        return try? SonoraClient.downloadedItem(at: file)
    }

    private func prepareSeek() -> Task<Void, Never>? {
        if let seekPreparation { return seekPreparation.task }
        guard let item = preciseItemForSeek() else { return nil }
        // Loading the audio track's time range does the expensive indexing.
        // Leave the active item playing until the user releases the slider.
        let task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let tracks = try await item.asset.load(.tracks)
                guard let audio = tracks.first(where: { $0.mediaType == .audio }) else {
                    throw SonoraFailure.invalidResponse
                }
                try Task.checkCancellation()
                _ = try await audio.load(.timeRange)
            } catch {
                // A failed preload must not clear a newer drag or an adopted item.
                if self?.seekPreparation?.item === item { self?.seekPreparation = nil }
            }
        }
        seekPreparation = (item, task)
        return task
    }

    func seek(_ seconds: TimeInterval) {
        cancelNextOpening()
        let position = PlaybackProgress.normalizedTime(seconds, duration: duration)
        let time = CMTime(seconds: position, preferredTimescale: 600)
        var resume = false
        // A sequential reader is only safe at zero. Switch once, keeping the
        // same player, control binding, queue occurrence and stream version.
        var precise: AVPlayerItem?
        if position > 0, sequentialFile != nil {
            precise = preciseItemForSeek()
            guard precise != nil else {
                stop(keeping: playbackTime.value)
                errorMessage = "The saved FLAC changed. Select the track again."
                return
            }
        } else if position > 0, isStream, let item = player.currentItem {
            precise = SonoraClient.preciseStreamItem(replacing: item)
            precise?.preferredForwardBufferDuration = 6
        }
        if let precise {
            resume = wantsPlayback && !isInterrupted && player.timeControlStatus != .paused
            player.pause()
            itemObservations.removeAll()
            sequentialFile = nil
            seekPreparation = nil
            observe(precise)
            player.replaceCurrentItem(with: precise)
        }
        playbackTime.update(to: position)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        if resume { player.play() }
        nowPlaying?.update(elapsed: position)
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        switch error as? SonoraFailure {
        case .localSessionExpired:
            clearSession(purge: false)
            errorMessage = saved.isEmpty ? "Sign in again for S3."
                : "Sign in again for S3. Your downloads are available offline."
        case .signInRequired:
            clearSession()
            errorMessage = "Your session expired. Sign in again with Clavis ID."
        case .forbidden:
            clearSession()
            errorMessage = "This Clavis ID doesn’t have access to Sonora."
        case .browserUnavailable, .invalidCallback:
            errorMessage = "Clavis ID couldn’t finish signing in. Try again."
        case .keychain:
            errorMessage = "Couldn’t access your session in Keychain."
        case .notFound, .streamChanged:
            errorMessage = "This track changed. Refresh your library and choose it again."
        case .rateLimited:
            errorMessage = "Too many requests. Please try again in a moment."
        default:
            errorMessage = "Couldn’t load music from Sonora. Check your connection and try again."
        }
    }
}
#endif
