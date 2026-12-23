import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct SaveErrorHistoryTests {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SaveErrorHistoryTests-\(UUID())")
            .appendingPathComponent("save-errors.json")
    }

    @Test func failureAndAcknowledgementSurviveReloadWithOriginalEvent() throws {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let event = Event(name: "Original Event")
        let history = SaveErrorHistory(url: url)
        history.record(message: "Composite failed", operation: "Composite", event: event)
        history.record(message: "Queue failed", operation: "Print Queue")
        let reopened = SaveErrorHistory(url: url)
        #expect(reopened.unacknowledged.count == 2)
        #expect(reopened.entries.first?.eventID == event.id)
        #expect(reopened.entries.first?.eventName == event.name)
        reopened.acknowledge(try #require(reopened.entries.first).id)
        let acknowledged = SaveErrorHistory(url: url)
        #expect(acknowledged.entries.count == 2)
        #expect(acknowledged.unacknowledged.map(\.operation) == ["Print Queue"])
        acknowledged.acknowledgeAll()
        #expect(SaveErrorHistory(url: url).unacknowledged.isEmpty)
        #expect(SaveErrorHistory(url: url).entries.count == 2)
    }

    @Test func failedWriteRetainsEntriesAndRetryPersistsAcknowledgement() throws {
        let url = makeURL()
        let root = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("blocked".utf8).write(to: root)
        let history = SaveErrorHistory(url: url)
        history.record(message: "GIF failed", operation: "GIF")
        #expect(history.persistenceError != nil)
        #expect(history.entries.count == 1)
        history.acknowledgeAll()
        try FileManager.default.removeItem(at: root)
        history.retryPersistence()
        #expect(history.persistenceError == nil)
        let reopened = SaveErrorHistory(url: url)
        #expect(reopened.entries.count == 1)
        #expect(reopened.unacknowledged.isEmpty)
    }

    @Test func corruptHistoryIsPreservedUntilRepairedThenMerged() throws {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("damaged history".utf8)
        try corrupt.write(to: url)
        let history = SaveErrorHistory(url: url)
        #expect(history.persistenceError != nil)
        history.record(message: "New failure", operation: "Composite")
        history.retryPersistence()
        #expect(try Data(contentsOf: url) == corrupt)
        let restored = SaveErrorHistory.Entry(id: UUID(), occurredAt: Date(), eventID: nil,
                                             eventName: nil, operation: "Old failure", message: "Restored")
        try JSONEncoder().encode([restored]).write(to: url)
        history.retryPersistence()
        #expect(history.persistenceError == nil)
        #expect(SaveErrorHistory(url: url).entries.map(\.operation) == ["Old failure", "Composite"])
    }
}
