import AVFoundation
import ObjectiveC
import UniformTypeIdentifiers

extension SonoraClient {
  // Estimated byte offsets can land in a different frame on variable bitrate FLACs.
  private static func audioAsset(_ url: URL) -> AVURLAsset {
    AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  }

  /// Play a previously downloaded original without requesting a session or network access.
  @MainActor public static func downloadedItem(at url: URL) throws -> AVPlayerItem {
    guard url.isFileURL else { throw SonoraError.invalidRequest }
    return AVPlayerItem(asset: audioAsset(url))
  }

  /// Creates a streaming item. The app owns the player and audio session.
  @MainActor public func playerItem(for track: Track) async throws -> AVPlayerItem {
    let info = try await streamInfo(for: track)
    return streamItem(info)
  }

  /// Open at zero without indexing the full recording. Before the first nonzero
  /// seek, replace this item with preciseStreamItem(replacing:) if available.
  @MainActor public func startingItem(for track: Track) async throws -> AVPlayerItem {
    let info = try await streamInfo(for: track)
    guard info.size >= 42 else { return streamItem(info) }
    // AVFoundation probes the first bytes before requesting audio from zero.
    // Use one verified response for STREAMINFO, the probe and the first frames.
    let opening = try await read(0..<min(info.size, StreamLoader.blockSize), from: info)
    try Task.checkCancellation()
    return streamItem(info, end: Self.flacDuration(from: opening), opening: opening)
  }

  /// Keep this value across automatic retries instead of retaining a failed item.
  /// It pins the original stream version and session, including after a seek.
  public struct StreamRecovery: Sendable {
    private let client: SonoraClient
    private let info: StreamInfo

    /// Local and unrelated items have no Sonora stream to reopen.
    @MainActor public init?(item: AVPlayerItem) {
      guard let source = SonoraClient.loader(for: item) else { return nil }
      client = source.client
      info = source.info
    }

    /// Check the original If-Range before handing a replacement to AVPlayer.
    /// Use fromStart only for a zero checkpoint. Seek after installing an exact item.
    @MainActor public func item(for track: Track, fromStart: Bool) async throws -> AVPlayerItem {
      guard track.id == info.id, track.size == info.size else { throw SonoraError.streamChanged }
      let header = try await client.read(0..<min(info.size, 42), from: info)
      try Task.checkCancellation()
      let end = fromStart ? SonoraClient.flacDuration(from: header) : nil
      return client.streamItem(info, end: end)
    }
  }

  @MainActor private static func loader(for item: AVPlayerItem) -> StreamLoader? {
    (item.asset as? AVURLAsset)?.resourceLoader.delegate as? StreamLoader
  }

  /// Return an exact reader pinned to the original session and file version.
  /// Already precise items, local files and unrelated assets need no replacement.
  @MainActor public static func preciseStreamItem(replacing item: AVPlayerItem) -> AVPlayerItem? {
    guard let source = loader(for: item), source.sequential else { return nil }
    return source.client.streamItem(source.info)
  }

