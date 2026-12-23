import Foundation
import UniformTypeIdentifiers

/// Why `RemoteClient.download` failed. A cancelled download throws `CancellationError` instead.
enum RemoteDownloadError: Error, Equatable {
    /// The Event is protected and locked at the booth.
    case locked
    /// The item was deleted, or its file can't be read.
    case notFound
    /// The booth won't send it (a Guestbook Message: "Get this one at the iPad").
    case refused(RemoteRefusal)
    /// The link to the booth ended mid-download. Nothing is retried.
    case disconnected
    /// The booth didn't answer a chunk in time.
    case noAnswer
    /// A reply that doesn't fit the request (another file, a changed size).
    case unexpectedReply

    /// What the Remote shows.
    var message: String {
        switch self {
        case .locked: return "This Event is locked"
        case .notFound: return "This item is no longer at the booth"
        case .refused(let refusal): return refusal.message
        case .disconnected: return "The connection to the booth was lost"
        case .noAnswer: return "The booth isn't answering"
        case .unexpectedReply: return "The booth sent something unexpected"
        }
    }
}

/// A full-size Composite or GIF downloaded from the booth into the phone's temp folder, for the
/// viewer and share sheet. Nothing from a guest stays on the Operator's phone:
/// the file is deleted by `discard()`, or when this is released.
final class RemoteDownload: @unchecked Sendable {
    /// Where downloads live while in use.
    static var defaultFolder: URL {
        KioskLaunch.storage.remoteDownloadsURL
    }

    let url: URL
    /// `image/jpeg` or `image/gif`, as the booth sent it.
    let contentType: String
    /// Bytes in the file.
    let size: Int

    private init(url: URL, contentType: String, size: Int) {
        self.url = url
        self.contentType = contentType
        self.size = size
    }

    /// Files in `folder` now: none once every viewer has closed.
    static func filesOnDisk(in folder: URL = defaultFolder) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0
    }

    /// Deletes every file in `folder`: what a closed Gallery, or an app killed while its viewer was
    /// open, left behind. Only the Gallery's viewer holds downloads, so nothing in use is removed.
    static func removeLeftovers(in folder: URL = defaultFolder) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Deletes the file now. Safe to call more than once.
    func discard() {
        try? FileManager.default.removeItem(at: url)
    }

    deinit { discard() }

    /// Writes the chunks as they arrive, into a file only this app can read while the phone is unlocked.
    final class Writer {
        let url: URL
        private let handle: FileHandle

        init(in folder: URL, contentType: String) throws {
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let ext = UTType(mimeType: contentType)?.preferredFilenameExtension ?? "bin"
            url = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            handle = try FileHandle(forWritingTo: url)
        }

        func append(_ data: Data) throws {
            try handle.write(contentsOf: data)
        }

        func finish(contentType: String, size: Int) throws -> RemoteDownload {
            try handle.close()
            return RemoteDownload(url: url, contentType: contentType, size: size)
        }

        /// Closes and deletes the partial file.
        func discard() {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }
    }
}
