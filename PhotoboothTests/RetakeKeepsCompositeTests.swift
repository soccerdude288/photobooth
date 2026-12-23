import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Retake keeps the rejected Composite as a Retaken Composite: flagged,
/// never printed, kept out of the export, the Party Reel, guest screens and the Remote, and deleted
/// everywhere through the journal like any Composite.
@Suite(.serialized)
@MainActor
struct RetakeKeepsCompositeTests {
    /// A Collage to Review with one-second countdowns.
    private func harness(_ configure: @escaping (inout Event) -> Void = { _ in }) -> FlowHarness {
        FlowHarness { $0.firstShotCountdown = 1; $0.betweenShotsCountdown = 1; configure(&$0) }
    }

    private func toReview(_ h: FlowHarness) async {
        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
    }

    /// Runs a Session with one Retake to its end: (the retaken Composite, the accepted one).
    private func retakeOnce(_ h: FlowHarness) async throws -> (retaken: Composite, accepted: Composite) {
        await toReview(h)
        let rejected = try #require(h.flow.currentComposite)
        h.flow.retake()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let accepted = try #require(h.flow.currentComposite)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.flow.photosIndexWork?.value
        let kept = try #require(h.store.composites(includingRetaken: true).first { $0.id == rejected.id })
        return (kept, accepted)
    }

    // MARK: Keeping it

