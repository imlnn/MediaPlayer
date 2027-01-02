import AVFoundation
import XCTest
@testable import SonoraKit

private struct TestSession: SessionStore {
  let session = Session(token: "fixture", expires: .distantFuture)
  func read() -> Session? { session }
  func save(_ value: Session?) {}
}

private actor Ranges: Transport {
  let data: Data
  let change: Bool
  let rejection: Int?
  let seeking: Bool
  private(set) var offset = 0
  private(set) var served = 0

  init(_ data: Data, change: Bool, rejection: Int? = nil, seeking: Bool = false) {
    self.data = data
    self.change = change
    self.rejection = rejection
    self.seeking = seeking
  }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    let url = try XCTUnwrap(request.url)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
    XCTAssertEqual(url.host, "music.mlnn.me")
    XCTAssertTrue(url.path.hasSuffix("/stream"))
    var headers = ["Content-Type": "audio/flac", "Content-Length": String(data.count),
                   "Accept-Ranges": "bytes", "ETag": "\"v1\""]
    func reply(_ code: Int, _ body: Data) -> Reply {
      Reply(data: body, http: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!)
    }
    if request.httpMethod == "HEAD" { return reply(200, Data()) }
    XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
    XCTAssertTrue((1...1048576).contains(limit))
    if seeking {
      try await Task.sleep(for: .milliseconds(5))
      XCTAssertLessThanOrEqual(limit, 512 * 1024)
      let header = try XCTUnwrap(request.value(forHTTPHeaderField: "Range"))
      offset = try XCTUnwrap(Int(header.dropFirst("bytes=".count).prefix { $0 != "-" }))
    }
    guard offset >= 0, offset <= data.count - limit else { throw SonoraError.invalidRange }
    let end = offset + limit
    served += limit
    XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=\(offset)-\(end-1)")
    if let rejection { return reply(rejection, Data()) }
    if change && offset > 0 { headers["ETag"] = "\"v2\"" }
    headers["Content-Length"] = String(limit)
    headers["Content-Range"] = "bytes \(offset)-\(end-1)/\(data.count)"
    defer { offset = end }
    return reply(206, data.subdata(in: offset..<end))
  }
}

private final class MutableTestStore: SessionStore, @unchecked Sendable {
  private let lock = NSLock()
  private var value: Session? = Session(token: "fixture", expires: .distantFuture)
  func read() -> Session? { lock.withLock { value } }
  func save(_ value: Session?) { lock.withLock { self.value = value } }
}

final class DownloadTests: XCTestCase {
  private func testTrack(size: Int, seconds: Int = 24) throws -> Track {
    let json = """
    {"id":"a","title":"A","album":"B","artist":"C","number":1,"size":\(size),"hz":48000,"bits":24,"seconds":\(seconds),"cover":"","folder":"a"}
    """
    return try JSONDecoder().decode(Track.self, from: Data(json.utf8))
  }

  @MainActor func testExpiryBetweenRangesDoesNotReportServerDenial() async throws {
    let store = MutableTestStore()
    let bytes = Data(repeating: 3, count: (1 << 20) + 32)
    let server = Ranges(bytes, change: false)
    let client = SonoraClient(transport: server, store: store)
    var written = 0
    do {
      try await client.copyOriginal(for: testTrack(size: bytes.count)) { block in
        written += block.count
        store.save(Session(token: "fixture", expires: .distantPast))
      }
      XCTFail("An expired session cannot fetch the rest of the track")
    } catch let error as SonoraError {
      XCTAssertEqual(error, .localSessionExpired)
    }
    let sent = await server.offset
    XCTAssertEqual(sent, 1 << 20)
    XCTAssertEqual(written, sent)
    XCTAssertNil(store.read())
    let active = try await client.isSignedIn()
    XCTAssertFalse(active)
  }

  func testReplacedSessionCannotResumeThePreviousRange() async throws {
    let store = MutableTestStore()
    let server = Ranges(Data("fLaC".utf8), change: false)
    let client = SonoraClient(transport: server, store: store)
    let info = try await client.streamInfo(for: testTrack(size: 4))
    let replacement = Session(token: "replacement", expires: .distantFuture)
    store.save(replacement)
    do {
      _ = try await client.read(0..<4, from: info)
      XCTFail("Old stream must be cancelled")
    } catch is CancellationError {}
    let sent = await server.offset
    XCTAssertEqual(sent, 0)
    XCTAssertEqual(store.read()?.id, replacement.id)
  }

