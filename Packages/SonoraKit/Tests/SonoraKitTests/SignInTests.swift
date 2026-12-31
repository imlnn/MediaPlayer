import Foundation
import XCTest
@testable import SonoraKit

private struct LoginServer: Transport {
  let status: Int

  func send(_ request: URLRequest, limit: Int) throws -> Reply {
    let url = try XCTUnwrap(request.url)
    XCTAssertEqual(url.path, "/api/v1/session")
    let body = Data(#"{"access_token":"fixture","token_type":"Bearer","expires_in":120}"#.utf8)
    return Reply(data: body, http: try XCTUnwrap(HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
  }
}

private final class LoginStore: SessionStore, @unchecked Sendable {
  private let lock = NSLock()
  private var current: Session?
  private var events: [String] = []

  var order: [String] { lock.withLock { events } }
  func prepare() { lock.withLock { events.append("prepare") } }
  func read() -> Session? { lock.withLock { current } }
  func save(_ value: Session?) {
    lock.withLock {
      events.append(value == nil ? "clear" : "save")
      current = value
    }
  }
}

private func completeBrowser(_ url: URL) throws -> URL {
  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
  let state = try XCTUnwrap(items?.first { $0.name == "state" }?.value)
  return try XCTUnwrap(URL(string: "me.mlnn.music:/oauth/callback?state=\(state)&code=fixture"))
}

final class SignInTests: XCTestCase {
  func testSuccessfulExchangePreparesTheAppBeforeSessionPersistence() async throws {
    let store = LoginStore()
    let client = SonoraClient(transport: LoginServer(status: 200), store: store)
    try await client.login(beforeCommit: { store.prepare() }) { try completeBrowser($0) }
    XCTAssertEqual(store.order, ["prepare", "save"])
    XCTAssertNotNil(store.read())
  }

  func testDeniedExchangeDoesNotTouchThePreviousLibrary() async throws {
    let store = LoginStore()
    let client = SonoraClient(transport: LoginServer(status: 403), store: store)
    do {
      try await client.login(beforeCommit: { store.prepare() }) { try completeBrowser($0) }
      XCTFail("Login should fail")
    } catch SonoraError.forbidden {}
    XCTAssertTrue(store.order.isEmpty)
  }

  func testCancelDuringPreparationKeepsThePreviousSession() async throws {
    let store = LoginStore()
    let client = SonoraClient(transport: LoginServer(status: 200), store: store)
    let task = Task {
      try await client.login(beforeCommit: {
        store.prepare()
        withUnsafeCurrentTask { $0?.cancel() }
      }) { try completeBrowser($0) }
    }
    do {
      try await task.value
      XCTFail("Cancelled sign-in must not persist a session")
    } catch is CancellationError {}
    XCTAssertEqual(store.order, ["prepare"])
  }

  func testSignOutDuringPreparationPreventsALateCredentialWrite() async throws {
    let store = LoginStore()
    let client = SonoraClient(transport: LoginServer(status: 200), store: store)
    do {
      try await client.login(beforeCommit: {
        store.prepare()
        try await client.logout()
      }) { try completeBrowser($0) }
      XCTFail("Sign-out must win")
    } catch is CancellationError {}
    XCTAssertEqual(store.order, ["prepare"])
    XCTAssertNil(store.read())
  }

  func testPreparationFailureDoesNotCommitAndCanBeRetried() async throws {
    let store = LoginStore()
    let client = SonoraClient(transport: LoginServer(status: 200), store: store)
    do {
      try await client.login(beforeCommit: {
        store.prepare()
        throw CocoaError(.fileWriteNoPermission)
      }) { try completeBrowser($0) }
      XCTFail("An unavailable store must stop sign-in")
    } catch CocoaError.fileWriteNoPermission {}
    XCTAssertNil(store.read())
    try await client.login(beforeCommit: { store.prepare() }) { try completeBrowser($0) }
    XCTAssertEqual(store.order, ["prepare", "prepare", "save"])
  }
}
