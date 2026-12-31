#if os(macOS) || os(iOS)
import AVFoundation
import Foundation
import SonoraKit
import Testing
@testable import PlayerApp

@MainActor
struct SonoraIntegrationTests {
    private func song(_ id: String, folder: String, number: Int, title: String = "Café") throws -> SonoraTrack {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "title": title, "artist": "Mélodie", "album": "Live", "folder": folder,
            "size": 42, "number": number, "hz": 48000, "bits": 16, "seconds": 18, "cover": ""
        ])
        return try JSONDecoder().decode(SonoraTrack.self, from: data)
    }

    @Test func searchAndGroupByFolderWithoutDuplicateIDs() async throws {
        let second = try song("b", folder: "North", number: 2)
        let first = try song("a", folder: "North", number: 1)
        let other = try song("c", folder: "South", number: 1)
        let duplicate = try song("b", folder: "South", number: 2, title: "Duplicate")
        let rows = SharedCatalog.songs(music: [], remote: [second, first, other, duplicate],
                                       saved: [], scope: .all, query: "  CAFE   melodie north ", sort: .album)
        #expect(rows.compactMap(\.remote) == [first, second])
        let all = SharedCatalog.songs(music: [], remote: [second, first, other, duplicate],
                                      saved: [], scope: .all, query: "", sort: .album)
        #expect(all.count == 3)
        #expect(SharedCatalog.groups(all, byArtist: false).count == 2)
        #expect(SharedCatalog.groups(all, byArtist: true).count == 1)
    }

    @Test func quickSearchLimitsResultsWithoutTruncatingTheLibrary() throws {
        let songs = try (1...55).map { try song(String($0), folder: "Autumn", number: $0) }
        let rows = SharedCatalog.songs(music: [], remote: songs, saved: [], scope: .all,
                                       query: "autumn", sort: .album)
        #expect(SharedCatalog.quickSearch(rows).compactMap(\.remote) == Array(songs.prefix(50)))
        #expect(rows.count == 55)
    }

    @Test func demoProvidesCoverAndPlayableFLACWithoutAudioOutput() async throws {
        let player = try SonoraTests.isolatedDemo()
        await player.tryDemo()
        #expect(player.isDemo)
        let track = try #require(player.catalog.first)
        #expect(track.album == "Soundcheck")
        let cover = await player.cover(track)
        #expect(cover?.isEmpty == false)
        let client = try SonoraDemo.makeClient()
        let info = try await client.streamInfo(for: track)
        let header = try await client.read(0..<4, from: info)
        #expect(header == Data("fLaC".utf8))
        let item = try await client.playerItem(for: track)
        let duration = try await item.asset.load(.duration)
        #expect(abs(duration.seconds - Double(track.seconds)) < 1)
        await player.download([track])
        #expect(player.saved.isEmpty)
        await player.disconnect()
        #expect(!player.hasLibrary && !player.isDemo && player.catalog.isEmpty)
        #expect(player.pi == nil)
    }

    @Test func piRejectsStaleConfirmationAndDisconnectedSession() async throws {
        let library = try SonoraTests.isolatedDemo()
        await library.tryDemo()
        let song = try #require(library.catalog.first)
        let pi = try #require(library.pi)
        await pi.refresh()
        let initial = try #require(pi.state)
        #expect(initial.queue.isEmpty)
        await pi.replace([song, song], snapshot: initial)
        let playing = try #require(pi.state)
        #expect(playing.queue == ["tide", "tide"])
        #expect(playing.state == .play)
        await pi.replace([song], snapshot: initial)
        #expect(pi.message != nil)
        await pi.send(.next, snapshot: playing)
        let next = try #require(pi.state)
        #expect(next.position == 1)
        await pi.send(.pause, snapshot: next)
        let paused = try #require(pi.state)
        #expect(paused.state == .pause)
        await library.disconnect()
        await pi.send(.resume, snapshot: paused)
        #expect(pi.state == nil)
        #expect(library.current == nil)
        await library.tryDemo()
        let nextRemote = try #require(library.pi)
        await nextRemote.refresh()
        #expect(nextRemote.state?.queue.isEmpty == true)
        await library.disconnect()
    }
}
#endif
