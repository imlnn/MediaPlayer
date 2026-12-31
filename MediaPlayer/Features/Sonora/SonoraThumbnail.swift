#if os(iOS) || os(macOS)
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One catalog revision. Keep encoded thumbnails only, with predictable eviction on rapid scrolling.
struct SonoraArtworkCache {
    private var images: [String: Data] = [:]
    private var order: [String] = []
    private var bytes = 0

    mutating func value(for id: String) -> Data? {
        guard let data = images[id] else { return nil }
        touch(id)
        return data
    }

    mutating func insert(_ data: Data, for id: String) {
        bytes -= images.updateValue(data, forKey: id)?.count ?? 0
        bytes += data.count
        touch(id)
        while order.count > 128 || bytes > 32 << 20 {
            bytes -= images.removeValue(forKey: order.removeFirst())?.count ?? 0
        }
    }

    private mutating func touch(_ id: String) {
        guard order.last != id else { return }
        order.removeAll { $0 == id }
        order.append(id)
    }
}

/// The Sonora cover endpoint returns a JPEG or PNG. Bound decoding before creating an NSImage.
nonisolated enum SonoraThumbnail {
    private static let edge = 512
    private static let byteLimit = 2 << 20

    static func read(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= byteLimit,
              let data = try? Data(contentsOf: url) else { return nil }
        return make(data)
    }

    static func make(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= byteLimit,
              data.starts(with: [0xff, 0xd8, 0xff]) || data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height), width * height <= 64_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        if max(width, height) <= edge { return data }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), bytes.length <= byteLimit else { return nil }
        return bytes as Data
    }
}
#endif
