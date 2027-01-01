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