    @Test func aRetakeKeepsTheFirstCompositeFlaggedAndSavesTheSecondUnflagged() async throws {
        let h = harness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let (retaken, accepted) = try await retakeOnce(h)

        #expect(retaken.retaken)
        #expect(!accepted.retaken)
        #expect(FileManager.default.fileExists(atPath: retaken.fileURL.path))
        #expect(UIImage(contentsOfFile: retaken.fileURL.path) != nil)
        // Hidden by default; the Gallery's filter asks for it.
        #expect(h.store.composites().map(\.id) == [accepted.id])
        #expect(h.store.composites(includingRetaken: true).map(\.id) == [retaken.id, accepted.id])
        // A relaunch reads the flag back from its metadata.
        let reopened = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "Retake-\(UUID())")!)
        #expect(reopened.composites(includingRetaken: true).first { $0.id == retaken.id }?.retaken == true)
        #expect(reopened.composites().map(\.id) == [accepted.id])
        // Only the accepted take prints and goes to Photos.
        #expect(h.queue.items.map(\.composite.id) == [accepted.id])
        await h.clock.advance(by: .seconds(1))
        #expect(h.saved.all == ["photo"])
        #expect(await h.clock.advance(until: { h.printer.printedCompositeIDs.count == 1 }, limit: .seconds(60)))
        #expect(h.printer.printedCompositeIDs == [accepted.id])
        #expect(h.store.eventLog.entries().contains { $0.kind == .retake })
    }

    @Test func oldCompositeMetadataDecodesUnflagged() throws {
        let json = #"{"id":"\#(UUID().uuidString)","createdAt":0,"layoutID":"x","layoutName":"X","fileURL":"file:///a.jpg","isTest":false}"#
        let composite = try JSONDecoder().decode(Composite.self, from: Data(json.utf8))
        #expect(!composite.retaken)
        var flagged = composite
        flagged.retaken = true
        #expect(try JSONDecoder().decode(Composite.self, from: JSONEncoder().encode(flagged)).retaken)
    }

    @Test func aRetakeUnlinksTheRejectedCompositeFromThePhotosIndex() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let (retaken, accepted) = try await retakeOnce(h)
        #expect(h.photosIndex.shotDigests(forComposite: retaken.id).isEmpty)
        #expect(h.photosIndex.shotDigests(forComposite: accepted.id).count == h.flow.shotCount)
        #expect(h.photosIndex.persistenceError == nil)
    }

    @Test func aLayoutSwitchStillReplacesAndARetakeAfterItKeepsTheSwitchedOne() async throws {
        let h = harness { $0.guestLayoutSwitch = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let original = try #require(h.flow.currentComposite)
        let alt = try #require(h.flow.layoutChoices.dropFirst().first)
        h.flow.switchLayout(to: alt)
        await h.clock.settle()
        let switched = try #require(h.flow.currentComposite)
        // The switch replaces: the first version is gone, not flagged.
        #expect(switched.id != original.id)
        #expect(!FileManager.default.fileExists(atPath: original.fileURL.path))
        #expect(h.store.composites(includingRetaken: true).map(\.id) == [switched.id])

        h.flow.retake()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let accepted = try #require(h.flow.currentComposite)
        h.flow.finishReview()
        await h.clock.settle()
        await h.flow.photosIndexWork?.value

        let all = h.store.composites(includingRetaken: true)
        #expect(all.map(\.id) == [switched.id, accepted.id])
        #expect(all.first?.retaken == true)
        #expect(all.first?.layoutID == alt.id)
        #expect(h.store.composites().map(\.id) == [accepted.id])
        // Neither the replaced nor the retaken Composite is left linked in the Photos-index.
        #expect(h.photosIndex.shotDigests(forComposite: original.id).isEmpty)
        #expect(h.photosIndex.shotDigests(forComposite: switched.id).isEmpty)
        #expect(!h.photosIndex.shotDigests(forComposite: accepted.id).isEmpty)
    }

    @Test func aTestSessionRetakeStillDeletes() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto(isTest: true)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let rejected = try #require(h.flow.currentComposite)
        h.flow.retake()
        await h.clock.settle()
        #expect(!FileManager.default.fileExists(atPath: rejected.fileURL.path))
        #expect(h.store.composites(includingTests: true, includingRetaken: true).isEmpty)
    }

    @Test func aRetakeStillDropsTheRejectedTakesEmailRequests() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await toReview(h)
        let composite = try #require(h.flow.currentComposite)
        try h.store.addShareRecord(ShareRecord(email: "a@b.co", fileName: composite.fileURL.lastPathComponent,
                                               kind: .photo, eventID: h.store.event.id))
        h.flow.retake()
        await h.clock.settle()
        #expect(h.store.shareRecords(forEvent: h.store.event.id).isEmpty)
        #expect(h.store.composites(includingRetaken: true).first?.retaken == true)
    }

    // MARK: canRetake doesn't depend on the printer

    @Test func retakeShowsWithThePrinterOfflineAndWithPrintingOff() async {
        let offline = harness()
        defer { try? FileManager.default.removeItem(at: offline.store.rootURL) }
        offline.printer.status = .offline
        await toReview(offline)
        #expect(offline.flow.canRetake)

        let off = harness { $0.printingEnabled = false }
        defer { try? FileManager.default.removeItem(at: off.store.rootURL) }
        await toReview(off)
        #expect(off.flow.canRetake)
    }

    // MARK: Kept out of the export, the reel, Attract and printing

    @Test func exportReelAndPrintingSkipRetakenComposites() async throws {
        let h = harness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let (retaken, accepted) = try await retakeOnce(h)

        // The host export: its files aren't copied and it isn't a Session in the manifest.
        let staging = TestPaths.privateTemporary.appendingPathComponent("RetakeExport-\(UUID())")
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = try h.store.stageExport(forEvent: h.store.event.id, named: "Event", in: staging)
        let names = try FileManager.default.contentsOfDirectory(atPath: staged.appendingPathComponent("Composites").path).sorted()
        #expect(names == ["\(accepted.id.uuidString).jpg", "\(accepted.id.uuidString).json"].sorted())
        let walker = FileManager.default.enumerator(atPath: staged.path)?.allObjects as? [String] ?? []
        #expect(!walker.contains { $0.contains(retaken.id.uuidString) })
        if let manifest = try? String(contentsOf: staged.appendingPathComponent(OriginalsExport.manifestFileName), encoding: .utf8) {
            #expect(!manifest.contains(retaken.id.uuidString))
        }
        // The zip the share sheet sends is made from the same staging.
        let zip = try h.store.exportArchive(forEvent: h.store.event.id)
        defer { try? FileManager.default.removeItem(at: zip) }
        #expect(try Data(contentsOf: zip).range(of: Data(retaken.id.uuidString.utf8)) == nil)

        // The Party Reel reads the folder itself.
        let reel = ReelContent.load(eventDirectory: h.store.eventDirectory)
        #expect(reel.composites.map(\.id) == [accepted.id])

        // Guest screens and the Remote list `composites()`, which leaves it out.
        #expect(!h.store.composites().contains { $0.id == retaken.id })

        // Printing: the Session queued only the accepted take.
        #expect(h.queue.items.map(\.composite.id) == [accepted.id])
    }

    // MARK: Delete everywhere

    /// A store holding one Retaken Composite with an "Email me" request and indexed Photos copies,
    /// for Delete everywhere's journal (as `DeletionJournalTests.PrintFixture`).
    @MainActor
    private final class Fixture {
        let store: EventStore
        let composite: Composite
        let kept: Composite
        let index: PhotoLibraryIndex
        let photos = RetakePhotos()
        let clock = TestClock()
        let queue: PrintQueue
        let key: String
        let snapshot = TestPaths.privateTemporary.appendingPathComponent("Retake-snapshot-\(UUID().uuidString)")
        var root: URL { store.rootURL }

        init() throws {
            let root = TestPaths.privateTemporary.appendingPathComponent("Retake-\(UUID().uuidString)")
            store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "Retake-\(UUID().uuidString)")!, defaultEventName: "Jess")
            let jpeg = PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 4)
            let saved = try store.saveComposite(jpegData: jpeg, layout: BuiltInLayouts.all[0])
            composite = try #require(try store.markRetaken(saved, jpeg: jpeg))
            kept = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 5),
                                           layout: BuiltInLayouts.all[0])
            key = PhotoLibraryIndex.digest(jpeg)
            index = PhotoLibraryIndex(url: root.appendingPathComponent("idx.json"))
            index.record(key: key, assetID: "copy")
            try store.addShareRecord(ShareRecord(email: "a@b.co", fileName: saved.fileURL.lastPathComponent,
                                                kind: .photo, eventID: store.event.id))
            photos.library = ["copy", "accepted-nearby"]
            photos.nearby = ["accepted-nearby"]
            let printer = FakePhotoPrinter(clock: clock)
            printer.status = .offline
            queue = PrintQueue(printer: printer, storageURL: root.appendingPathComponent(PrintQueue.fileName), clock: clock)
        }

        func deleter() -> EverywhereDeleter { EverywhereDeleter(store: store, printQueue: queue, index: index, photos: photos) }

        func inSnapshot(_ url: URL) -> URL {
            StoragePath.relative(url, to: root).map { snapshot.appendingPathComponent($0) } ?? snapshot
        }

        func takeSnapshot() {
            try? FileManager.default.removeItem(at: snapshot)
            try? FileManager.default.copyItem(at: root, to: snapshot)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: snapshot)
        }
    }

    @MainActor
    final class RetakePhotos: PhotosLibraryAccess {
        var library: [String] = []
        var nearby: [String] = []
        func authorize() async -> Bool { true }
        func existing(_ ids: [String]) -> [String] { ids.filter(library.contains) }
        func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { nearby }
        func delete(_ ids: [String]) async throws { library.removeAll(where: ids.contains) }
    }

    @Test func theDeletePlanOffersNoNearbyPhotosForARetakenComposite() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let plan = await f.deleter().plan(for: .composite(f.composite))
        // Its recorded copy (if any) is offered, never the accepted take saved moments later.
        #expect(plan.photos.map(\.id) == ["copy"])
        #expect(!plan.photos.contains { $0.role == .nearby })
        // An ordinary Composite still gets the nearby sweep.
        let ordinary = await f.deleter().plan(for: .composite(f.kept))
        #expect(ordinary.photos.contains { $0.id == "accepted-nearby" && $0.role == .nearby })
    }

    @Test(arguments: DeletionJournalTests.compositeCheckpoints)
    func deleteEverywhereRemovesARetakenCompositeAndARelaunchReplaysForward(checkpoint: DeletionJournal.Checkpoint) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let deleter = f.deleter()
        deleter.afterStep = { if $0 == checkpoint { f.takeSnapshot() } }
        let plan = await deleter.plan(for: .composite(f.composite))
        #expect(plan.emailRequests == 1)
        #expect(try await deleter.delete(plan, photoIDs: ["copy"]) == .deleted)
        #expect(!FileManager.default.fileExists(atPath: f.composite.fileURL.path))
        #expect(f.store.composites(includingRetaken: true).map(\.id) == [f.kept.id])
        #expect(f.photos.library == ["accepted-nearby"])

        // A relaunch from the checkpoint finishes the local steps; nothing comes back.
        let index = PhotoLibraryIndex(url: f.inSnapshot(f.root.appendingPathComponent("idx.json")))
        let report = DeletionJournal(rootURL: f.snapshot).replay(index: index)
        #expect(report.problems.isEmpty)
        let metadata = f.composite.fileURL.deletingLastPathComponent().appendingPathComponent("\(f.composite.id.uuidString).json")
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(f.composite.fileURL).path))
        #expect(!FileManager.default.fileExists(atPath: f.inSnapshot(metadata).path))
        #expect(FileManager.default.fileExists(atPath: f.inSnapshot(f.kept.fileURL).path))
        #expect(index.assetIDs(forKey: f.key).isEmpty)
        let relaunched = EventStore(rootURL: f.snapshot, defaults: UserDefaults(suiteName: "Retake-\(UUID())")!)
        #expect(relaunched.composites(includingRetaken: true).map(\.id) == [f.kept.id])
        #expect(relaunched.shareRecords(forEvent: f.store.event.id).isEmpty)
        // Replay never runs the Photos step; a copy still selected stays as Photos items left behind.
        let left = DeletionJournal(rootURL: f.snapshot).entries().first?.photosLeftBehind
        #expect(left == nil || left == ["copy"])
    }
}

