import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct MediaRecoveryTests {
    private func makeStore(root: URL? = nil, temporary: URL? = nil) -> EventStore {
        let root = root ?? TestPaths.privateTemporary.appendingPathComponent("MediaRecoveryTests-\(UUID())")
        return EventStore(rootURL: root, defaults: UserDefaults(suiteName: "Recovery-\(UUID())")!,
                          temporaryRecoveryRootURL: temporary ?? root.appendingPathComponent("TemporaryRecovery"))
    }

    @Test func reimportPreservesIdentityLayoutAndProvenanceWithoutSwitchingEvent() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        store.event.name = "Original Event"
        let original = store.event
        let rescued = try store.recoverComposite(jpegData: Data("jpeg".utf8), layout: LayoutPreset.stripOfThree.layout,
                                                isTest: false, event: original, reason: "Disk write failed")
        store.startNewEvent(named: "Current Event")
        let current = store.event
        let record = try #require(store.recoveryRecords().first)
        #expect(record.eventID == original.id)
        #expect(record.eventName == original.name)
        #expect(record.reason == "Disk write failed")
        guard case .composite(let imported) = try store.reimportRecovery(record) else { Issue.record("Wrong media type"); return }
        #expect(imported.id == rescued.id)
        #expect(imported.createdAt == rescued.createdAt)
        #expect(imported.layoutID == rescued.layoutID)
        #expect(imported.layoutName == rescued.layoutName)
        #expect(store.event == current)
        #expect(FileManager.default.fileExists(atPath: rescued.fileURL.path))
        #expect(try Data(contentsOf: imported.fileURL) == Data("jpeg".utf8))
        #expect(store.composites().isEmpty)
        let reopened = makeStore(root: store.rootURL)
        let loaded = try #require(reopened.recoveryRecords().first)
        #expect(loaded.isImported)
        try reopened.reimportRecovery(loaded)
        reopened.switchToEvent(id: original.id)
        #expect(reopened.composites().map(\.id) == [rescued.id])
    }

    @Test func testGifReimportKeepsStyleAndStaysOutOfGalleryAndExport() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let gif = try store.recoverGif(data: Data("gif".utf8), style: .boomerang, isTest: true, event: store.event)
        let record = try #require(store.recoveryRecords().first)
        guard case .gif(let imported) = try store.reimportRecovery(record) else { Issue.record("Wrong media type"); return }
        #expect(imported.id == gif.id)
        #expect(imported.style == .boomerang)
        #expect(imported.createdAt == gif.createdAt)
        #expect(imported.isTest)
        #expect(imported.fileURL.deletingLastPathComponent() == store.testSessionsDirectory)
        #expect(store.gifs().isEmpty)
        #expect(store.composites(includingTests: true).isEmpty)
        #expect(store.gifs(includingTests: true).map(\.id) == [gif.id])
        #expect(store.summary(forEvent: store.event.id).compositeCount == 0)
        let zip = try store.exportArchive(forEvent: store.event.id)
        defer { try? FileManager.default.removeItem(at: zip) }
        #expect(try Data(contentsOf: zip).range(of: Data(gif.id.uuidString.utf8)) == nil)
    }

    @Test func legacyMetadataRebasesAfterContainerMoveAndImportsIdempotently() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let id = UUID()
        let directory = store.rootURL.appendingPathComponent("Recovery/\(store.event.id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let gif = Gif(id: id, style: .stopMotion, fileURL: URL(fileURLWithPath: "/old/container/Recovery/\(store.event.id)/\(id).gif"))
        try Data("gif".utf8).write(to: directory.appendingPathComponent("\(id).gif"))
        try JSONEncoder().encode(gif).write(to: directory.appendingPathComponent("\(id).json"))
        let record = try #require(store.recoveryRecords().first)
        #expect(record.fileURL == directory.appendingPathComponent("\(id).gif"))
        #expect(record.payload?.kind == "GIF")
        try store.reimportRecovery(record)
        try makeStore(root: store.rootURL).reimportRecovery(record)
        #expect(store.gifs().map(\.id) == [id])
    }

    @Test func deletedEventBlocksReimportButRetainsExportableCopy() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let original = store.event
        let rescued = try store.recoverGif(data: Data("gif".utf8), style: .stopMotion, isTest: false, event: original)
        store.startNewEvent(named: "Next")
        try store.deletePastEvent(id: original.id)
        let record = try #require(store.recoveryRecords().first)
        #expect(!record.canImport)
        #expect(record.issue?.contains("deleted") == true)
        #expect(record.eventName == original.name)
        #expect(record.fileURL == rescued.fileURL)
        #expect(throws: MediaRecovery.RecoveryError.missingEvent) { try store.reimportRecovery(record) }
        #expect(!FileManager.default.fileExists(atPath: store.directory(forEvent: original.id).path))
    }

    /// The booth's store root is spelled `/var/…` (Application Support),
    /// the test sandbox's and `tmp`'s `/private/var/…`, and listing a folder can answer with the other spelling.
    /// A rescued file, its record and its reimported copy keep the store's spelling, so they equal the URLs the
    /// Event Store and the Print Queue hand out for the same file.
    @Test(arguments: [false, true])
    func recoveryURLsKeepTheStoresSpelling(shortSpelling: Bool) throws {
        let privateRoot = TestPaths.privateTemporary.appendingPathComponent("MediaRecoveryTests-\(UUID())")
        let root = shortSpelling ? TestPaths.shortSpelling(privateRoot) : privateRoot
        let store = makeStore(root: root)
        defer { try? FileManager.default.removeItem(at: privateRoot) }
        let rescued = try store.recoverGif(data: Data("gif".utf8), style: .boomerang, isTest: true, event: store.event)
        #expect(rescued.fileURL.path.hasPrefix(root.path + "/"))
        let record = try #require(store.recoveryRecords().first)
        #expect(record.fileURL == rescued.fileURL)
        guard case .gif(let imported) = try store.reimportRecovery(record) else { Issue.record("Wrong media type"); return }
        #expect(imported.fileURL.deletingLastPathComponent() == store.testSessionsDirectory)
    }

    @Test func guestbookRescueFailureRetainsRecorderSource() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let source = store.rootURL.appendingPathComponent("recording.mov")
        try Data("movie".utf8).write(to: source)
        let message = GuestbookMessage(fileURL: source, duration: 7)
        try Data("blocked".utf8).write(to: store.rootURL.appendingPathComponent("Recovery"))
        try Data("blocked".utf8).write(to: store.recovery.temporaryRootURL)
        #expect(throws: (any Error).self) {
            try store.recoverGuestbookMessage(message, event: store.event, reason: "Import failed")
        }
        #expect(try Data(contentsOf: source) == Data("movie".utf8))
    }

    @Test func temporaryRescueSurvivesReloadAndGuestbookImportPreservesDetails() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let source = store.rootURL.appendingPathComponent("recording.mov")
        try Data("movie".utf8).write(to: source)
        try Data("blocked".utf8).write(to: store.rootURL.appendingPathComponent("Recovery"))
        let original = GuestbookMessage(fileURL: source, duration: 12, isTest: true)
        let rescued = try store.recoverGuestbookMessage(original, event: store.event, reason: "Import failed")
        #expect(FileManager.default.fileExists(atPath: source.path))
        let reopened = makeStore(root: store.rootURL)
        let record = try #require(reopened.recoveryRecords().first)
        #expect(record.isTemporary)
        guard case .message(let imported) = try reopened.reimportRecovery(record) else { Issue.record("Wrong media type"); return }
        #expect(imported.id == original.id)
        #expect(imported.duration == original.duration)
        #expect(imported.recordedAt == original.recordedAt)
        #expect(imported.isTest)
        #expect(reopened.guestbookMessages().isEmpty)
        #expect(reopened.guestbookMessages(includingTests: true).map(\.id) == [original.id])
        #expect(FileManager.default.fileExists(atPath: rescued.fileURL.path))
    }

    @Test func inventoryRetainsCorruptMissingAndOrphanRecords() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let rescued = try store.recoverGif(data: Data("gif".utf8), style: .stopMotion, isTest: false, event: store.event)
        let directory = rescued.fileURL.deletingLastPathComponent()
        try FileManager.default.removeItem(at: rescued.fileURL)
        let corruptID = UUID()
        try Data("broken JSON".utf8).write(to: directory.appendingPathComponent("\(corruptID).json"))
        try Data("movie".utf8).write(to: directory.appendingPathComponent("\(corruptID).mov"))
        let orphanID = UUID()
        try Data("jpeg".utf8).write(to: directory.appendingPathComponent("\(orphanID).jpg"))
        let records = store.recoveryRecords()
        #expect(records.count == 3)
        #expect(records.allSatisfy { !$0.canImport })
        #expect(records.first { $0.payload?.id == rescued.id }?.issue?.contains("missing") == true)
        #expect(records.filter { $0.fileURL != nil }.count == 2)
    }

    @Test func failedReimportRetainsRescueAndRetryDoesNotDuplicate() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let rescued = try store.recoverGif(data: Data("gif".utf8), style: .stopMotion, isTest: false, event: store.event)
        let record = try #require(store.recoveryRecords().first)
        let metadata = store.gifsDirectory.appendingPathComponent("\(rescued.id).json")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try store.reimportRecovery(record) }
        #expect(try Data(contentsOf: rescued.fileURL) == Data("gif".utf8))
        try FileManager.default.removeItem(at: metadata)
        try store.reimportRecovery(record)
        try store.reimportRecovery(record)
        #expect(store.gifs().count == 1)
    }

    @Test func conflictingDestinationAndUnrelatedMetadataCannotBeImported() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let rescued = try store.recoverGif(data: Data("gif".utf8), style: .stopMotion, isTest: false, event: store.event)
        let record = try #require(store.recoveryRecords().first)
        let target = store.gifsDirectory.appendingPathComponent(rescued.fileURL.lastPathComponent)
        try Data("different".utf8).write(to: target)
        #expect(throws: MediaRecovery.RecoveryError.conflictingDestination) { try store.reimportRecovery(record) }
        #expect(try Data(contentsOf: target) == Data("different".utf8))
        let unrelatedID = UUID()
        let unrelated = Gif(id: unrelatedID, style: .stopMotion, fileURL: rescued.fileURL)
        try JSONEncoder().encode(unrelated).write(to: record.metadataURL, options: .atomic)
        let invalid = try #require(store.recoveryRecords().first)
        #expect(!invalid.canImport)
        #expect(throws: MediaRecovery.RecoveryError.invalidRecord) { try store.reimportRecovery(invalid) }
        #expect(!FileManager.default.fileExists(atPath: store.gifsDirectory.appendingPathComponent("\(unrelatedID).gif").path))
    }

    @Test func unavailableInventoryIsReportedRatherThanEmptySuccess() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let root = store.rootURL.appendingPathComponent("Recovery")
        try Data("blocked".utf8).write(to: root)
        #expect(store.recoveryInventory().records.isEmpty)
        #expect(store.recoveryInventory().issues.count == 1)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("blocked".utf8).write(to: root.appendingPathComponent(store.event.id.uuidString))
        let inventory = store.recoveryInventory()
        #expect(inventory.records.isEmpty)
        #expect(inventory.issues.count == 1)
        #expect(inventory.issues.first?.contains(store.event.id.uuidString) == true)
    }

    @Test func systemStyleSymlinkAncestorIsAllowedButMediaEscapeIsRejected() throws {
        let base = TestPaths.privateTemporary.appendingPathComponent("RecoveryLinks-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let actual = base.appendingPathComponent("actual")
        let alias = base.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
        let store = makeStore(root: alias.appendingPathComponent("Kiosk"))
        let rescued = try store.recoverGif(data: Data("gif".utf8), style: .stopMotion, isTest: false, event: store.event)
        let record = try #require(store.recoveryRecords().first)
        #expect(record.canImport)
        try store.reimportRecovery(record)
        let unrelated = actual.appendingPathComponent("unrelated.gif")
        try Data("other".utf8).write(to: unrelated)
        try FileManager.default.removeItem(at: rescued.fileURL)
        try FileManager.default.createSymbolicLink(at: rescued.fileURL, withDestinationURL: unrelated)
        let invalid = try #require(store.recoveryRecords().first)
        #expect(!invalid.canImport)
        #expect(invalid.fileURL == nil)
        #expect(throws: MediaRecovery.RecoveryError.invalidRecord) { try store.reimportRecovery(record) }
    }
}