  func testDeniedRangeIsDistinguishableFromLocalExpiry() async throws {
    let track = try testTrack(size: 4)
    for (status, reason) in [(401, SonoraError.signInRequired), (403, .forbidden)] {
      let store = MutableTestStore()
      let server = Ranges(Data("fLaC".utf8), change: false, rejection: status)
      let client = SonoraClient(transport: server, store: store)
      let info = try await client.streamInfo(for: track)
      do {
        _ = try await client.read(0..<4, from: info)
        XCTFail("range should fail")
      } catch let error as SonoraError { XCTAssertEqual(error, reason) }
      XCTAssertNil(store.read())
      do {
        _ = try await client.isSignedIn()
        XCTFail("must propagate the explicit refusal to the player")
      } catch let error as SonoraError { XCTAssertEqual(error, reason) }
      try await client.logout()
      let active = try await client.isSignedIn()
      XCTAssertFalse(active)
    }
  }

  @MainActor func testOriginal() async throws {
    let bytes: Data
    let track: Track
    let folder = ProcessInfo.processInfo.environment["SONORA_TEST_FIXTURE"]
    if let folder {
      let root = URL(fileURLWithPath: folder)
      bytes = try Data(contentsOf: root.appendingPathComponent("reference.flac"))
      track = try JSONDecoder().decode(Track.self, from: Data(contentsOf: root.appendingPathComponent("reference.json")))
    } else {
      bytes = Data("fLaC".utf8) + Data(repeating: 3, count: 2100001)
      track = try testTrack(size: bytes.count)
    }
    let metadata = try JSONEncoder().encode(track)
    XCTAssertEqual(try JSONDecoder().decode(Track.self, from: metadata), track)
    let server = Ranges(bytes, change: false)
    let client = SonoraClient(transport: server, store: TestSession())
    var result = Data()
    try await client.copyOriginal(for: track) { result.append($0) }
    XCTAssertTrue(result == bytes)
    if let folder {
      let file = URL(fileURLWithPath: folder).appendingPathComponent("downloaded.flac")
      try result.write(to: file)
      let asset = try SonoraClient.downloadedItem(at: file).asset
      let duration = try await asset.load(.duration)
      XCTAssertEqual(duration.seconds, Double(track.seconds), accuracy: 1.1)
      let tracks = try await asset.loadTracks(withMediaType: .audio)
      let reader = try AVAssetReader(asset: asset)
      let pcm = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first),
          outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
      reader.add(pcm)
      let start = min(10, max(0, duration.seconds - 1))
      reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 44100),
                                     duration: CMTime(seconds: 1, preferredTimescale: 44100))
      try reader.start()
      let sample = try XCTUnwrap(pcm.copyNextSampleBuffer())
      XCTAssertGreaterThan(CMSampleBufferGetNumSamples(sample), 0)
      XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(sample).seconds, start, accuracy: 0.1)
      reader.cancelReading()
    }
  }

  private func writeFLAC(to url: URL, seconds: Int = 24) throws {
    let audio = try AVAudioFile(forWriting: url, settings: [
      AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1
    ])
    defer { audio.close() }
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 48_000))
    buffer.frameLength = 48_000
    let samples = try XCTUnwrap(buffer.floatChannelData)[0]
    // Give each second a different pitch so seeking to the wrong second fails the comparison.
    for second in 0..<seconds {
      let increment = 2 * Double.pi * Double(440 + 20 * second) / 48_000
      for frame in 0..<48_000 {
        samples[frame] = Float(0.05 * sin(Double(frame) * increment))
      }
      try audio.write(from: buffer)
    }
  }

  // Read away from the main actor so the resource loader can deliver data on its delegate queue.
  private func decode(_ asset: AVAsset, second: Int64) async throws -> Data {
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true
    ])
    reader.add(output)
    reader.timeRange = CMTimeRange(start: CMTime(value: second, timescale: 1),
                                   duration: CMTime(value: 1, timescale: 1))
    try reader.start()
    var result = Data()
    while let sample = output.copyNextSampleBuffer() {
      if result.isEmpty {
        XCTAssertEqual(sample.presentationTimeStamp.seconds, Double(second), accuracy: 1.0 / 48_000)
      }
      let block = try XCTUnwrap(sample.dataBuffer)
      result.append(try block.dataBytes())
    }
    XCTAssertEqual(reader.status, .completed)
    XCTAssertEqual(result.count, 48_000 * MemoryLayout<Float>.size)
    return result
  }

  @MainActor func testDownloadedItemCannotLoadAnExternalURL() throws {
    let url = try XCTUnwrap(URL(string: "https://example.invalid/track.flac"))
    XCTAssertThrowsError(try SonoraClient.downloadedItem(at: url)) { error in
      XCTAssertEqual(error as? SonoraError, .invalidRequest)
    }
  }

  @MainActor func testFLACReadsContinueWhileThePlayerIsBusyOnTheMainThread() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url)
    let bytes = try Data(contentsOf: url)
    let server = Ranges(bytes, change: false, seeking: true)
    let client = SonoraClient(transport: server, store: TestSession())
    let item = try await client.playerItem(for: testTrack(size: bytes.count))
    let asset = try XCTUnwrap(item.asset as? AVURLAsset)
    XCTAssertFalse(asset.resourceLoader.delegateQueue === DispatchQueue.main)

    // Simulate Core Media waiting synchronously in a main-thread player call.
    // Always release the thread on timeout so the test cannot deadlock.
    let finished = DispatchSemaphore(value: 0)
    let reader = Task.detached {
      defer { finished.signal() }
      return try await asset.load(.duration)
    }
    func waitOnPlayerThread() -> DispatchTimeoutResult { finished.wait(timeout: .now() + 4) }
    let completed = waitOnPlayerThread()
    XCTAssertEqual(completed, .success, "A FLAC read was waiting for the UI thread")
    let duration = try await reader.value
    XCTAssertEqual(duration.seconds, 24, accuracy: 0.01)
    let served = await server.served
    XCTAssertGreaterThan(served, 0)
  }

  @MainActor func testSeekingStreamMatchesDownloadedFLAC() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let recording = root.appendingPathComponent("source.flac")
    try writeFLAC(to: recording)
    let bytes = try Data(contentsOf: recording)
    let track = try testTrack(size: bytes.count)
    let stream = SonoraClient(transport: Ranges(bytes, change: false, seeking: true), store: TestSession())
    let item = try await stream.playerItem(for: track)
    let file = root.appendingPathComponent("copy.flac")
    let downloader = SonoraClient(transport: Ranges(bytes, change: false), store: TestSession())
    var copy = Data()
    try await downloader.copyOriginal(for: track) { copy.append($0) }
    try copy.write(to: file)
    let savedAsset = try SonoraClient.downloadedItem(at: file).asset
    for position: Int64 in [19, 2, 0, 10, 7] {
      let local = try await decode(savedAsset, second: position)
      let online = try await decode(item.asset, second: position)
      let increment = 2 * Double.pi * Double(440 + 20 * position) / 48_000
      for (label, pcm) in [("offline", local), ("stream", online)] {
        let peakError = pcm.withUnsafeBytes { bytes in
          bytes.bindMemory(to: Float.self).enumerated().reduce(0.0) { peak, frame in
            max(peak, abs(Double(frame.element) - 0.05 * sin(Double(frame.offset) * increment)))
          }
        }
        XCTAssertLessThan(peakError, 0.00004, "\(label) seek to \(position)s missed the requested samples")
      }
      XCTAssertTrue(local == online, "PCM differs at second \(position)")
    }
  }

  @MainActor func testPreparingLongStreamDoesNotFetchFullRecording() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 180)
    let bytes = try Data(contentsOf: url)
    let transport = Ranges(bytes, change: false, seeking: true)
    let client = SonoraClient(transport: transport, store: TestSession())
    let item = try await client.playerItem(for: testTrack(size: bytes.count, seconds: 180))
    let duration = try await item.asset.load(.duration)
    XCTAssertEqual(duration.seconds, 180, accuracy: 0.01)
    let total = await transport.served
    print("Loaded duration with \(total) of \(bytes.count) bytes")
    XCTAssertGreaterThan(total, 0)
    XCTAssertLessThan(total, bytes.count)
  }

  @MainActor func testVersionChangeBeforeSecondBlockStopsTheCopy() async throws {
    // A real recording may fit in the first block. Always force a second request here.
    let bytes = Data(repeating: 3, count: (1 << 20) + 32)
    let server = Ranges(bytes, change: true)
    let client = SonoraClient(transport: server, store: TestSession())
    var written = 0
    do {
      try await client.copyOriginal(for: testTrack(size: bytes.count)) { written += $0.count }
      XCTFail("Must not append bytes from another version")
    } catch SonoraError.streamChanged {
      XCTAssertEqual(written, 1 << 20)
    }
  }
}

