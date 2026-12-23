import Foundation
import Testing
@testable import PhotoboothPOC

/// Temporary folders spelled the way the booth iPad spells them.
///
/// On the booth iPad the container is under `/var`, a symlink to `/private/var`, and `NSTemporaryDirectory()`
/// says `/private/var/…`; Foundation drops `/private` only for paths that exist. The simulator's temporary
/// directory starts with `/Users`, so a test rooted there never meets the mismatch. These roots rebuild it
/// in both places: under the Mac's `/private/tmp` (`/tmp` is the same kind of symlink) in a simulator, which
/// a device app can't write to, and under the app's own temporary directory, spelled with `/private`, on a device.
enum TestPaths {
    /// A writable folder whose path starts with `/private`.
    static var privateTemporary: URL {
        #if targetEnvironment(simulator)
        let base = URL(fileURLWithPath: "/private/tmp/photobooth-tests", isDirectory: true)
        #else
        let path = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let base = URL(fileURLWithPath: path.hasPrefix("/private/") ? path : "/private" + path, isDirectory: true)
        #endif
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// `url` without its leading `/private`: the other spelling of the same folder.
    static func shortSpelling(_ url: URL) -> URL {
        let path = url.path
        precondition(path.hasPrefix("/private/"), "\(path) has no /private prefix")
        return URL(fileURLWithPath: String(path.dropFirst("/private".count)), isDirectory: url.hasDirectoryPath)
    }
}

extension URL {
    /// The same file under `newRoot`, for a copy of `root` (a relaunch snapshot). Compares path components
    /// without the `/private` prefix: a file that exists can come back as `/var/…` while its root says
    /// `/private/var/…`, so dropping a count of components lands in the wrong folder.
    func rebased(from root: URL, to newRoot: URL) -> URL {
        let base = StoragePath.components(root)
        let path = StoragePath.components(self)
        guard path.starts(with: base) else {
            Issue.record("\(self.path) isn't under \(root.path)")
            return newRoot.appendingPathComponent("not-under-root")
        }
        return path.dropFirst(base.count).reduce(newRoot) { $0.appendingPathComponent($1) }
    }
}

@Suite("Storage paths")
struct StoragePathTests {
    /// A real folder whose path starts with `/private`, named the way the device's temporary directory is.
    private func privateRoot() throws -> URL {
        let root = TestPaths.privateTemporary.appendingPathComponent("photobooth-paths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func thePrivatePrefixIsIgnoredOnBothSides() {
        #expect(StoragePath.components(URL(fileURLWithPath: "/private/var/mobile/a"))
            == StoragePath.components(URL(fileURLWithPath: "/var/mobile/a")))
        #expect(StoragePath.components(URL(fileURLWithPath: "/private/tmp/x")) == ["/", "tmp", "x"])
        #expect(StoragePath.components(URL(fileURLWithPath: "/private/other/x")) == ["/", "private", "other", "x"])
        #expect(StoragePath.key(URL(fileURLWithPath: "/private/var/a/b.jpg")) == "/var/a/b.jpg")
    }

    @Test func aFileNotWrittenYetIsInsideItsExistingRoot() throws {
        let root = try privateRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Events/one/Composites/a.jpg")
        #expect(StoragePath.relative(missing, to: root) == "Events/one/Composites/a.jpg")
        #expect(StoragePath.isWithin(missing, root, resolvingSymlinks: true))
        // The same check from the other side: the root spelled without /private, the file with it.
        let shortRoot = TestPaths.shortSpelling(root)
        #expect(StoragePath.relative(missing, to: shortRoot) == "Events/one/Composites/a.jpg")
    }

    @Test func aSymlinkOutOfTheRootIsStillRefused() throws {
        let root = try privateRoot()
        let outside = try privateRoot()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        let link = root.appendingPathComponent("Events")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let escaped = link.appendingPathComponent("a.jpg")
        #expect(StoragePath.relative(escaped, to: root) == "Events/a.jpg")
        #expect(!StoragePath.isWithin(escaped, root, resolvingSymlinks: true))
    }

    @Test func theDeletionJournalAcceptsAFileNotWrittenYetUnderAPrivateRoot() throws {
        let root = try privateRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = DeletionJournal(rootURL: root)
        let missing = root.appendingPathComponent("Events/one/Composites/a.jpg")
        #expect(try journal.relativePath(for: missing) == "Events/one/Composites/a.jpg")
        let shortSpelling = TestPaths.shortSpelling(root).appendingPathComponent("Events/one/b.jpg")
        #expect(try journal.relativePath(for: shortSpelling) == "Events/one/b.jpg")
        #expect(throws: (any Error).self) { try journal.relativePath(for: TestPaths.shortSpelling(TestPaths.privateTemporary).appendingPathComponent("elsewhere/c.jpg")) }
    }
}
