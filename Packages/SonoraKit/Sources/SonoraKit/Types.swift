import Foundation

public struct Track: Codable, Identifiable, Hashable, Sendable {
  public let id: String
  public let size: Int64
  public let artist, album, title: String
  public let number, hz, bits, seconds: Int
  public let cover, folder: String
  public let albumArtist, genre, label: String?
  public let originalYear, year, disc, discs, totalTracks: Int?

  private enum CodingKeys: String, CodingKey {
    case id, size, artist, album, title, number, hz, bits, seconds, cover, folder
    case genre, label, year, disc, discs
    case albumArtist = "album_artist"
    case originalYear = "original_year"
    case totalTracks = "total_tracks"
  }
}

public struct StreamInfo: Sendable, Equatable {
  public let id: String
  public let size: Int64
  public let etag: String
  let sessionID: UUID
}

public enum SonoraError: Error, Equatable, Sendable {
  /// No active local session. Only an explicit server refusal revokes offline access.
  case localSessionExpired
  case signInRequired, invalidCallback, authenticationInProgress, browserUnavailable
  case invalidRequest, forbidden, notFound, invalidResponse, streamChanged, invalidRange
  case offline, foreignQueue, conflict
  case rateLimited(retryAfter: Int?)
  case serviceUnavailable
  case keychain(Int32)
  case server(Int)
}

package struct Session: Codable, Sendable {
  let id: UUID
  package let token: String
  package let expires: Date

  package init(token: String, expires: Date) {
    self.id = UUID()
    self.token = token
    self.expires = expires
  }
}

package protocol SessionStore: Sendable {
  func read() throws -> Session?

  func save(_ value: Session?) throws
}

package struct Reply: Sendable {
  package let data: Data
  package let http: HTTPURLResponse

  package init(data: Data, http: HTTPURLResponse) {
    self.data = data
    self.http = http
  }
}

package protocol Transport: Sendable {
  func send(_ request: URLRequest, limit: Int) async throws -> Reply
}