private actor StartupTransport: Transport {
  enum Condition { case normal, lateDataBlocked, headerBlocked, denied, changed }
  let server: Ranges
  let condition: Condition
  private(set) var requests = [String]()

  init(_ data: Data, _ condition: Condition = .normal) {
    self.server = Ranges(data, change: false, seeking: true)
    self.condition = condition
  }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    let range = request.value(forHTTPHeaderField: "Range")
    requests.append(range ?? "HEAD")
    if let range {
      XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
      let offset = try XCTUnwrap(Int(range.dropFirst(6).prefix { $0 != "-" }))
      if condition == .headerBlocked || (condition == .lateDataBlocked && offset >= 1 << 20) {
        try await Task.sleep(for: .seconds(15))
      }
      if condition == .denied || condition == .changed {
        let response = try XCTUnwrap(HTTPURLResponse(
          url: XCTUnwrap(request.url), statusCode: condition == .denied ? 403 : 206,
          httpVersion: nil, headerFields: ["ETag": "\"v2\""]))
        return Reply(data: Data(), http: response)
      }
    }
    return try await server.send(request, limit: limit)
  }
}

private final class StartupStore: SessionStore, @unchecked Sendable {
  private let lock = NSLock()
  private var value: Session? = Session(token: "fixture", expires: .distantFuture)
  func read() -> Session? { lock.withLock { value } }
  func save(_ value: Session?) { lock.withLock { self.value = value } }
}