  /// The first 42 bytes of a native FLAC contain its STREAMINFO block (RFC 9639 §8.2).
  /// Missing length or unrecognized headers require the precise decoder.
  public static func flacDuration(from data: Data) -> CMTime? {
    guard data.count >= 42 else { return nil }
    let header = data.prefix(42)
    let start = header.startIndex
    guard header.prefix(4).elementsEqual("fLaC".utf8), header[start + 4] & 0x7f == 0,
      header[(start + 5)..<(start + 8)].elementsEqual([0, 0, 34]) else { return nil }
    let packed = header[(start + 18)..<(start + 26)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    let rate = Int32(packed >> 44)
    let samples = Int64(packed & ((1 << 36) - 1))
    guard rate > 0, samples > 0 else { return nil }
    return CMTime(value: samples, timescale: rate)
  }

  @MainActor private func streamItem(
    _ info: StreamInfo, end: CMTime? = nil, opening: Data = Data()
  ) -> AVPlayerItem {
    let loader = StreamLoader(client: self, info: info, duration: end, opening: opening)
    let url = URL(string: "sonorakit://audio/\(UUID().uuidString).flac")!
    let asset = end == nil ? Self.audioAsset(url) : AVURLAsset(url: url)
    asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    // AVAssetResourceLoader holds its delegate weakly. Tie the delegate's
    // lifetime to the asset even if another AVPlayerItem reuses the asset.
    objc_setAssociatedObject(
      asset, Unmanaged.passUnretained(loader).toOpaque(), loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    let item = AVPlayerItem(asset: asset)
    if let end { item.forwardPlaybackEndTime = end }
    return item
  }
}

// Core Media can be waiting synchronously for data during a player call.
// Never require the UI thread to deliver it. Only this serial delegate queue
// touches AVFoundation requests and jobs. SonoraClient validates every range.
private final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  let queue = DispatchQueue(label: "SonoraKit.FLAC", qos: .userInitiated)
  private struct Pending {
    let request: AVAssetResourceLoadingRequest
    let token: UUID
    let task: Task<Void, Never>
  }
  let client: SonoraClient
  let info: StreamInfo
  static let blockSize: Int64 = 512 * 1024
  private let opening: Data
  private let blockInterval: Duration?
  var sequential: Bool { blockInterval != nil }
  private var jobs: [ObjectIdentifier: Pending] = [:]

  init(client: SonoraClient, info: StreamInfo, duration: CMTime?, opening: Data) {
    self.opening = opening
    self.client = client
    self.info = info
    // Allow at least 2.5 MiB/s and four times the average recording rate.
    blockInterval = duration.map {
      .seconds(min(0.2, $0.seconds * Double(Self.blockSize) / Double(info.size) / 4))
    }
  }

  func resourceLoader(
    _ loader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
  ) -> Bool {
    if let metadata = request.contentInformationRequest {
      metadata.contentType = UTType(filenameExtension: "flac")?.identifier ?? "org.xiph.flac"
      metadata.contentLength = info.size
      metadata.isByteRangeAccessSupported = true
    }
    guard let bytes = request.dataRequest else {
      request.finishLoading()
      return true
    }
    let start = bytes.requestedOffset
    guard start >= 0, start <= info.size else {
      request.finishLoading(with: SonoraError.invalidRange)
      return true
    }
    let length = bytes.requestsAllDataToEndOfResource
      ? info.size - start : min(Int64(bytes.requestedLength), info.size - start)
    read(request, offset: max(bytes.currentOffset, start), end: start + length)
    return true
  }

  private func read(
    _ request: AVAssetResourceLoadingRequest, offset: Int64, end: Int64,
    notBefore: ContinuousClock.Instant? = nil
  ) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !request.isCancelled else { return }
    guard offset < end else {
      request.finishLoading()
      return
    }

    let id = ObjectIdentifier(request)
    let token = UUID()
    // Split a request crossing the opening block at its exact boundary.
    let cached = offset < opening.count
    let next = cached ? min(Int64(opening.count), end) : offset + min(Self.blockSize, end - offset)
    // AVPlayer can cancel its open-ended probe and reopen at 1 MiB. Give it
    // two blocks immediately, then let network time count toward each interval.
    var nextDeadline: ContinuousClock.Instant?
    if let blockInterval, let bytes = request.dataRequest,
      bytes.requestsAllDataToEndOfResource, offset > bytes.requestedOffset {
      let start = max(notBefore ?? .now, .now)
      nextDeadline = start.advanced(by: blockInterval)
    }
    let task = Task { [weak self, client, info, queue, nextDeadline, opening] in
      let result: Result<Data, Error>
      do {
        if let notBefore, notBefore > .now { try await Task.sleep(until: notBefore, clock: .continuous) }
        try Task.checkCancellation()
        if cached {
          try await client.checkStreamSession(info)
          let start = opening.startIndex + Int(offset)
          result = .success(opening[start..<(start + Int(next - offset))])
        } else {
          result = .success(try await client.read(offset..<next, from: info, forPlayback: true))
        }
      } catch {
        result = .failure(error)
      }
      queue.async { [weak self] in
        // A cancelled request's address can be reused before its read returns.
        guard let self, let job = self.jobs[id], job.token == token else { return }
        self.jobs[id] = nil
        guard !job.request.isCancelled else { return }
        switch result {
        case .success(let block):
          job.request.dataRequest?.respond(with: block)
          self.read(job.request, offset: next, end: end, notBefore: nextDeadline)
        case .failure(let error):
          job.request.finishLoading(with: error)
        }
      }
    }
    jobs[id] = Pending(request: request, token: token, task: task)
  }

  func resourceLoader(
    _ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest
  ) {
    jobs.removeValue(forKey: ObjectIdentifier(request))?.task.cancel()
  }

  deinit { for job in jobs.values { job.task.cancel() } }
}
