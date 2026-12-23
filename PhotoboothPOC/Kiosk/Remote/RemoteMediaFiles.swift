import Foundation

/// Slices of a Gallery item's full-size file for a Remote (`RemoteMediaQuery.fetchMedia`). Nothing
/// here touches the main actor; `RemoteHost` calls it from a utility-priority task, one slice at a
/// time. It only reads: on a Protected Event the file is the unlocked copy that `EventStore.unlock`
/// decrypted into `tmp/Unlocked` (ProtectedMedia's sealed format), which locking wipes, so serving
/// a Remote never leaves plaintext in the Event folder.
enum RemoteMediaFiles {
    enum Slice: Hashable, Sendable {
        /// The bytes asked for (fewer at the end of the file) and the file's whole size.
        case data(Data, total: Int)
        /// `offset` is at or past the end of the file, or the length isn't positive.
        case outOfRange
        /// The file is gone or can't be read.
        case unreadable
    }

    /// Up to `length` bytes of `url` from `offset`. An empty file answers one empty slice at 0.
    static func slice(of url: URL, offset: Int, length: Int) -> Slice {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? handle.close() }
        do {
            let total = Int(try handle.seekToEnd())
            guard offset >= 0, length > 0, offset < total || (offset == 0 && total == 0) else { return .outOfRange }
            try handle.seek(toOffset: UInt64(offset))
            let count = min(length, total - offset)
            let data = count > 0 ? (try handle.read(upToCount: count) ?? Data()) : Data()
            return .data(data, total: total)
        } catch {
            return .unreadable
        }
    }

    /// The MIME type a Remote saves or shares the file as.
    static func contentType(for kind: RemoteMediaItem.Kind) -> String {
        switch kind {
        case .composite: return "image/jpeg"
        case .gif: return "image/gif"
        case .message: return "video/quicktime"
        }
    }
}