extension DownloadTests {
  @MainActor func testStreamStartPlaysWhileLaterBytesAreUnavailable() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 180)
    let bytes = try Data(contentsOf: url)
    XCTAssertGreaterThan(bytes.count, 2 << 20)
    let transport = StartupTransport(bytes, .lateDataBlocked)
    let client = SonoraClient(transport: transport, store: TestSession())
    let track = try testTrack(size: bytes.count, seconds: 179)
    let item = try await client.startingItem(for: track)
    let prepared = await transport.requests
    XCTAssertEqual(prepared, ["HEAD", "bytes=0-524287"])
    XCTAssertEqual(item.forwardPlaybackEndTime, CMTime(value: 180 * 48_000, timescale: 48_000))
    let player = AVPlayer()
    player.isMuted = true
    player.automaticallyWaitsToMinimizeStalling = false
    item.preferredForwardBufferDuration = 6
    player.replaceCurrentItem(with: item)
    defer { player.pause(); player.replaceCurrentItem(with: nil) }
    player.play()
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while ContinuousClock.now < deadline, item.status != .failed {
      if player.timeControlStatus == .playing, player.currentTime().seconds > 0.1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertGreaterThan(player.currentTime().seconds, 0.1, "The stream waited for the rest of the FLAC")
    let delivered = await transport.server.served
    XCTAssertLessThan(delivered, bytes.count)
  }

  @MainActor func testStreamStartPreservesExactSeeksAndVersionWithoutAnotherHead() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url)
    let bytes = try Data(contentsOf: url)
    let server = StartupTransport(bytes)
    let client = SonoraClient(transport: server, store: TestSession())
    let track = try testTrack(size: bytes.count)
    let first = try await client.startingItem(for: track)
    let exact = try XCTUnwrap(SonoraClient.preciseStreamItem(replacing: first))
    XCTAssertFalse(first === exact)
    XCTAssertNil(SonoraClient.preciseStreamItem(replacing: exact))
    let saved = try SonoraClient.downloadedItem(at: url)
    XCTAssertNil(SonoraClient.preciseStreamItem(replacing: saved))
    for second: Int64 in [19, 2, 0, 7] {
      let expected = try await decode(saved.asset, second: second)
      let actual = try await decode(exact.asset, second: second)
      XCTAssertTrue(actual == expected, "PCM differs at second \(second)")
    }
    let heads = await server.requests.filter { $0 == "HEAD" }
    XCTAssertEqual(heads.count, 1)
  }

  @MainActor func testStreamStartRejectsChangedOrDeniedHeadersAndCancelsPendingReads() async throws {
    let bytes = Data(repeating: 0, count: 100)
    let track = try testTrack(size: bytes.count)
    for (condition, expected) in [(StartupTransport.Condition.denied, SonoraError.forbidden),
                                  (.changed, .streamChanged)] {
      let server = StartupTransport(bytes, condition)
      let client = SonoraClient(transport: server, store: StartupStore())
      do {
        _ = try await client.startingItem(for: track)
        XCTFail("The header must be authenticated and validated before delivery")
      } catch let error as SonoraError { XCTAssertEqual(error, expected) }
    }
    let blocked = StartupTransport(bytes, .headerBlocked)
    let client = SonoraClient(transport: blocked, store: TestSession())
    let task = Task { try await client.startingItem(for: track) }
    for _ in 0..<100 {
      if await blocked.requests.count == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    task.cancel()
    do { _ = try await task.value; XCTFail("Cancelled preparation returned a player item") }
    catch is CancellationError {}
    let requests = await blocked.requests
    XCTAssertEqual(requests, ["HEAD", "bytes=0-99"])
  }

  @MainActor func testStreamStartCannotUseAnotherSessionWhenUpgradingToPreciseTiming() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url)
    let bytes = try Data(contentsOf: url)
    let store = StartupStore()
    let server = StartupTransport(bytes)
    let client = SonoraClient(transport: server, store: store)
    let first = try await client.startingItem(for: testTrack(size: bytes.count))
    let before = await server.requests
    store.save(Session(token: "new", expires: .distantFuture))
    let exact = try XCTUnwrap(SonoraClient.preciseStreamItem(replacing: first))
    do {
      _ = try await exact.asset.load(.duration)
      XCTFail("A replacement session must never reopen the previous stream")
    } catch { }
    let after = await server.requests
    XCTAssertEqual(after, before)
  }

  @MainActor func testStreamStartFallsBackToPreciseTimingForUnknownDuration() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url)
    let original = try Data(contentsOf: url)
    for variant in ["unknown", "badBlock", "short", "noRate"] {
      var bytes = original
      switch variant {
      case "unknown":
        bytes[21] &= 0xf0
        bytes.replaceSubrange(22..<26, with: [0, 0, 0, 0])
      case "badBlock": bytes[7] = 33
      case "short": bytes = Data(bytes.prefix(41))
      default:
        bytes[18] = 0
        bytes[19] = 0
        bytes[20] &= 0x0f
      }
      let server = StartupTransport(bytes)
      let client = SonoraClient(transport: server, store: TestSession())
      let item = try await client.startingItem(for: testTrack(size: bytes.count))
      XCTAssertFalse(item.forwardPlaybackEndTime.isValid)
      XCTAssertNil(SonoraClient.preciseStreamItem(replacing: item))
      let sent = await server.requests
      XCTAssertEqual(sent, variant == "short" ? ["HEAD"] : ["HEAD", "bytes=0-\(min(bytes.count, 512 * 1024) - 1)"])
    }
  }
}

