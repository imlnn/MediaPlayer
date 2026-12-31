#if os(iOS) || os(macOS)
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MusicKit
import SonoraKit
import SwiftUI

struct SharedLibraryView: View {
    @ObservedObject var library: MusicLibraryViewModel
    let player: MusicPlayerViewModel
    @ObservedObject var sonora: SonoraPlayer
    @State private var scope: CatalogScope = .all

    private var sourcePicker: some View {
        Picker("Source", selection: $scope) {
            ForEach(CatalogScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    var body: some View {
        VStack(spacing: 0) {
#if os(iOS)
            VStack(spacing: 8) {
                sourcePicker
                HStack {
                    Picker("Browse", selection: $library.section) {
                        Text("Songs").tag(MusicLibrarySection.songs)
                        Text("Albums").tag(MusicLibrarySection.albums)
                        Text("Artists").tag(MusicLibrarySection.artists)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    Spacer()
                    if !sonora.progress.isEmpty {
                        ProgressView().controlSize(.small)
                        Text("\(sonora.progress.count) remaining").font(.caption)
                    } else {
                        Text(sonora.storageSummary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
#else
            HStack(spacing: 16) {
                sourcePicker.frame(maxWidth: 350)
                Spacer()
                if !sonora.progress.isEmpty {
                    ProgressView().controlSize(.small)
                    Text("\(sonora.progress.count) remaining").foregroundStyle(.secondary)
                }
                Picker("Browse", selection: $library.section) {
                    Text("Songs").tag(MusicLibrarySection.songs)
                    Text("Albums").tag(MusicLibrarySection.albums)
                    Text("Artists").tag(MusicLibrarySection.artists)
                }
                .labelsHidden()
                .frame(width: 116)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
#endif
            Divider()
            if scope == .music {
                MusicLibraryView(library: library, player: player)
            } else {
                SharedResults(
                    library: library, player: player, sonora: sonora, scope: scope,
                    query: library.searchText, section: library.section
                )
            }
        }
        .onChange(of: library.revealRequest) {
            if library.revealRequest != nil { scope = .music }
        }
    }
}

struct SharedQuickSearch: View {
    @ObservedObject var library: MusicLibraryViewModel
    let player: MusicPlayerViewModel
    @ObservedObject var sonora: SonoraPlayer
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
#if os(macOS)
                MacLibrarySearchField(text: $text, prompt: "Song, artist or album")
                    .focused($focused)
#else
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Song, artist or album", text: $text)
                    .focused($focused)
                    .submitLabel(.search)
                    .accessibilityLabel("Quick Search")
#endif
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            SharedResults(library: library, player: player, sonora: sonora, scope: .all,
                          query: text, section: .songs, quick: true)
        }
#if os(macOS)
        .frame(width: 660, height: 420)
#endif
        .onAppear { focused = true }
    }
}

private struct SharedResults: View {
    @ObservedObject var library: MusicLibraryViewModel
    @ObservedObject var player: MusicPlayerViewModel
    @ObservedObject var sonora: SonoraPlayer
    let scope: CatalogScope
    let query: String
    let section: MusicLibrarySection
    var quick = false
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [SharedSong] = []
    @State private var groups: [SharedGroup] = []
    @State private var selection: String?

    private struct Input: Equatable {
        let revision: Int
        let authorized: Bool
        let releases: [SonoraKit.Album]
        let saved: Set<String>
        let scope: CatalogScope
        let query: String
        let section: MusicLibrarySection
        let sort: MusicLibrarySortOption
    }

    private var input: Input {
        Input(revision: library.revision, authorized: library.authorizationStatus == .authorized,
              releases: sonora.releases, saved: Set(sonora.saved.keys), scope: scope,
              query: query, section: section, sort: library.sortOption)
    }

    var body: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                empty
            } else if section == .songs {
                List(rows, selection: $selection) { row in
                    song(row, in: rows).tag(row.id)
                }
                .listStyle(.inset)
                .onKeyPress(.return) {
                    guard let row = rows.first(where: { $0.id == selection }) ?? rows.first else { return .ignored }
                    play(row, in: rows)
                    return .handled
                }
            } else {
                List(groups) { group in
                    DisclosureGroup {
                        ForEach(group.songs) { row in song(row, in: group.songs) }
                    } label: {
                        header(group)
                    }
                }
                .listStyle(.inset)
            }
#if os(macOS)
            if !quick && !rows.isEmpty {
                Divider()
                HStack {
                    Text(LibraryItemCountFormatter.tracks(rows.count))
                    Spacer()
                    Text(sonora.storageSummary)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 7)
            }
#endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .avoidsPlayerAccessory()
        .onChange(of: input, initial: true) {
            let value = input
            rows = SharedCatalog.songs(music: value.authorized ? library.songs : [], releases: value.releases,
                                       saved: value.saved, scope: value.scope, query: value.query, sort: value.sort)
            groups = section == .songs ? [] : SharedCatalog.groups(rows, byArtist: section == .artists)
            selection = nil
        }
    }

    @ViewBuilder private var empty: some View {
        if library.isLoading || sonora.isLoading {
            ProgressView("Loading music…")
        } else if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if scope == .downloaded {
            ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                description: Text("Use the download button beside an S3 song or album to listen offline."))
        } else {
            ContentUnavailableView("No songs", systemImage: "music.note.list")
        }
    }

    private func header(_ group: SharedGroup) -> some View {
        let remote = section == .albums ? group.albumTracks : group.songs.compactMap(\.remote)
        let missing = remote.filter { sonora.saved[$0.id] == nil && sonora.progress[$0.id] == nil }
        return HStack(spacing: 12) {
            if let first = group.songs.first { artwork(first) }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).font(.headline).lineLimit(1)
                HStack {
                    if section == .albums && !group.albumArtist.isEmpty {
                        Text(group.albumArtist).lineLimit(1)
                    }
                    Text(LibraryItemCountFormatter.tracks(group.songs.count)).fixedSize()
                }
                .foregroundStyle(.secondary)
                if section == .albums && !group.albumDetails.isEmpty {
                    Text(group.albumDetails)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).help(group.albumDetails)
                }
            }
            Spacer()
            if !remote.isEmpty {
                origin
                if section == .albums && sonora.connected && !missing.isEmpty {
                    Button("Download Album", systemImage: "arrow.down.circle") {
                        Task { await sonora.download(missing) }
                    }
#if os(iOS)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(minWidth: 40, minHeight: 44)
#endif
                    .help(LibraryItemCountFormatter.tracks(missing.count) + " · " +
                          ByteCountFormatter.string(fromByteCount: missing.reduce(0) { $0 + $1.size }, countStyle: .file))
                }
            }
            if let first = group.songs.first {
                Button("Play", systemImage: "play.fill") { play(first, in: group.songs) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
#if os(iOS)
                    .frame(minWidth: 40, minHeight: 44)
#endif
            }
        }
        .padding(.vertical, 6)
    }

    private var origin: some View {
        Text("S3").font(.caption.bold())
            .foregroundStyle(.indigo)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.indigo.opacity(0.13), in: Capsule())
            .help("Sonora · Original FLAC on S3")
    }

    @ViewBuilder private func artwork(_ row: SharedSong) -> some View {
        if let track = row.remote {
            let representative = row.release?.coverTrack ?? track
            SonoraArtwork(model: sonora, track: representative, size: 40)
        } else {
            SongArtwork(artwork: row.music?.artwork, size: 40)
        }
    }

    private func song(_ row: SharedSong, in context: [SharedSong]) -> some View {
        let selected = sonora.isSelected ? row.remote?.id == sonora.current?.id && row.remote != nil
                                         : row.music?.id == player.currentSong?.id && row.music != nil
#if os(macOS)
        let duration = row.remote.map { Double($0.seconds) } ?? row.music?.duration
#endif
        return HStack(spacing: 12) {
            Button {
                play(row, in: context)
            } label: {
                HStack(spacing: 9) {
                    artwork(row)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            if selected { Image(systemName: "waveform").foregroundStyle(.tint) }
                            if section == .albums, let position = row.albumPosition {
                                Text(position).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                            }
                            Text(row.title).fontWeight(.medium)
                        }
                        Text([row.artist, row.album].filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
#if os(iOS)
                            .font(.caption)
#else
                            .font(.callout)
#endif
#if os(iOS)
                        if let track = row.remote {
                            Text(track.sonoraFormat + " · " + TrackDurationFormatter.string(from: Double(track.seconds)))
                                .foregroundStyle(.secondary).font(.caption2)
                        }
#endif
                    }
                    .lineLimit(1)
                    Spacer()
#if os(macOS)
                    if let track = row.remote {
                        Text(track.sonoraFormat).font(.caption).foregroundStyle(.secondary)
                    }
#endif
                    if row.remote != nil { origin }
#if os(macOS)
                    Text(TrackDurationFormatter.string(from: duration))
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
#endif
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let track = row.remote {
                downloadControl(track)
#if os(iOS)
                    .frame(width: 44, height: 44)
#else
                    .frame(width: 32)
#endif
            } else if let local = row.music {
                let favorite = library.preferences.favorites.contains(local.id.rawValue)
                Button("Favorite", systemImage: favorite ? "star.fill" : "star") {
                    library.toggleFavorite(local.id)
                }
                .buttonStyle(.plain).labelStyle(.iconOnly).frame(width: 32)
            }
        }
        .padding(.vertical, 5)
        .contextMenu {
            Button("Play") { play(row, in: context) }
            if let track = row.remote {
                if sonora.saved[track.id] != nil {
                    Button("Remove Download") { sonora.removeDownload(track) }
                } else if sonora.progress[track.id] != nil {
                    Button("Cancel Download") { sonora.cancelDownload(track.id) }
                } else if sonora.connected {
                    Button("Download for Offline Listening") { Task { await sonora.download([track]) } }
                }
                if sonora.connected, let album = row.release?.tracks,
                   album.contains(where: { sonora.saved[$0.id] == nil && sonora.progress[$0.id] == nil }) {
                    Button("Download Album") { Task { await sonora.download(album) } }
                }
            } else if let local = row.music {
                QueueActions(player: player, songs: [local])
            }
        }
    }

    @ViewBuilder private func downloadControl(_ track: SonoraTrack) -> some View {
        if let fraction = sonora.progress[track.id] {
            Button { sonora.cancelDownload(track.id) } label: {
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 2)
                    Circle().trim(from: 0, to: fraction).stroke(Color.accentColor, lineWidth: 2)
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "stop.fill").font(.system(size: 8))
                }.frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel Download")
            .help("Cancel Download · \(Int(fraction * 100))%")
        } else if sonora.saved[track.id] != nil {
            Menu {
                Button("Remove Download") { sonora.removeDownload(track) }
            } label: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
            }
#if os(macOS)
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
#else
            .buttonStyle(.borderless)
#endif
            .accessibilityLabel("Downloaded").help("Available offline")
        } else {
            Button("Download", systemImage: "arrow.down.circle") { Task { await sonora.download([track]) } }
                .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3).foregroundStyle(.tint)
                .help("Download FLAC · " + ByteCountFormatter.string(fromByteCount: track.size, countStyle: .file))
                .disabled(!sonora.connected)
        }
    }

    private func play(_ row: SharedSong, in context: [SharedSong]) {
        if let track = row.remote {
            let tracks = context.compactMap(\.remote)
            guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
            player.pauseForSonora()
            sonora.isSelected = true
            Task { await sonora.play(tracks, at: index) }
        } else if let local = row.music {
            let songs = context.compactMap(\.music)
            guard let index = songs.firstIndex(where: { $0.id == local.id }) else { return }
            sonora.leave()
            Task { await player.play(at: index, in: songs) }
        }
        if quick { dismiss() }
    }
}

private extension SonoraTrack {
    var sonoraFormat: String {
        guard bits > 0, hz > 0 else { return "FLAC" }
        return "FLAC  \(bits) bit · \((Double(hz) / 1000).formatted()) kHz"
    }
}

struct SonoraArtwork: View {
    @ObservedObject var model: SonoraPlayer
    let track: SonoraTrack
    let size: CGFloat
    @State private var artwork: Image?

    var body: some View {
        ZStack {
            if let artwork {
                artwork.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                Image(systemName: "music.note").font(.title).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityHidden(true)
        .task(id: model.artworkKey(for: track)) {
            artwork = nil
            await model.showCover(track) { data in
#if os(iOS)
                artwork = UIImage(data: data).map { Image(uiImage: $0) }
#else
                artwork = NSImage(data: data).map { Image(nsImage: $0) }
#endif
            }
        }
    }
}
#endif
