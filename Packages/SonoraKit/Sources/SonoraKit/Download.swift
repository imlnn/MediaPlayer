import Foundation

extension SonoraClient {
  /// Delivers the exact original in order, at most 1 MiB per callback. The caller
  /// owns a temporary destination and publishes it only after successful return.
  @MainActor public func copyOriginal(
    for track: Track, write: @MainActor (Data) throws -> Void
  ) async throws {
    let info = try await streamInfo(for: track)
    var offset: Int64 = 0
    while offset < info.size {
      try Task.checkCancellation()
      let end = offset + min(info.size - offset, 1 << 20)
      let data = try await read(offset..<end, from: info)
      try Task.checkCancellation()
      try write(data)
      offset = end
    }
  }
}