extension DownloadTests {
  @MainActor func testStreamStartUsesFrameCountEvenWhenCatalogSecondsAreRounded() async throws {
    var header = Data(repeating: 0, count: 42)
    header.replaceSubrange(0..<4, with: Data("fLaC".utf8))
    header[4] = 0x80
    header[7] = 34
    let frames: Int64 = 8_641_127
    var packed = ((UInt64(48_000) << 44) | UInt64(frames)).bigEndian
    header.replaceSubrange(18..<26, with: withUnsafeBytes(of: &packed) { Data($0) })
    let server = StartupTransport(header)
    let client = SonoraClient(transport: server, store: TestSession())
    let item = try await client.startingItem(for: testTrack(size: header.count, seconds: 180))
    XCTAssertEqual(item.forwardPlaybackEndTime, CMTime(value: frames, timescale: 48_000))
    let reads = await server.requests
    XCTAssertEqual(reads, ["HEAD", "bytes=0-41"])
  }
}

extension DownloadTests {
  @MainActor func testStreamStartDoesNotDownloadTheWholeRecordingInTheInitialBurst() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 180)
    let bytes = try Data(contentsOf: url)
    let transport = StartupTransport(bytes)
    let client = SonoraClient(transport: transport, store: TestSession())
    let item = try await client.startingItem(for: testTrack(size: bytes.count, seconds: 180))
    let player = AVPlayer()
    player.isMuted = true
    player.automaticallyWaitsToMinimizeStalling = false
    item.preferredForwardBufferDuration = 6
    player.replaceCurrentItem(with: item)
    defer { player.pause(); player.replaceCurrentItem(with: nil) }
    player.play()
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    while ContinuousClock.now < deadline, await transport.server.served < 512 * 1024 {
      try await Task.sleep(for: .milliseconds(10))
    }
    try await Task.sleep(for: .milliseconds(300))
    let initial = await transport.server.served
    XCTAssertGreaterThanOrEqual(initial, 512 * 1024)
    XCTAssertLessThan(initial, bytes.count * 3 / 4, "An open-ended read drained the recording at startup")
    while ContinuousClock.now < deadline, player.currentTime().seconds < 0.25, item.status != .failed {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertGreaterThanOrEqual(player.currentTime().seconds, 0.25)
    player.pause()
    player.replaceCurrentItem(with: nil)
    try await Task.sleep(for: .milliseconds(250))
    let cancelled = await transport.requests
    try await Task.sleep(for: .milliseconds(450))
    let later = await transport.requests
    XCTAssertEqual(later.count, cancelled.count, "The removed stream kept requesting blocks")
  }
}

private actor InterruptedTransport: Transport {
  let server: Ranges
  private var failures: [Error]
  private(set) var requests = [String]()
  private(set) var successes = [String]()
  private let threshold: Int

  init(_ data: Data, failures: [Error], at offset: Int = 0) {
    server = Ranges(data, change: false, seeking: true)
    self.failures = failures
    threshold = offset
  }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    let range = request.value(forHTTPHeaderField: "Range") ?? "HEAD"
    requests.append(range)
    if range != "HEAD" {
      let offset = try XCTUnwrap(Int(range.dropFirst(6).prefix { $0 != "-" }))
      XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
      if offset >= threshold, !failures.isEmpty { throw failures.removeFirst() }
    }
    let reply = try await server.send(request, limit: limit)
    successes.append(range)
    return reply
  }
}

