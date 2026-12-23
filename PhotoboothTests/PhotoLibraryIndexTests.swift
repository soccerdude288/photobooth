import Foundation
import Testing
@testable import PhotoboothPOC

struct PhotoLibraryIndexTests {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoLibraryIndexTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("photos-index.json")
    }

    /// Returns a URL whose parent directory is a regular file, so every save fails.
    private func makeBlockedURL() -> (url: URL, blocker: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoLibraryIndexTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let blocker = base.appendingPathComponent("blocker")
        FileManager.default.createFile(atPath: blocker.path, contents: Data())
        return (blocker.appendingPathComponent("photos-index.json"), blocker)
    }

    private func makeCorruptURL(_ bytes: Data) -> URL {
        let url = makeURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? bytes.write(to: url)
        return url
    }

    @Test func failedSaveKeepsMappingsInMemoryAndReportsError() {
        let (url, _) = makeBlockedURL()
        let index = PhotoLibraryIndex(url: url)
        #expect(index.persistenceError == nil)

        index.record(key: "key", assetID: "asset")

        #expect(index.assetIDs(forKey: "key") == ["asset"])
        #expect(index.persistenceError != nil)
    }

    @Test func retryAfterWriteFailureClearsErrorAndPersists() {
        let (url, blocker) = makeBlockedURL()
        let index = PhotoLibraryIndex(url: url)
        index.record(key: "key", assetID: "asset")
        #expect(index.persistenceError != nil)

        try? FileManager.default.removeItem(at: blocker)
        index.retryPersistence()

        #expect(index.persistenceError == nil)
        #expect(PhotoLibraryIndex(url: url).assetIDs(forKey: "key") == ["asset"])
    }

    @Test func persistenceErrorReadsAreSafeDuringConcurrentFailedWrites() {
        let (url, _) = makeBlockedURL()
        let index = PhotoLibraryIndex(url: url)
        let count = 80

        DispatchQueue.concurrentPerform(iterations: count) { i in
            if i % 2 == 0 {
                index.record(key: "key-\(i)", assetID: "asset-\(i)")
            } else {
                _ = index.persistenceError
            }
        }

        #expect(index.persistenceError != nil)
        for i in stride(from: 0, to: count, by: 2) {
            #expect(index.assetIDs(forKey: "key-\(i)") == ["asset-\(i)"], "key-\(i) lost after failed saves")
        }
    }

    @Test func corruptIndexReportsErrorAndIsNotOverwritten() {
        let garbage = Data("not json {".utf8)
        let url = makeCorruptURL(garbage)
        let index = PhotoLibraryIndex(url: url)
        #expect(index.persistenceError != nil)

        index.record(key: "new", assetID: "asset")
        #expect(index.assetIDs(forKey: "new") == ["asset"])
        #expect((try? Data(contentsOf: url)) == garbage, "corrupt file was overwritten by a mutation")

        index.retryPersistence()
        #expect(index.persistenceError != nil, "retry should fail while the file is still corrupt")
        #expect((try? Data(contentsOf: url)) == garbage, "corrupt file was overwritten by a retry")
    }

    @Test func repairedIndexReplaysChangesMadeWhileCorrupt() {
        let url = makeCorruptURL(Data("not json {".utf8))
        let index = PhotoLibraryIndex(url: url)
        index.record(key: "new", assetID: "asset")

        let repaired = Data(#"{"assets":{"old":["old-asset"]},"compositeShots":{}}"#.utf8)
        try? repaired.write(to: url)
        index.retryPersistence()

        #expect(index.persistenceError == nil)
        #expect(index.assetIDs(forKey: "old") == ["old-asset"])
        #expect(index.assetIDs(forKey: "new") == ["asset"])

        let reloaded = PhotoLibraryIndex(url: url)
        #expect(reloaded.assetIDs(forKey: "old") == ["old-asset"], "repaired mapping lost on reload")
        #expect(reloaded.assetIDs(forKey: "new") == ["asset"], "replayed mapping lost on reload")
    }

    @Test func forgetWhileCorruptDoesNotDropMappingsTheFileStillHolds() {
        let url = makeCorruptURL(Data("not json {".utf8))
        let index = PhotoLibraryIndex(url: url)
        // "old" is in the file but unknown to memory, so this forget must not remove it on repair.
        index.forget(keys: ["old"])

        let repaired = Data(#"{"assets":{"old":["old-asset"]},"compositeShots":{}}"#.utf8)
        try? repaired.write(to: url)
        index.retryPersistence()

        #expect(index.persistenceError == nil)
        #expect(PhotoLibraryIndex(url: url).assetIDs(forKey: "old") == ["old-asset"], "forget replay dropped a mapping it never saw")
    }

    @Test func concurrentRecordsAllSurviveReload() {
        let url = makeURL()
        let index = PhotoLibraryIndex(url: url)
        let count = 120

        DispatchQueue.concurrentPerform(iterations: count) { i in
            index.record(key: "key-\(i)", assetID: "asset-\(i)")
        }

        for i in 0..<count {
            #expect(index.assetIDs(forKey: "key-\(i)") == ["asset-\(i)"])
        }

        let reloaded = PhotoLibraryIndex(url: url)
        for i in 0..<count {
            #expect(reloaded.assetIDs(forKey: "key-\(i)") == ["asset-\(i)"], "key-\(i) lost on reload")
        }
    }

    @Test func linkingAgainAddsToTheCompositesDigests() {
        let url = makeURL()
        let index = PhotoLibraryIndex(url: url)
        let compositeID = UUID()
        // The camera's files and the Original Shots are linked separately, in either order.
        index.link(compositeID: compositeID, shotDigests: ["original-1"])
        index.link(compositeID: compositeID, shotDigests: ["shot-1", "shot-2", "original-1"])
        index.link(compositeID: compositeID, shotDigests: ["original-2"])
        #expect(PhotoLibraryIndex(url: url).shotDigests(forComposite: compositeID) == ["original-1", "shot-1", "shot-2", "original-2"])
    }

    @Test func linkAndForgetRoundtripSurvivesReload() {
        let url = makeURL()
        let index = PhotoLibraryIndex(url: url)
        let compositeID = UUID()
        let shots = ["digest-a", "digest-b", "digest-c"]

        index.record(key: "composite-digest", assetID: "composite-asset")
        index.record(key: "gif-digest", assetID: "gif-asset")
        index.link(compositeID: compositeID, shotDigests: shots)

        let afterLink = PhotoLibraryIndex(url: url)
        #expect(afterLink.assetIDs(forKey: "composite-digest") == ["composite-asset"])
        #expect(afterLink.assetIDs(forKey: "gif-digest") == ["gif-asset"])
        #expect(afterLink.shotDigests(forComposite: compositeID) == shots)

        index.forget(keys: ["composite-digest"], compositeID: compositeID)

        let afterForget = PhotoLibraryIndex(url: url)
        #expect(afterForget.assetIDs(forKey: "composite-digest").isEmpty)
        #expect(afterForget.shotDigests(forComposite: compositeID).isEmpty)
        #expect(afterForget.assetIDs(forKey: "gif-digest") == ["gif-asset"])
    }

    @Test func concurrentMixedMutationsReloadToSameState() {
        let url = makeURL()
        let index = PhotoLibraryIndex(url: url)
        let count = 60
        let composites = (0..<count).map { _ in UUID() }

        DispatchQueue.concurrentPerform(iterations: count * 2) { i in
            if i % 2 == 0 {
                index.record(key: "mixed-\(i)", assetID: "asset-\(i)")
            } else {
                let n = i / 2
                index.link(compositeID: composites[n], shotDigests: ["shot-\(n)"])
            }
        }

        // Forget the record key and link for every even-indexed composite, concurrently.
        DispatchQueue.concurrentPerform(iterations: count) { n in
            if n % 2 == 0 {
                index.forget(keys: ["mixed-\(n * 2)"], compositeID: composites[n])
            }
        }

        let reloaded = PhotoLibraryIndex(url: url)
        for n in 0..<count {
            if n % 2 == 0 {
                #expect(reloaded.assetIDs(forKey: "mixed-\(n * 2)").isEmpty)
                #expect(reloaded.shotDigests(forComposite: composites[n]).isEmpty)
            } else {
                #expect(reloaded.assetIDs(forKey: "mixed-\(n * 2)") == ["asset-\(n * 2)"])
                #expect(reloaded.shotDigests(forComposite: composites[n]) == ["shot-\(n)"])
            }
        }
    }
}
