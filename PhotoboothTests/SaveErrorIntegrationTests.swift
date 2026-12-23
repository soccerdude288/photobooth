import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct SaveErrorIntegrationTests {
    @Test func eventFailureRetainsProvenanceAcrossSwitchAndReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SaveErrorIntegration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root)
        let original = store.event
        store.reportSaveFailure(CocoaError(.fileWriteOutOfSpace), operation: "Composite", event: original)
        let message = store.lastError
        store.startNewEvent(named: "Next Event")
        let reopened = EventStore(rootURL: root)
        #expect(reopened.lastError == message)
        #expect(reopened.saveErrors.entries.first?.eventID == original.id)
        reopened.clearError()
        #expect(EventStore(rootURL: root).lastError == nil)
        #expect(EventStore(rootURL: root).saveErrors.entries.count == 1)
    }

    @Test func adapterFailureIsRecordedOnceAndSuccessfulRetryKeepsHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SaveErrorIntegration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root)
        let indexURL = root.appendingPathComponent("photos-index.json")
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        let index = PhotoLibraryIndex(url: indexURL)
        let fakes = FakeDevices()
        let env = AppEnvironment(usesFakeDevices: true, camera: fakes.camera, preview: fakes.preview,
                                 recorder: fakes.recorder, printer: fakes.printer, store: store, fakes: fakes,
                                 pocCamera: CameraController(), pocHDMI: HDMICapture(), pocGIF: GIFMaker(), photosIndex: index)
        #expect(store.saveErrors.entries.count == 1)
        env.refreshPersistenceErrors()
        #expect(store.saveErrors.entries.count == 1)
        store.clearError()
        #expect(env.statusLevel == .red)
        try FileManager.default.removeItem(at: indexURL)
        index.retryPersistence()
        env.refreshPersistenceErrors()
        #expect(store.lastError == nil)
        #expect(store.saveErrors.entries.count == 1)
        index.record(key: "first", assetID: "asset")
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        index.record(key: "second", assetID: "asset-2")
        env.refreshPersistenceErrors()
        #expect(store.saveErrors.entries.count == 2)
        #expect(EventStore(rootURL: root).saveErrors.unacknowledged.count == 1)
    }

    @Test func aTransientIndexFailureIsRecordedEvenWhenTheNextSaveSucceeds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SaveErrorIntegration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root)
        let indexURL = root.appendingPathComponent("photos-index.json")
        let index = PhotoLibraryIndex(url: indexURL)
        let fakes = FakeDevices()
        let env = AppEnvironment(usesFakeDevices: true, camera: fakes.camera, preview: fakes.preview,
                                 recorder: fakes.recorder, printer: fakes.printer, store: store, fakes: fakes,
                                 pocCamera: CameraController(), pocHDMI: HDMICapture(), pocGIF: GIFMaker(), photosIndex: index)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        index.record(key: "rescued", assetID: "asset")
        try FileManager.default.removeItem(at: indexURL)
        index.retryPersistence()
        #expect(index.persistenceError == nil)
        // The callback crosses to the main actor, without waiting for the status monitor.
        for _ in 0..<100 where store.saveErrors.entries.isEmpty { await Task.yield() }
        #expect(store.saveErrors.entries.count == 1)
        env.refreshPersistenceErrors()
        #expect(EventStore(rootURL: root).saveErrors.unacknowledged.count == 1)
    }
}
