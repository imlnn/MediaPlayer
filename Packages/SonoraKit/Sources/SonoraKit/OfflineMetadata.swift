import Foundation

extension Album {
  /// Only a subset of this release might be present when the player next starts offline.
  public var offlineTracks: [Track] {
    func populated(_ value: String?) -> String? {
      guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      return value
    }
    let credit = tracks.lazy.compactMap { populated($0.albumArtist) }.first
    // Folder artwork can have a different endpoint ID for every track.
    let artworkID = coverTrack?.cover ?? ""
    return tracks.map { song in
      Track(
        id: song.id, size: song.size, artist: song.artist, album: song.album, title: song.title,
        number: song.number, hz: song.hz, bits: song.bits, seconds: song.seconds,
        cover: artworkID, folder: song.folder,
        albumArtist: populated(song.albumArtist) ?? credit,
        genre: populated(song.genre) ?? genre, label: populated(song.label) ?? label,
        originalYear: (song.originalYear ?? 0) > 0 ? song.originalYear : originalYear,
        year: (song.year ?? 0) > 0 ? song.year : year, disc: song.disc,
        discs: discCount > 1 ? discCount : song.discs, totalTracks: song.totalTracks)
    }
  }
}
