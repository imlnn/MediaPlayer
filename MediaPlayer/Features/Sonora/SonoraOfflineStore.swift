#if os(iOS) || os(macOS)
import CryptoKit
import Foundation
import SonoraKit

/// One sandbox and origin per store. The catalog contains only requested downloads.
struct SonoraOfflineStore {
    let root: URL
    private let files = FileManager.default

    private func digest(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // A denied session may lose access to a file before it can delete it. Keep
    // the invalidation outside the protected folder until cleanup succeeds.
    private var purgeKey: String { "Sonora.pendingRemoval." + digest(root.standardizedFileURL.path) }
    var needsRemoval: Bool { UserDefaults.standard.bool(forKey: purgeKey) }

    private func directory(_ track: SonoraTrack) -> URL {
        root.appendingPathComponent(digest(track.id), isDirectory: true)
    }

    private var artworkFolder: URL { root.appendingPathComponent("Artwork", isDirectory: true) }

    func artworkFile(_ id: String) -> URL {
        artworkFolder.appendingPathComponent(digest(id) + ".thumb")
    }

    func saveArtwork(_ data: Data, id: String) throws {
        guard !id.isEmpty, files.fileExists(atPath: root.path) else { return }
        try files.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
        let file = artworkFile(id)
        if let existing = try? Data(contentsOf: file, options: .mappedIfSafe), existing == data { return }
        try data.write(to: file, options: .atomic)
    }

    func pruneArtwork(keeping ids: Set<String>) {
        guard let entries = try? files.contentsOfDirectory(at: artworkFolder, includingPropertiesForKeys: nil)
        else { return }
        let names = Set(ids.map { artworkFile($0).lastPathComponent })
        for entry in entries where entry.pathExtension == "thumb" && !names.contains(entry.lastPathComponent) {
            try? files.removeItem(at: entry)
        }
    }

    private func audio(_ folder: URL) -> URL { folder.appendingPathComponent("audio.flac") }
    private func metadata(_ folder: URL) -> URL { folder.appendingPathComponent("track.json") }

    func file(_ track: SonoraTrack) -> URL? {
        let file = audio(directory(track))
        guard !needsRemoval, track.size > 0,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, info.fileSize == Int(exactly: track.size) else { return nil }
        return file
    }

    func restore() -> [String: SonoraTrack] {
        if needsRemoval {
            try? clear()
            return [:]
        }
        let entries = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var tracks: [String: SonoraTrack] = [:]
        for folder in entries {
            if folder.lastPathComponent == artworkFolder.lastPathComponent { continue }
            if folder.lastPathComponent.hasPrefix(".partial-") {
                try? files.removeItem(at: folder)
                continue
            }
            guard let data = try? Data(contentsOf: metadata(folder)),
                  let track = try? JSONDecoder().decode(SonoraTrack.self, from: data),
                  directory(track).lastPathComponent == folder.lastPathComponent,
                  file(track) != nil else { continue }
            tracks[track.id] = track
        }
        return tracks
    }

    func updateMetadata(_ track: SonoraTrack) throws {
        guard file(track) != nil else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(track).write(to: metadata(directory(track)), options: .atomic)
    }

    @MainActor
    func save(_ track: SonoraTrack, from source: any SonoraSource,
              latest: () throws -> SonoraTrack,
              onProgress: (Double) throws -> Void) async throws -> SonoraTrack {
        if needsRemoval { try clear() }
        var base = root
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try base.setResourceValues(values)
        let temp = root.appendingPathComponent(".partial-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temp) }
        let url = audio(temp)
        guard files.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: url)
        var count: Int64 = 0
        do {
            try await source.transfer(track) { data in
                try Task.checkCancellation()
                guard !data.isEmpty, Int64(data.count) <= track.size - count else {
                    throw SonoraFailure.invalidResponse
                }
                try handle.write(contentsOf: data)
                count += Int64(data.count)
                try onProgress(Double(count) / Double(track.size))
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        try Task.checkCancellation()
        guard count == track.size, count >= 4 else { throw SonoraFailure.invalidResponse }
        let check = try FileHandle(forReadingFrom: url)
        defer { try? check.close() }
        guard try check.read(upToCount: 4) == Data("fLaC".utf8) else { throw SonoraFailure.invalidResponse }
        // The server catalog may have changed while transfer was suspended.
        let current = try latest()
        guard current.id == track.id, current.size == count else { throw SonoraFailure.streamChanged }
        try JSONEncoder().encode(current).write(to: metadata(temp), options: .atomic)
        let final = directory(track)
        if files.fileExists(atPath: final.path) { try files.removeItem(at: final) }
        // Both metadata and audio become visible through a single same-volume rename.
        try files.moveItem(at: temp, to: final)
        return current
    }

    func remove(_ track: SonoraTrack) throws {
        let final = directory(track)
        if files.fileExists(atPath: final.path) { try files.removeItem(at: final) }
    }

    func clear() throws {
        UserDefaults.standard.set(true, forKey: purgeKey)
        do {
            try files.removeItem(at: root)
        } catch CocoaError.fileNoSuchFile {
            // No local files remain.
        }
        UserDefaults.standard.removeObject(forKey: purgeKey)
    }
}
#endif
