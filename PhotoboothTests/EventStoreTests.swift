import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

@MainActor
struct EventStoreTests {
    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("EventStoreTests-\(UUID().uuidString)")
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "EventStoreTests-\(UUID().uuidString)")!
    }

    @Test func currentEventPersistsAcrossLaunches() {
        let root = makeRoot()
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        store.event.name = "Jess's 30th"
        store.event.layoutPreset = .stripOfThree
        store.event.copiesPerSession = 2

        let reopened = EventStore(rootURL: root, defaults: makeDefaults())
        #expect(reopened.event == store.event)
        #expect(reopened.event.name == "Jess's 30th")
        #expect(reopened.event.layoutPreset == .stripOfThree)
    }

    @Test func compositesAreListedAndTestOnesKeptOut() throws {
        let store = EventStore(rootURL: makeRoot(), defaults: makeDefaults())
        let real = try store.saveComposite(jpegData: Data([0xFF, 0xD8]), preset: .heroAndTwo)
        let test = try store.saveComposite(jpegData: Data([0xFF, 0xD8]), preset: .heroAndTwo, isTest: true)
        #expect(store.composites().map(\.id) == [real.id])
        #expect(Set(store.composites(includingTests: true).map(\.id)) == [real.id, test.id])
        #expect(real.fileURL.deletingLastPathComponent() == store.compositesDirectory)
        #expect(store.contentRevision == 2)
    }

    @Test func guestbookMessageIsMovedIntoTheEvent() throws {
        let store = EventStore(rootURL: makeRoot(), defaults: makeDefaults())
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        try Data("movie".utf8).write(to: temp)
        let stored = try store.importGuestbookMessage(GuestbookMessage(fileURL: temp, duration: 12))
        #expect(stored.fileURL.deletingLastPathComponent() == store.guestbookDirectory)
        #expect(FileManager.default.fileExists(atPath: stored.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        #expect(store.guestbookMessages().map(\.id) == [stored.id])
    }

    @Test func newEventsAreListed() {
        let store = EventStore(rootURL: makeRoot(), defaults: makeDefaults())
        let first = store.event
        store.startNewEvent(named: "Wedding")
        #expect(store.event.name == "Wedding")
        #expect(Set(store.allEvents().map(\.id)) == [first.id, store.event.id])
        store.deleteEvent(id: first.id)
        #expect(store.allEvents().map(\.id) == [store.event.id])
    }

    @Test func operatorPINDefaultsTo1234() {
        let store = EventStore(rootURL: makeRoot(), defaults: makeDefaults())
        #expect(store.operatorPIN == "1234")
        store.operatorPIN = "4321"
        #expect(store.operatorPIN == "4321")
    }

    @Test func failedMediaSaveRemainsVisibleAfterEventSettingsSave() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        let blocked = store.eventDirectory.appendingPathComponent("Composites")
        try Data("blocked".utf8).write(to: blocked)
        #expect(throws: (any Error).self) {
            try store.saveComposite(jpegData: Data([1]), preset: .heroAndTwo)
        }
        let error = try #require(store.lastError)
        #expect(error.contains(store.event.name))
        store.event.copiesPerSession = 2
        #expect(store.lastError == error)
        #expect(store.contentRevision == 0)
    }

    @Test func guestbookMetadataFailurePreservesRecordingAndRemovesPartialCopy() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        let source = root.appendingPathComponent("recording.mov")
        try Data("movie".utf8).write(to: source)
        let message = GuestbookMessage(fileURL: source, duration: 3)
        try FileManager.default.createDirectory(at: store.guestbookDirectory.appendingPathComponent("\(message.id).json"),
                                               withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try store.importGuestbookMessage(message) }
        #expect(try Data(contentsOf: source) == Data("movie".utf8))
        #expect(!FileManager.default.fileExists(atPath: store.guestbookDirectory.appendingPathComponent("\(message.id).mov").path))
        #expect(store.guestbookMessages().isEmpty)
        #expect(store.contentRevision == 0)
        #expect(store.lastError != nil)
    }

    @Test func failedGifSaveReportsItsEvent() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        try Data("blocked".utf8).write(to: store.eventDirectory.appendingPathComponent("Gifs"))
        #expect(throws: (any Error).self) { try store.saveGif(data: Data([1]), style: .stopMotion) }
        #expect(store.lastError?.contains(store.event.id.uuidString) == true)
        #expect(store.contentRevision == 0)
    }
}

struct EventTests {
    @Test func legacyBothOffersEveryKindAndNewPhotoAndGuestbookRoundTrips() throws {
        var event = Event(name: "Jess", sessionKinds: .both)
        var decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(decoded.sessionKinds == .all)
        event.sessionKinds = SessionsOffered(photo: true, gif: false, guestbook: true)
        decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(decoded.sessionKinds == .photoAndGuestbook)
        #expect(!decoded.sessionKinds.offers(.gif))
    }

    @Test func defaults() {
        let event = Event(name: "Jess")
        #expect(event.sessionKinds == .all)
        #expect(event.firstShotCountdown == 5)
        #expect(event.betweenShotsCountdown == 3)
        #expect(event.playbackSound == false)
        #expect(event.guestbookPrompt == "Leave a message for Jess")
    }

