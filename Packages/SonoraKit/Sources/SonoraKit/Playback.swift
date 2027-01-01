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
    let loader = StreamLoader(client: self, info: info)
    let asset = Self.audioAsset(URL(string: "sonorakit://audio/\(UUID().uuidString).flac")!)
    asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    // AVAssetResourceLoader holds its delegate weakly. Tie the delegate's
    // lifetime to the asset even if another AVPlayerItem reuses the asset.
    objc_setAssociatedObject(
      asset, Unmanaged.passUnretained(loader).toOpaque(), loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    return AVPlayerItem(asset: asset)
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
  private var jobs: [ObjectIdentifier: Pending] = [:]

  init(client: SonoraClient, info: StreamInfo) {
    self.client = client
    self.info = info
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

  private func read(_ request: AVAssetResourceLoadingRequest, offset: Int64, end: Int64) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !request.isCancelled else { return }
    guard offset < end else {
      request.finishLoading()
      return
    }

    let id = ObjectIdentifier(request)
    let token = UUID()
    let next = offset + min(512 * 1024, end - offset)
    let task = Task { [weak self, client, info, queue] in
      let result: Result<Data, Error>
      do {
        try Task.checkCancellation()
        result = .success(try await client.read(offset..<next, from: info))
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
          self.read(job.request, offset: next, end: end)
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