// MARK: - Protected Events

extension ProtectedEventTests {
    @Test func aRetakenCompositeIsSealedFlaggedAndLeavesNoPlaintext() async throws {
        let (h, _) = try await Self.protectedHarness { $0.firstShotCountdown = 1; $0.betweenShotsCountdown = 1 }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let before = Set(Self.files(in: home).map(\.path))

        h.flow.start(.collage)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let rejected = try #require(h.flow.currentComposite)
        #expect(StoragePath.isWithin(rejected.fileURL, h.store.sessionScratchURL))
        let sealed = try #require(h.store.sealedFileURL(id: rejected.id))
        h.flow.retake()
        await h.clock.settle()
        // Still sealed in the Event; its plaintext copy for Review is gone at once, and not held to print.
        #expect(FileManager.default.fileExists(atPath: sealed.path))
        #expect(!FileManager.default.fileExists(atPath: rejected.fileURL.path))
        #expect(SealedMediaCache.shared.data(for: sealed) == nil)

        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let accepted = try #require(h.flow.currentComposite)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        #expect(h.queue.items.map(\.composite.id) == [accepted.id])
        #expect(Self.files(in: h.store.eventDirectory.appendingPathComponent("Composites")).allSatisfy { $0.pathExtension == "sealed" })

        // Unlocked, the flag is read from the sealed header: hidden by default, under the filter, not exported.
        try await h.store.unlock(password: Self.password)
        #expect(h.store.composites().map(\.id) == [accepted.id])
        let all = h.store.composites(includingRetaken: true)
        #expect(all.map(\.id) == [rejected.id, accepted.id])
        #expect(all.first?.retaken == true)
        #expect(UIImage(contentsOfFile: try #require(all.first).fileURL.path) != nil)
        let reel = ReelContent.load(eventDirectory: try #require(h.store.reelContentDirectory(forEvent: h.store.event)))
        #expect(reel.composites.map(\.id) == [accepted.id])
        let zip = try await h.store.exportProtectedArchive(password: "zip-password")
        let names = String(decoding: try Data(contentsOf: zip), as: UTF8.self)
        #expect(names.contains("\(accepted.id.uuidString).jpg"))
        #expect(!names.contains(rejected.id.uuidString))

        // Delete everywhere removes the sealed item and its unlocked copy.
        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex,
                                        photos: RetakeKeepsCompositeTests.RetakePhotos())
        let retaken = try #require(all.first)
        try await deleter.delete(await deleter.plan(for: .composite(retaken)), photoIDs: [])
        #expect(!FileManager.default.fileExists(atPath: sealed.path))
        #expect(h.store.composites(includingRetaken: true).map(\.id) == [accepted.id])

        h.store.lock()
        _ = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "Sweep-\(UUID())")!)
        let new = Set(Self.files(in: home).map(\.path)).subtracting(before)
        let leaks = Self.plainMedia(in: [h.store.rootURL], allowing: { _ in false })
            + Self.plainMedia(in: [home], allowing: { url in !new.contains(url.path) || StoragePath.isWithin(url, h.store.rootURL) })
        #expect(leaks.isEmpty, "Plain media left behind: \(leaks)")
    }
}