extension DownloadTests {
  @MainActor func testPlaybackRecoveryDeliversTheMissingBlockToTheSameItem() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 60)
    let bytes = try Data(contentsOf: url)
    XCTAssertGreaterThan(bytes.count, 3 * 512 * 1024)
    let transport = InterruptedTransport(bytes, failures: [
      URLError(.notConnectedToInternet), URLError(.networkConnectionLost), SonoraError.serviceUnavailable
    ], at: 1 << 20)
    let client = SonoraClient(transport: transport, store: TestSession())
    let item = try await client.startingItem(for: testTrack(size: bytes.count, seconds: 60))
    let player = AVPlayer()
    player.isMuted = true
    player.automaticallyWaitsToMinimizeStalling = false
    item.preferredForwardBufferDuration = 6
    player.replaceCurrentItem(with: item)
    defer { player.pause(); player.replaceCurrentItem(with: nil) }
    player.play()
    let missing = "bytes=1048576-1572863"
    let deadline = ContinuousClock.now.advanced(by: .seconds(6))
    while ContinuousClock.now < deadline, item.status != .failed {
      if await transport.requests.contains(missing), player.currentTime().seconds > 0.1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    player.pause()
    let retryDeadline = ContinuousClock.now.advanced(by: .seconds(4))
    while ContinuousClock.now < retryDeadline, item.status != .failed {
      if await transport.successes.contains(missing) { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(player.rate, 0, "Restoring the buffer must respect Pause")
    let requests = await transport.requests
    let delivered = await transport.successes
    XCTAssertEqual(requests.filter { $0 == "HEAD" }.count, 1)
    XCTAssertGreaterThanOrEqual(requests.filter { $0 == missing }.count, 4)
    XCTAssertTrue(delivered.contains(missing), "The range ended with the outage")
    XCTAssertTrue(player.currentItem === item)
    XCTAssertGreaterThan(player.currentTime().seconds, 0.1)
  }

  func testPlaybackRecoveryStopsAtRefusalVersionChangeAndInvalidResponses() async throws {
    let data = Data(repeating: 8, count: 100)
    for terminal in [SonoraError.forbidden, .signInRequired, .streamChanged, .invalidResponse,
                     .invalidRange, .notFound, .rateLimited(retryAfter: 30)] {
      let transport = InterruptedTransport(data, failures: [URLError(.notConnectedToInternet), terminal])
      let client = SonoraClient(transport: transport, store: TestSession())
      let info = try await client.streamInfo(for: testTrack(size: data.count))
      do {
        _ = try await client.read(5..<10, from: info, forPlayback: true)
        XCTFail("Terminal errors cannot be retried")
      } catch {
        XCTAssertEqual(error as? SonoraError, terminal)
      }
      let sent = await transport.requests
      XCTAssertEqual(sent, ["HEAD", "bytes=5-9", "bytes=5-9"])
    }
  }

  func testPlaybackRecoveryCancelsAndCannotCrossSessions() async throws {
    let data = Data(repeating: 4, count: 100)
    for replace in [false, true] {
      let store = StartupStore()
      let transport = InterruptedTransport(data, failures: [URLError(.notConnectedToInternet)])
      let client = SonoraClient(transport: transport, store: store)
      let info = try await client.streamInfo(for: testTrack(size: data.count))
      let task = Task { try await client.read(5..<10, from: info, forPlayback: true) }
      for _ in 0..<100 {
        if await transport.requests.count >= 2 { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      if replace { store.save(Session(token: "replacement", expires: .distantFuture)) }
      else { task.cancel() }
      do { _ = try await task.value; XCTFail("An obsolete range was delivered") }
      catch { XCTAssertTrue(error is CancellationError) }
      let sent = await transport.requests
      XCTAssertEqual(sent, ["HEAD", "bytes=5-9"])
    }
  }

  func testPlaybackRecoveryHasALimitAndDirectReadsKeepTheirPolicy() async throws {
    let data = Data(repeating: 5, count: 100)
    for playback in [false, true] {
      let transport = InterruptedTransport(data, failures: Array(repeating: URLError(.notConnectedToInternet), count: 12))
      let client = SonoraClient(transport: transport, store: TestSession())
      let info = try await client.streamInfo(for: testTrack(size: data.count))
      do {
        if playback { _ = try await client.read(5..<10, from: info, forPlayback: true) }
        else { _ = try await client.read(5..<10, from: info) }
        XCTFail("An unavailable range must eventually fail")
      } catch {
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
      }
      let sent = await transport.requests
      XCTAssertEqual(sent.filter { $0 == "bytes=5-9" }.count, playback ? 10 : 1)
    }
  }
}

private actor ReopenTransport: Transport {
  enum Mode { case original, lost, replaced, ignoredRange, forbidden, delay }
  let source: Ranges
  private var mode = Mode.original
  private(set) var calls: [String] = []
  init(_ data: Data) { source = Ranges(data, change: false, seeking: true) }
  func set(_ value: Mode) { mode = value }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    let range = request.value(forHTTPHeaderField: "Range") ?? "HEAD"
    calls.append(range)
    if mode == .lost { throw URLError(.notConnectedToInternet) }
    if mode == .delay { try await Task.sleep(for: .seconds(15)) }
    if range != "HEAD" {
      XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
    }
    let reply = try await source.send(request, limit: limit)
    if mode == .original { return reply }
    var headers = reply.http.allHeaderFields as? [String:String] ?? [:]
    if mode == .replaced {
      headers = headers.filter { $0.key.lowercased() != "etag" }
      headers["ETag"] = "\"v2\""
    }
    let code = mode == .forbidden ? 403 : (mode == .ignoredRange ? 200 : reply.http.statusCode)
    let response = try XCTUnwrap(HTTPURLResponse(
      url: XCTUnwrap(request.url), statusCode: code, httpVersion: nil, headerFields: headers))
    return Reply(data: reply.data, http: response)
  }
}

extension DownloadTests {
  @MainActor func testReopenKeepsTheOriginalFileAndExactPositionAfterAnotherOutage() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url)
    let data = try Data(contentsOf: url)
    let server = ReopenTransport(data)
    let client = SonoraClient(transport: server, store: TestSession())
    let track = try testTrack(size: data.count)
    let first = try await client.startingItem(for: track)
    let precise = try XCTUnwrap(SonoraClient.preciseStreamItem(replacing: first))
    let saved = try XCTUnwrap(SonoraClient.StreamRecovery(item: precise))
    let beginning = try XCTUnwrap(SonoraClient.StreamRecovery(item: first))
    await server.set(.lost)
    do {
      _ = try await saved.item(for: track, fromStart: false)
      XCTFail("An offline session returned an unverified item")
    } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
    await server.set(.original)
    let replacement = try await saved.item(for: track, fromStart: false)
    let zero = try await beginning.item(for: track, fromStart: true)
    let calls = await server.calls
    XCTAssertEqual(calls, ["HEAD", "bytes=0-\(min(data.count, 512 * 1024) - 1)"] + Array(repeating: "bytes=0-41", count: 3))
    XCTAssertEqual(zero.forwardPlaybackEndTime.seconds, 24, accuracy: 0.001)
    XCTAssertFalse(replacement === precise)
    XCTAssertNil(SonoraClient.preciseStreamItem(replacing: replacement))
    let local = try SonoraClient.downloadedItem(at: url)
    XCTAssertNil(SonoraClient.StreamRecovery(item: local))
    let actual = try await decode(replacement.asset, second: 12)
    let expected = try await decode(local.asset, second: 12)
    XCTAssertTrue(actual == expected)
  }

  @MainActor func testReopenStopsAtReplacedFileIgnoredRangeAndRevocation() async throws {
    let data = Data(repeating: 1, count: 100)
    for (mode, expected) in [(ReopenTransport.Mode.replaced, SonoraError.streamChanged),
                             (.ignoredRange, .streamChanged), (.forbidden, .forbidden)] {
      let server = ReopenTransport(data)
      let client = SonoraClient(transport: server, store: StartupStore())
      let track = try testTrack(size: data.count)
      let original = try await client.playerItem(for: track)
      let saved = try XCTUnwrap(SonoraClient.StreamRecovery(item: original))
      await server.set(mode)
      do {
        _ = try await saved.item(for: track, fromStart: false)
        XCTFail("An unverified or replaced recording was accepted")
      } catch { XCTAssertEqual(error as? SonoraError, expected) }
      let calls = await server.calls
      XCTAssertEqual(calls, ["HEAD", "bytes=0-41"])
    }
  }

  @MainActor func testReopenCannotChangeAccountsOrTracksAndHonorsCancellation() async throws {
    let data = Data(repeating: 1, count: 100)
    let store = StartupStore()
    let server = ReopenTransport(data)
    let client = SonoraClient(transport: server, store: store)
    let track = try testTrack(size: data.count)
    let original = try await client.playerItem(for: track)
    let saved = try XCTUnwrap(SonoraClient.StreamRecovery(item: original))
    var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(track)) as? [String:Any])
    row["id"] = "another"
    let other = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: row))
    for wrong in [other, try testTrack(size: data.count + 1)] {
      do {
        _ = try await saved.item(for: wrong, fromStart: false)
        XCTFail("A different track was accepted")
      } catch { XCTAssertEqual(error as? SonoraError, .streamChanged) }
    }
    let before = await server.calls
    XCTAssertEqual(before, ["HEAD"])
    await server.set(.delay)
    let task = Task { try await saved.item(for: track, fromStart: false) }
    for _ in 0..<100 {
      if await server.calls.count > before.count { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    task.cancel()
    do { _ = try await task.value; XCTFail("Cancelled recovery returned an item") }
    catch { XCTAssertTrue(error is CancellationError) }
    let cancelled = await server.calls
    XCTAssertEqual(cancelled, ["HEAD", "bytes=0-41"])
    await server.set(.original)
    store.save(Session(token: "replacement", expires: .distantFuture))
    do {
      _ = try await saved.item(for: track, fromStart: false)
      XCTFail("A new login reopened an older stream")
    } catch { XCTAssertTrue(error is CancellationError) }
    let sent = await server.calls
    XCTAssertEqual(sent, cancelled)
  }
}

