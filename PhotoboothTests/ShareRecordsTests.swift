import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct ShareRecordsTests {
    @Test func failedReceiptWriteIsVisibleAndDoesNotRecordSuccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareFailure-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ShareFailure-\(UUID())")!)
        try FileManager.default.createDirectory(at: store.eventDirectory.appendingPathComponent(EventStore.shareRecordsFileName),
                                               withIntermediateDirectories: true)
        let record = ShareRecord(email: "guest@example.com", fileName: "photo.jpg", kind: .photo, eventID: store.event.id)
        #expect(throws: (any Error).self) { try store.addShareRecord(record) }
        #expect(store.shareRecords(forEvent: store.event.id).isEmpty)
        #expect(store.lastError?.contains(store.event.id.uuidString) == true)
    }

    @Test func corruptExistingReceiptsAreNotOverwritten() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareFailure-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ShareFailure-\(UUID())")!)
        let url = store.eventDirectory.appendingPathComponent(EventStore.shareRecordsFileName)
        let original = Data("unreadable receipts".utf8)
        try original.write(to: url)
        let record = ShareRecord(email: "guest@example.com", fileName: "photo.jpg", kind: .photo, eventID: store.event.id)
        #expect(throws: (any Error).self) { try store.addShareRecord(record) }
        #expect(try Data(contentsOf: url) == original)
        #expect(store.lastError != nil)
    }
}