    @Test func guestbookPromptFollowsRenamesUntilCustomised() {
        var event = Event(name: "Jess")
        event.name = "Sam"
        #expect(event.guestbookPrompt == "Leave a message for Sam")
        event.guestbookPrompt = "Say hi to Sam!"
        event.name = "Alex"
        #expect(event.guestbookPrompt == "Say hi to Sam!")
        event.guestbookPrompt = ""
        #expect(event.guestbookPrompt == "Leave a message for Alex")
    }

    @Test func decodingToleratesMissingKeys() throws {
        let json = #"{"name": "Old event", "copiesPerSession": 3}"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event.name == "Old event")
        #expect(event.copiesPerSession == 3)
        #expect(event.layoutPreset == .heroAndTwo)
        #expect(event.firstShotCountdown == 5)
    }

    @Test func layoutPresets() {
        #expect(LayoutPreset.heroAndTwo.canvasSize == CGSize(width: 1800, height: 1200))
        #expect(LayoutPreset.stripOfThree.canvasSize == CGSize(width: 1200, height: 1800))
        #expect(LayoutPreset.classicFourUp.slotCount == 4)
    }
}

@MainActor
struct EventSetupStoreTests {
    private func makeStore() -> EventStore {
        EventStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("EventSetupTests-\(UUID().uuidString)"),
                   defaults: UserDefaults(suiteName: "EventSetupTests-\(UUID().uuidString)")!)
    }

    private func png(_ size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }.pngData()!
    }

    @Test func overlayOfTheLayoutsSizeIsAccepted() throws {
        let store = makeStore()
        try store.importOverlay(pngData: png(LayoutPreset.heroAndTwo.canvasSize))
        #expect(store.event.overlayFileName == "overlay.png")
        #expect(store.overlayPixelSize == LayoutPreset.heroAndTwo.canvasSize)
    }

    @Test func overlayOfTheWrongSizeIsRejectedAndNotSaved() {
        let store = makeStore()
        #expect(throws: OverlayTemplate.ValidationError.self) {
            try store.importOverlay(pngData: png(CGSize(width: 1200, height: 1800)))
        }
        #expect(store.event.overlayFileName == nil)
        #expect(store.overlayURL == nil)
    }

    @Test func nonPNGAndNonImageDataIsRejected() throws {
        let jpeg = UIGraphicsImageRenderer(size: LayoutPreset.heroAndTwo.canvasSize,
                                           format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .jpegData(withCompressionQuality: 0.5) { _ in }
        #expect(throws: OverlayTemplate.ValidationError.notPNG) {
            try OverlayTemplate.validate(pngData: jpeg, for: .heroAndTwo)
        }
        #expect(throws: OverlayTemplate.ValidationError.notAnImage) {
            try OverlayTemplate.validate(pngData: Data([1, 2, 3]), for: .heroAndTwo)
        }
    }

    @Test func templateFromTheAppValidatesForEveryLayout() throws {
        for preset in LayoutPreset.allCases {
            try OverlayTemplate.validate(pngData: OverlayTemplate.png(for: preset, eventName: "Jess"), for: preset)
        }
    }

    @Test func changingToALayoutOfAnotherSizeRemovesTheOverlay() throws {
        let store = makeStore()
        try store.importOverlay(pngData: png(LayoutPreset.heroAndTwo.canvasSize))
        #expect(store.changeLayout(to: .classicFourUp) == false)   // same canvas, overlay kept
        #expect(store.event.overlayFileName == "overlay.png")
        #expect(store.changeLayout(to: .stripOfThree) == true)
        #expect(store.event.overlayFileName == nil)
        #expect(store.event.layoutPreset == .stripOfThree)
    }

    @Test func summaryCountsAndExportExcludesTestSessions() throws {
        let store = makeStore()
        _ = try store.saveComposite(jpegData: Data(repeating: 1, count: 2000), preset: .heroAndTwo)
        _ = try store.saveComposite(jpegData: Data(repeating: 1, count: 2000), preset: .heroAndTwo)
        _ = try store.saveComposite(jpegData: Data(repeating: 1, count: 2000), preset: .heroAndTwo, isTest: true)
        let summary = store.summary(forEvent: store.event.id)
        #expect(summary.compositeCount == 2)
        #expect(summary.guestbookMessageCount == 0)
        #expect(summary.bytesOnDisk > 0)

        let zip = try store.exportArchive(forEvent: store.event.id)
        #expect(zip.pathExtension == "zip")
        let bytes = try Data(contentsOf: zip)
        #expect(bytes.prefix(2) == Data([0x50, 0x4B]))
        #expect(bytes.range(of: Data("TestSessions".utf8)) == nil)
        #expect(bytes.range(of: Data("event.json".utf8)) != nil)
    }

    @Test func exportLeavesOutTheLogoLabsBackdrops() throws {
        let store = makeStore()
        _ = try store.saveComposite(jpegData: Data(repeating: 1, count: 2000), preset: .heroAndTwo)
        try FileManager.default.createDirectory(at: store.logoBackdropsDirectory, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 100).write(to: store.logoBackdropsDirectory.appendingPathComponent("venue-abc.jpg"))
        let bytes = try Data(contentsOf: try store.exportArchive(forEvent: store.event.id))
        #expect(bytes.range(of: Data(EventStore.logoBackdropsFolder.utf8)) == nil)
        #expect(bytes.range(of: Data("event.json".utf8)) != nil)
    }
}
