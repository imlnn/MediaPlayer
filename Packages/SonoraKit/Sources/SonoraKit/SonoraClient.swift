import CryptoKit
import Foundation

/// Keep one instance for the lifetime of the app.
public actor SonoraClient {
  private static let base = URL(string: "https://music.mlnn.me")!
  private let transport: any Transport
  private let store: any SessionStore
  private var loginID: UUID?
  // AVFoundation wraps loader errors. Preserve an explicit server refusal until
  // logout or a new login so that the app can distinguish it from local expiry.
  private var rejection: SonoraError?
  private let allowsLogin: Bool

  public init() {
    transport = HTTP()
    store = Keychain()
    allowsLogin = true
  }

  package init(transport: any Transport, store: any SessionStore, allowsLogin: Bool = true) {
    self.allowsLogin = allowsLogin
    self.transport = transport
    self.store = store
  }

  private func session() throws -> Session? {
    guard let value = try store.read() else { return nil }
    guard value.expires > Date() else {
      try store.save(nil)
      return nil
    }
    return value
  }

  private func requiredSession() throws -> Session {
    if let rejection { throw rejection }
    guard let current = try session() else { throw SonoraError.localSessionExpired }
    return current
  }

  public func isSignedIn() throws -> Bool {
    if let rejection { throw rejection }
    return try session() != nil
  }

  /// Clear local credentials even if the server is unreachable.
  public func logout() async throws {
    loginID = nil
    rejection = nil
    guard let old = try session() else { return }
    try store.save(nil)
    let request = Self.request("auth/logout", method: "POST", token: old.token)
    let reply = try await transport.send(request, limit: 4096)
    if reply.http.statusCode != 401 { try Self.validate(reply, expected: 204) }
  }

  private struct Token: Decodable {
    let access_token: String
    let token_type: String
    let expires_in: Int
  }

  private static func base64URL(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }

  private static func nonce() -> String {
    var rng = SystemRandomNumberGenerator()
    return base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &rng) }))
  }

  package func login(
    beforeCommit: @MainActor @Sendable () async throws -> Void,
    _ open: @Sendable (URL) async throws -> URL
  ) async throws {
    guard allowsLogin else { throw SonoraError.forbidden }
    guard loginID == nil else { throw SonoraError.authenticationInProgress }
    let id = UUID()
    loginID = id
    defer { if loginID == id { loginID = nil } }
    let state = Self.nonce()
    let verifier = Self.nonce()
    let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    var start = URLComponents(
      url: Self.base.appendingPathComponent("auth/mobile"), resolvingAgainstBaseURL: false)!
    start.queryItems = [
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "code_challenge", value: challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ]
    try Task.checkCancellation()
    let result = try await open(start.url!)
    try Task.checkCancellation()
    guard loginID == id else { throw CancellationError() }
    guard result.absoluteString.hasPrefix("me.mlnn.music:/oauth/callback?"),
      result.fragment == nil,
      let query = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems,
      query.count == 2, query.first(where: { $0.name == "state" })?.value == state,
      let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty,
      code.utf8.count <= 1024
    else { throw SonoraError.invalidCallback }
    let data = try JSONEncoder().encode(["code": code, "code_verifier": verifier])
    let req = Self.request("api/v1/session", method: "POST", body: data)
    let reply = try await transport.send(req, limit: 16384)
    try Task.checkCancellation()
    guard loginID == id else { throw CancellationError() }
    try Self.validate(reply)
    let token = try JSONDecoder().decode(Token.self, from: reply.data)
    guard token.token_type == "Bearer", Self.validID(token.access_token), token.expires_in > 0
    else { throw SonoraError.invalidResponse }
    try await beforeCommit()
    try Task.checkCancellation()
    guard loginID == id else { throw CancellationError() }
    try store.save(
      Session(
        token: token.access_token, expires: Date().addingTimeInterval(Double(token.expires_in))))
    rejection = nil
  }

  static func validID(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 256
      && value.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
          || $0 == 95
      }
  }

  private static func request(
    _ path: String, method: String, token: String? = nil, body: Data? = nil
  ) -> URLRequest {
    var req = URLRequest(url: base.appendingPathComponent(path))
    req.httpMethod = method
    if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    if let body {
      req.httpBody = body
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    return req
  }

  private static func validate(_ reply: Reply, expected: Int = 200) throws {
    switch reply.http.statusCode {
    case expected: return
    case 200 where expected == 206: throw SonoraError.streamChanged
    case 400: throw SonoraError.invalidRequest
    case 401: throw SonoraError.signInRequired
    case 403: throw SonoraError.forbidden
    case 404: throw SonoraError.notFound
    case 409: throw SonoraError.conflict
    case 416: throw SonoraError.invalidRange
    case 429:
      throw SonoraError.rateLimited(
        retryAfter: reply.http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
    case 503: throw SonoraError.serviceUnavailable
    default: throw SonoraError.server(reply.http.statusCode)
    }
  }

  private func api(
    _ path: String, method: String = "GET", body: Data? = nil, headers: [String: String] = [:],
    expected: Int = 200, limit: Int, sessionID: UUID? = nil
  ) async throws -> Reply {
    try Task.checkCancellation()
    let current = try requiredSession()
    if let sessionID, sessionID != current.id { throw CancellationError() }
    var req = Self.request("api/v1/" + path, method: method, token: current.token, body: body)
    for (key, value) in headers { req.setValue(value, forHTTPHeaderField: key) }
    let reply = try await transport.send(req, limit: limit)
    try Task.checkCancellation()
    guard try store.read()?.id == current.id else { throw CancellationError() }
    // An owner downgraded to listener may still stream and keep downloads.
    let piRequest = path == "state" || path == "control"
    if reply.http.statusCode == 401 || (reply.http.statusCode == 403 && !piRequest) {
      rejection = reply.http.statusCode == 401 ? .signInRequired : .forbidden
      try store.save(nil)
    }
    try Self.validate(reply, expected: expected)
    return reply
  }

  public struct PiController: Sendable {
    fileprivate let client: SonoraClient
    fileprivate let sessionID: UUID

    public func playerState() async throws -> PlayerState {
      let reply = try await client.api("state", limit: 1 << 20, sessionID: sessionID)
      return try JSONDecoder().decode(PlayerState.self, from: reply.data)
    }

    public func send(_ command: PiCommand, using state: PlayerState, requestID: UUID = UUID()) async throws {
      let data = try command.encode(using: state, requestID: requestID)
      _ = try await client.api("control", method: "POST", body: data, limit: 4096, sessionID: sessionID)
    }
  }

  /// A controller belongs to exactly one login, even when the actor is reused.
  public func piController() async throws -> PiController? {
    struct Access: Decodable { let can_control_pi: Bool? }
    let id = try requiredSession().id
    let response = try await api("access", limit: 4096, sessionID: id)
    guard try JSONDecoder().decode(Access.self, from: response.data).can_control_pi == true else {
      return nil
    }
    return PiController(client: self, sessionID: id)
  }

  public func library() async throws -> [Track] {
    let reply = try await api("library", limit: 32 << 20)
    return try JSONDecoder().decode([Track].self, from: reply.data)
  }

  public func cover(for track: Track) async throws -> Data? {
    guard !track.cover.isEmpty else { return nil }
    guard Self.validID(track.cover) else { throw SonoraError.invalidRequest }
    return try await api("cover/" + track.cover, limit: 8 << 20).data
  }

  // A read from the item's opening block does not pass through api().
  func checkStreamSession(_ info: StreamInfo) throws {
    try Task.checkCancellation()
    let current = try requiredSession()
    guard current.id == info.sessionID else { throw CancellationError() }
  }

  public func streamInfo(for track: Track) async throws -> StreamInfo {
    guard Self.validID(track.id) else { throw SonoraError.invalidRequest }
    let sessionID = try requiredSession().id
    let http = try await api(
      "tracks/" + track.id + "/stream", method: "HEAD", headers: ["Accept-Encoding": "identity"],
      limit: 0, sessionID: sessionID
    ).http
    guard http.mimeType == "audio/flac", http.value(forHTTPHeaderField: "Accept-Ranges") == "bytes",
      let etag = http.value(forHTTPHeaderField: "ETag"), etag.hasPrefix("\""), etag.hasSuffix("\""),
      etag.count > 2,
      let size = http.value(forHTTPHeaderField: "Content-Length").flatMap({ Int64($0) }), size > 0
    else { throw SonoraError.invalidResponse }
    guard size == track.size else { throw SonoraError.streamChanged }
    return StreamInfo(id: track.id, size: size, etag: etag, sessionID: sessionID)
  }
  /// Reads one half-open range of at most 1 MiB, verifying the original version.
  public func read(_ range: Range<Int64>, from info: StreamInfo) async throws -> Data {
    try await read(range, from: info, forPlayback: false)
  }

  // Keep the pending AVFoundation request alive while buffered audio plays.
  // Reuse readOnce so every attempt checks the original session and file.
  func read(_ range: Range<Int64>, from info: StreamInfo, forPlayback: Bool) async throws -> Data {
    guard range.lowerBound >= 0, range.upperBound <= info.size, !range.isEmpty,
      range.count <= 1 << 20
    else { throw SonoraError.invalidRange }
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    var retries = 0
    while true {
      do {
        return try await readOnce(range, from: info)
      } catch {
        guard let delay = Self.rangeRetryDelay(error, retries: retries, forPlayback: forPlayback)
        else { throw error }
        // Leave time for Trackfold's 12-second stall recovery. This limits
        // new attempts, not the lifetime of an already running URL request.
        if forPlayback, ContinuousClock.now.advanced(by: delay) >= deadline { throw error }
        try await Task.sleep(for: delay)
        if forPlayback, ContinuousClock.now >= deadline { throw error }
        retries += 1
      }
    }
  }

  private static func rangeRetryDelay(
    _ error: Error, retries: Int, forPlayback: Bool
  ) -> Duration? {
    guard retries < (forPlayback ? 9 : 2) else { return nil }
    let delay = Duration.milliseconds(250 << min(retries, 2))
    switch error {
    case SonoraError.rateLimited(let seconds):
      guard retries < 2, (0...5).contains(seconds ?? 0) else { return nil }
      return max(delay, .seconds(seconds ?? 0))
    case let network as URLError:
      switch network.code {
      case .networkConnectionLost, .timedOut: return delay
      case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
        return forPlayback ? delay : nil
      default: return nil
      }
    case SonoraError.serviceUnavailable, SonoraError.server(500),
         SonoraError.server(502), SonoraError.server(504):
      return forPlayback ? delay : nil
    default: return nil
    }
  }

  private func readOnce(_ range: Range<Int64>, from info: StreamInfo) async throws -> Data {
    let span = "\(range.lowerBound)-\(range.upperBound-1)"
    let reply = try await api(
      "tracks/" + info.id + "/stream",
      headers: ["Range": "bytes=" + span, "If-Range": info.etag, "Accept-Encoding": "identity"],
      expected: 206, limit: range.count, sessionID: info.sessionID)
    guard reply.http.value(forHTTPHeaderField: "ETag") == info.etag else {
      throw SonoraError.streamChanged
    }
    guard reply.http.value(forHTTPHeaderField: "Content-Range") == "bytes \(span)/\(info.size)",
      reply.data.count == range.count, reply.http.expectedContentLength == range.count
    else { throw SonoraError.invalidResponse }
    return reply.data
  }
}
