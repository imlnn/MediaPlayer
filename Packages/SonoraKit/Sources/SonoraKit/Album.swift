import Foundation

/// A release is identified by its server folder, even when titles coincide.
public struct Album: Identifiable, Hashable, Sendable {
  public let folder, title, artist: String
  public let tracks: [Track]
  public let year, originalYear: Int?
  public let genre, label: String?
  public let discCount: Int
  public var id: String { folder }
  public var coverTrack: Track? { tracks.first { !$0.cover.isEmpty } }

  fileprivate init?(folder: String, songs: [Track]) {
    let ordered = songs.sorted {
      (max(1, $0.disc ?? 0), $0.number, $0.title) < (max(1, $1.disc ?? 0), $1.number, $1.title)
    }
    guard let first = ordered.first else { return nil }
    func text(_ key: KeyPath<Track, String?>) -> String? {
      ordered.lazy.compactMap { $0[keyPath: key] }.first {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    }
    self.folder = folder
    title = first.album
    artist = text(\.albumArtist) ?? first.artist
    tracks = ordered
    year = ordered.lazy.compactMap(\.year).first { $0 > 0 }
    originalYear = ordered.lazy.compactMap(\.originalYear).first { $0 > 0 }
    genre = text(\.genre)
    label = text(\.label)
    discCount = ordered.reduce(1) { max($0, $1.disc ?? 0, $1.discs ?? 0) }
  }
}

extension Array where Element == Track {
  /// Build albums from this catalog or an offline copy, without a network request.
  public var albums: [Album] {
    var seen = Set<String>()
    return Dictionary(grouping: filter { seen.insert($0.id).inserted }, by: \.folder)
      .compactMap { Album(folder: $0.key, songs: $0.value) }
      .sorted { ($0.title, $0.artist, $0.folder) < ($1.title, $1.artist, $1.folder) }
  }
}

extension SonoraClient {
  public func albums() async throws -> [Album] {
    try await library().albums
  }

  public func cover(for album: Album) async throws -> Data? {
    guard let song = album.coverTrack else { return nil }
    return try await cover(for: song)
  }
}
