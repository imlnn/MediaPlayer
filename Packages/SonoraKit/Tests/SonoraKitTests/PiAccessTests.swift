import Foundation
import XCTest
@testable import SonoraKit

private final class PiStore: SessionStore, @unchecked Sendable {
  private let lock = NSLock()
  private var session: Session? = Session(token: "fixture", expires: .distantFuture)
  func read() -> Session? { lock.withLock { session } }
  func save(_ value: Session?) { lock.withLock { session = value } }
}

private actor PiServer: Transport {
  let access: String
  private(set) var paths: [String] = []
  init(_ access: String) { self.access = access }
  func send(_ request: URLRequest, limit: Int) throws -> Reply {
    let url = try XCTUnwrap(request.url)
    paths.append(url.path)
    let readingAccess = url.path == "/api/v1/access"
    return Reply(data: Data((readingAccess ? access : "").utf8), http: try XCTUnwrap(HTTPURLResponse(
      url: url, statusCode: readingAccess ? 200 : 403, httpVersion: nil, headerFields: nil)))
  }
}

final class PiAccessTests: XCTestCase {
  func testListenerOrMissingCapabilityDoesNotRequestState() async throws {
    for body in [#"{"can_control_pi":false}"#, "{}", #"{"can_control_pi":"true"}"#] {
      let server = PiServer(body)
      let client = SonoraClient(transport: server, store: PiStore())
      let remote = try? await client.piController()
      XCTAssertNil(remote)
      let paths = await server.paths
      XCTAssertEqual(paths, ["/api/v1/access"])
    }
  }

  func testCannotReuseOwnerPermissionWithAnotherAccount() async throws {
    let store = PiStore()
    let server = PiServer(#"{"can_control_pi":true}"#)
    let client = SonoraClient(transport: server, store: store)
    let controller = try await client.piController()
    let owner = try XCTUnwrap(controller)
    store.save(Session(token: "other", expires: .distantFuture))
    do { _ = try await owner.playerState(); XCTFail() } catch is CancellationError {}
    let paths = await server.paths
    XCTAssertEqual(paths, ["/api/v1/access"])
  }

  func testControlRevocationKeepsListeningSession() async throws {
    let client = SonoraClient(transport: PiServer(#"{"can_control_pi":true}"#), store: PiStore())
    let controller = try await client.piController()
    let owner = try XCTUnwrap(controller)
    do { _ = try await owner.playerState(); XCTFail() }
    catch SonoraError.forbidden {}
    let signedIn = try await client.isSignedIn()
    XCTAssertTrue(signedIn)
  }
}
