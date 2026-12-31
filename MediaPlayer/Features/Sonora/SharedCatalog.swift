#if os(iOS) || os(macOS)
import MusicKit
import SonoraKit
import Foundation

struct SharedSong: Identifiable {
    let id: String
    let title: String
    let album: String
    let artist: String
    let music: Song?
    let remote: SonoraTrack?
    let release: SonoraKit.Album?
    private let releaseIndex: Int

    init(_ song: Song) {
        id = "music:" + song.id.rawValue
        title = song.title
        album = song.albumTitle ?? ""
        artist = song.artistName
        music = song
        remote = nil
        release = nil
        releaseIndex = 0
    }

    init(release: SonoraKit.Album, index: Int) {
        self.release = release
        releaseIndex = index
        let track = release.tracks[index]
        id = "s3:" + track.id
        title = track.title
        album = release.title
        artist = track.artist
        music = nil
        remote = track
    }

    var albumPosition: String? {
        guard let release, let remote else { return nil }
        if release.discCount > 1 {
            let disc = max(1, remote.disc ?? 0)
            return remote.number > 0 ? "\(disc)." + String(format: "%02ld", remote.number) : "Disc \(disc)"
        }
        return remote.number > 0 ? String(remote.number) : nil
    }

    func matches(_ words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        var terms = [title, artist, album]
        if let release, let remote {
            terms += [remote.folder, release.artist, release.genre, release.label, remote.albumArtist,
                      remote.genre, remote.label, remote.album].compactMap { $0 }
            terms += [release.year, release.originalYear, remote.year, remote.originalYear]
                .compactMap { $0 }.filter { $0 > 0 }.map(String.init)
        }
        let text = terms.joined(separator: " ")
        return words.allSatisfy { text.localizedStandardContains($0) }
    }

    private func keys(_ order: MusicLibrarySortOption) -> [String] {
        switch order {
        case .title: [title, artist, album]
        case .artist: [artist, album, title]
        case .album: [album, release?.artist ?? artist, release == nil ? "music" : "s3"]
        }
    }

    func precedes(_ other: SharedSong, by order: MusicLibrarySortOption) -> Bool {
        for (lhs, rhs) in zip(keys(order), other.keys(order)) {
            let comparison = lhs.localizedStandardCompare(rhs)
            if comparison != .orderedSame { return comparison == .orderedAscending }
        }
        if order == .album {
            if let lhs = release, let rhs = other.release {
                if lhs.folder != rhs.folder { return lhs.folder < rhs.folder }
                if releaseIndex != other.releaseIndex { return releaseIndex < other.releaseIndex }
            }
            return precedes(other, by: .title)
        }
        return id < other.id
    }
}

enum CatalogScope: String, CaseIterable {
    case all = "All", music = "Music", s3 = "S3", downloaded = "Downloaded"
}

struct SharedGroup: Identifiable {
    let id: String
    let title: String
    let songs: [SharedSong]

    // Search limits the queue, while the album action still addresses the whole release.
    private var release: SonoraKit.Album? { songs.first?.release }
    var albumTracks: [SonoraTrack] { release?.tracks ?? [] }
    var albumArtist: String { release?.artist ?? songs.first?.artist ?? "" }
    var albumDetails: String {
        guard let release else { return "" }
        var values: [String] = []
        if let original = release.originalYear { values.append(String(original)) }
        if let year = release.year, year != release.originalYear {
            values.append(release.originalYear == nil ? String(year) : "\(year) edition")
        }
        if let genre = release.genre { values.append(genre) }
        if let label = release.label { values.append(label) }
        if release.discCount > 1 { values.append("\(release.discCount) discs") }
        return values.joined(separator: " · ")
    }
}

enum SharedCatalog {
    static func quickSearch(_ rows: [SharedSong]) -> [SharedSong] {
        Array(rows.prefix(50))
    }

    static func groups(_ rows: [SharedSong], byArtist: Bool) -> [SharedGroup] {
        let sections = Dictionary(grouping: rows) { row -> String in
            if byArtist { return row.artist.folding(options: [.caseInsensitive], locale: .current) }
            if let track = row.remote { return "s3:" + track.folder }
            return "music:" + (row.music?.albumTitle ?? row.album) + "\u{1f}" + (row.music?.artistName ?? "")
        }
        let groups: [SharedGroup] = sections.compactMap { key, entries in
            guard let first = entries.first else { return nil }
            let title = byArtist ? first.artist : first.album
            let sorted = entries.sorted { lhs, rhs in
                if lhs.remote != nil && rhs.remote != nil { return lhs.precedes(rhs, by: .album) }
                if byArtist && lhs.album != rhs.album {
                    return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
                }
                if lhs.remote != nil || rhs.remote != nil { return lhs.remote == nil }
                let left = lhs.music?.trackNumber ?? 0
                let right = rhs.music?.trackNumber ?? 0
                return left == right ? lhs.precedes(rhs, by: .title) : left < right
            }
            return SharedGroup(id: key, title: title.isEmpty ? "Unknown" : title, songs: sorted)
        }
        return groups.sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    static func songs(music: [Song], remote: [SonoraTrack], saved: Set<String>, scope: CatalogScope,
                      query: String, sort: MusicLibrarySortOption) -> [SharedSong] {
        songs(music: music, releases: remote.albums, saved: saved, scope: scope, query: query, sort: sort)
    }

    static func songs(music: [Song], releases: [SonoraKit.Album], saved: Set<String>, scope: CatalogScope,
                      query: String, sort: MusicLibrarySortOption) -> [SharedSong] {
        var rows: [SharedSong] = []
        if scope == .all || scope == .music { rows = music.map { SharedSong($0) } }
        if scope != .music {
            for release in releases {
                for (index, track) in release.tracks.enumerated() where scope != .downloaded || saved.contains(track.id) {
                    rows.append(SharedSong(release: release, index: index))
                }
            }
        }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if !words.isEmpty {
            rows.removeAll { !$0.matches(words) }
        }
        return rows.sorted { $0.precedes($1, by: sort) }
    }
}
#endif
