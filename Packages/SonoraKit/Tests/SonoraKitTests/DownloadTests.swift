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
  private(set) var offset = 0

  init(_ data: Data, change: Bool, rejection: Int? = nil) {
    self.data = data
    self.change = change
    self.rejection = rejection
  }

  func send(_ request: URLRequest, limit: Int) throws -> Reply {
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
    let end = offset + limit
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
  func testDeniedRangeIsDistinguishableFromLocalExpiry() async throws {
    let json = """
    {"id":"a","title":"A","album":"B","artist":"C","number":1,"size":4,"hz":44100,"bits":16,"seconds":20,"cover":"","folder":"a"}
    """
    let track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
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

  @MainActor func testOriginalAndChangedVersion() async throws {
    let bytes: Data
    let track: Track
    let folder = ProcessInfo.processInfo.environment["SONORA_TEST_FIXTURE"]
    if let folder {
      let root = URL(fileURLWithPath: folder)
      bytes = try Data(contentsOf: root.appendingPathComponent("reference.flac"))
      track = try JSONDecoder().decode(Track.self, from: Data(contentsOf: root.appendingPathComponent("reference.json")))
    } else {
      bytes = Data("fLaC".utf8) + Data(repeating: 3, count: 2100001)
      let json = """
      {"id":"a","title":"A","album":"B","artist":"C","number":1,"size":\(bytes.count),"hz":44100,"bits":16,"seconds":20,"cover":"","folder":"a"}
      """
      track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
    }
    let metadata = try JSONEncoder().encode(track)
    XCTAssertEqual(try JSONDecoder().decode(Track.self, from: metadata), track)
    for change in [false, true] {
      let server = Ranges(bytes, change: change)
      let client = SonoraClient(transport: server, store: TestSession())
      var result = Data()
      do {
        try await client.copyOriginal(for: track) { result.append($0) }
        XCTAssertFalse(change)
        XCTAssertTrue(result == bytes)
        if let folder, result == bytes {
          let file = URL(fileURLWithPath: folder).appendingPathComponent("downloaded.flac")
          try result.write(to: file)
          let asset = AVURLAsset(url: file)
          let duration = try await asset.load(.duration)
          XCTAssertEqual(duration.seconds, Double(track.seconds), accuracy: 1.1)
          let tracks = try await asset.loadTracks(withMediaType: .audio)
          let reader = try AVAssetReader(asset: asset)
          let pcm = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first),
              outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
          reader.add(pcm)
          reader.timeRange = CMTimeRange(start: CMTime(seconds: 10, preferredTimescale: 44100),
                                         duration: CMTime(seconds: 1, preferredTimescale: 44100))
          XCTAssertTrue(reader.startReading())
          let sample = try XCTUnwrap(pcm.copyNextSampleBuffer())
          XCTAssertGreaterThan(CMSampleBufferGetNumSamples(sample), 0)
          XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(sample).seconds, 10, accuracy: 0.1)
          reader.cancelReading()
        }
      } catch SonoraError.streamChanged {
        XCTAssertTrue(change)
        XCTAssertEqual(result.count, 1 << 20)
      }
    }
  }
}