private actor SingleOpening: Transport {
  let server: Ranges
  private(set) var requests = [String]()
  private var receivedOpening = false
  let truncate: Bool

  init(_ data: Data, truncate: Bool = false) {
    server = Ranges(data, change: false, seeking: true)
    self.truncate = truncate
  }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    let range = request.value(forHTTPHeaderField: "Range")
    requests.append(range ?? "HEAD")
    if let range {
      let start = try XCTUnwrap(Int(range.dropFirst(6).prefix { $0 != "-" }))
      if start < 512 * 1024 {
        guard !receivedOpening else { throw SonoraError.invalidRange }
        receivedOpening = true
      }
    }
    let reply = try await server.send(request, limit: limit)
    if truncate, reply.data.count > 42 {
      return Reply(data: Data(reply.data.prefix(42)), http: reply.http)
    }
    return reply
  }
}

extension DownloadTests {
  @MainActor func testOpeningBlockStartsWithoutReadingTheSameBytesTwice() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 60)
    let data = try Data(contentsOf: url)
    XCTAssertGreaterThan(data.count, 1 << 20)
    let server = SingleOpening(data)
    let client = SonoraClient(transport: server, store: TestSession())
    let item = try await client.startingItem(for: testTrack(size: data.count, seconds: 60))
    let player = AVPlayer()
    player.isMuted = true
    player.automaticallyWaitsToMinimizeStalling = false
    item.preferredForwardBufferDuration = 6
    player.replaceCurrentItem(with: item)
    defer { player.pause(); player.replaceCurrentItem(with: nil) }
    player.play()
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while ContinuousClock.now < deadline, item.status != .failed {
      if player.currentTime().seconds > 0.1, await server.requests.count > 2 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    let calls = await server.requests
    XCTAssertEqual(Array(calls.prefix(3)), ["HEAD", "bytes=0-524287", "bytes=524288-1048575"])
    XCTAssertGreaterThan(player.currentTime().seconds, 0.1)
    XCTAssertEqual(item.status, .readyToPlay)
  }

  @MainActor func testOpeningBlockAloneDecodesTheFirstSecondOfAShortTrack() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 6)
    let data = try Data(contentsOf: url)
    XCTAssertLessThan(data.count, 512 * 1024)
    let server = SingleOpening(data)
    let client = SonoraClient(transport: server, store: TestSession())
    let item = try await client.startingItem(for: testTrack(size: data.count, seconds: 6))
    let saved = try SonoraClient.downloadedItem(at: url)
    let expected = try await decode(saved.asset, second: 0)
    XCTAssertTrue(expected.contains { $0 != 0 })
    let actual = try await decode(item.asset, second: 0)
    XCTAssertTrue(actual == expected)
    let calls = await server.requests
    XCTAssertEqual(calls, ["HEAD", "bytes=0-\(data.count - 1)"])
  }

  @MainActor func testOpeningBlockRefusesLogoutExpiryAndAReplacementSession() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeFLAC(to: url, seconds: 6)
    let data = try Data(contentsOf: url)
    for replacement: Session? in [nil, Session(token: "expired", expires: .distantPast),
                                 Session(token: "other", expires: .distantFuture)] {
      let server = StartupTransport(data)
      let store = StartupStore()
      let client = SonoraClient(transport: server, store: store)
      let item = try await client.startingItem(for: testTrack(size: data.count, seconds: 6))
      store.save(replacement)
      do {
        _ = try await item.asset.loadTracks(withMediaType: .audio)
        XCTFail("A prior session's buffered audio was still available")
      } catch { }
      let calls = await server.requests
      XCTAssertEqual(calls, ["HEAD", "bytes=0-\(data.count - 1)"])
    }
  }

  @MainActor func testOpeningBlockRejectsTruncationEvenWithACompleteHeader() async throws {
    let server = SingleOpening(Data(repeating: 1, count: 100), truncate: true)
    let client = SonoraClient(transport: server, store: TestSession())
    do {
      _ = try await client.startingItem(for: testTrack(size: 100))
      XCTFail("The opening response was truncated to only the header")
    } catch { XCTAssertEqual(error as? SonoraError, .invalidResponse) }
    let calls = await server.requests
    XCTAssertEqual(calls, ["HEAD", "bytes=0-99"])
  }
}
