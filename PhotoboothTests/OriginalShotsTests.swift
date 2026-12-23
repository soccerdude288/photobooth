import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import PhotoboothPOC

/// Keep original Shots. Serialized: Protected Events
/// share `SealedMediaCache.shared`.
@Suite(.serialized)
@MainActor
struct OriginalShotsTests {
    /// A camera-like JPEG of `size` pixels with an EXIF orientation tag.
    static func jpeg(width: Int, height: Int, orientation: Int = 1) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width / 3, height: height / 3))
        }
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "FE 28-70mm"],
        ]
        CGImageDestinationAddImage(destination, try #require(image.cgImage), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func properties(of data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    static func longEdge(of data: Data) throws -> Int {
        let properties = try properties(of: data)
        return max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    // MARK: - Sizes

    @Test func eachSizeProducesTheRightLongEdgeAndKeepsOrientation() throws {
        let camera = try Self.jpeg(width: 4000, height: 2600, orientation: 6)
        #expect(try OriginalsSize.full.encode(camera) == camera)
        let large = try OriginalsSize.large.encode(camera)
        let print = try OriginalsSize.print.encode(camera)
        #expect(try Self.longEdge(of: large) == 3000)
        #expect(try Self.longEdge(of: print) == 1800)
        for reduced in [large, print] {
            let properties = try Self.properties(of: reduced)
            // Not rotated: the pixels stay landscape and the tag still turns them.
            #expect(properties[kCGImagePropertyOrientation] as? Int == 6)
            #expect((properties[kCGImagePropertyPixelWidth] as? Int ?? 0) > (properties[kCGImagePropertyPixelHeight] as? Int ?? 0))
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect(exif?[kCGImagePropertyExifLensModel] as? String == "FE 28-70mm")
        }
    }

    @Test func aPhotoAlreadyWithinTheSizeIsKeptAsItIs() throws {
        let small = try Self.jpeg(width: 1600, height: 1000)
        #expect(try OriginalsSize.print.encode(small) == small)
        #expect(try OriginalsSize.large.encode(small) == small)
    }

    // MARK: - The Event setting

    @Test func newAndOldEventsKeepOriginalsAtLarge() throws {
        #expect(Event(name: "New").keepOriginals)
        #expect(Event(name: "New").originalsSize == .large)
        let old = Data(#"{"name":"Before originals","saveToPhotos":true}"#.utf8)
        let decoded = try JSONDecoder().decode(Event.self, from: old)
        #expect(decoded.keepOriginals)
        #expect(decoded.originalsSize == .large)
        let unknown = Data(#"{"name":"Later build","originalsSize":"huge"}"#.utf8)
        #expect(try JSONDecoder().decode(Event.self, from: unknown).originalsSize == .large)
    }

    @Test func theSettingRoundTrips() throws {
        var event = Event(name: "Round trip")
        event.keepOriginals = false
        event.originalsSize = .print
        let decoded = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(event))
        #expect(!decoded.keepOriginals)
        #expect(decoded.originalsSize == .print)
        #expect(decoded == event)
    }

    // MARK: - Saving from a Session

    static func runPhoto(_ h: FlowHarness, isTest: Bool = false) async -> Composite? {
        h.flow.startPhoto(isTest: isTest)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        let composite = h.flow.currentComposite
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.flow.originalsSave?.value
        return composite
    }

    static func originalsFolder(_ h: FlowHarness) -> URL { h.store.eventDirectory.appendingPathComponent("Originals") }

    @Test func aSessionLeavesOneOriginalShotPerShotLinkedToItsComposite() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await Self.runPhoto(h))
        let shots = h.flow.shots
        #expect(shots.count == 3)
        let originals = h.store.originals(for: composite)
        #expect(originals.count == shots.count)
        #expect(originals.map(\.position) == [1, 2, 3])
        #expect(originals.allSatisfy { $0.compositeID == composite.id && $0.size == .large })
        #expect(originals.map(\.takenAt) == shots.map(\.takenAt))
        // The fake camera's Shots are smaller than Large, so they are kept byte for byte.
        for (original, shot) in zip(originals, shots) {
            #expect(try Data(contentsOf: original.fileURL) == shot.imageData)
            #expect(original.fileURL.deletingLastPathComponent().lastPathComponent == composite.id.uuidString)
        }
        #expect(h.store.originalsSize(forEvent: h.store.event.id) > 0)
        #expect(h.store.lastError == nil)
    }

    @Test func theCardFilenameAndSizeAreKeptInTheMetadata() async throws {
        let store = EventStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("Originals-\(UUID())"),
                               defaults: UserDefaults(suiteName: "Originals-\(UUID())")!)
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        store.event.originalsSize = .print
        let composite = try store.saveComposite(jpegData: Self.jpeg(width: 600, height: 400), layout: BuiltInLayouts.polaroid)
        let taken = Date(timeIntervalSince1970: 1_800_000_000)
        let shot = Shot(imageData: try Self.jpeg(width: 6000, height: 4000), takenAt: taken, cardFilename: "DSC02860.JPG")
        let saved = await store.saveOriginals([shot], for: composite)
        #expect(saved.count == 1)
        let loaded = try #require(store.originals(for: composite).first)
        #expect(loaded == saved[0])
        #expect(loaded.cardFilename == "DSC02860.JPG")
        #expect(loaded.takenAt == taken)
        #expect(loaded.size == .print)
        #expect(try Self.longEdge(of: Data(contentsOf: loaded.fileURL)) == 1800)
    }

    @Test func aTestSessionSavesNone() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await Self.runPhoto(h, isTest: true))
        #expect(composite.isTest)
        #expect(h.store.originals(for: composite).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: Self.originalsFolder(h).path))
        // Nor does saving directly.
        #expect(await h.store.saveOriginals(h.flow.shots, for: composite).isEmpty)
    }

    @Test func aRetakeKeepsOnlyTheAcceptedShots() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto(style: .single)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        let rejected = try #require(h.flow.currentComposite)
        h.flow.retake()
        await h.clock.settle()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(30)))
        let accepted = try #require(h.flow.currentComposite)
        #expect(accepted.id != rejected.id)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.flow.originalsSave?.value
        #expect(h.store.originals(for: rejected).isEmpty)
        #expect(h.store.originals(for: accepted).count == 1)
        let folders = try FileManager.default.contentsOfDirectory(atPath: Self.originalsFolder(h).path)
        #expect(folders == [accepted.id.uuidString])
    }

    @Test func aCancelledSessionSavesNone() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto()
        #expect(await h.clock.advance(until: { h.flow.screen == .makingPrint }, limit: .seconds(60)))
        h.flow.cancelByRemote()
        await h.clock.settle()
        #expect(h.flow.originalsSave == nil)
        #expect(!FileManager.default.fileExists(atPath: Self.originalsFolder(h).path))
    }

    @Test func turnedOffSavesNone() async throws {
        let h = FlowHarness { $0.keepOriginals = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        _ = await Self.runPhoto(h)
        #expect(h.flow.originalsSave == nil)
        #expect(!FileManager.default.fileExists(atPath: Self.originalsFolder(h).path))
    }

    // MARK: - Photos

    @Test func withSaveToPhotosOnEachOriginalShotGoesToPhotosAtTheKeptSizeLinkedToItsComposite() async throws {
        let h = FlowHarness {
            $0.saveToPhotos = true
            $0.originalsSize = .print
        }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        // Larger than Print, so the kept bytes differ from the camera's.
        h.camera.shotSize = CGSize(width: 3000, height: 2000)
        let composite = try #require(await Self.runPhoto(h))
        let kept = try h.store.originals(for: composite).map { try Data(contentsOf: $0.fileURL) }
        #expect(kept.count == 3)
        #expect(h.savedOriginals.all == kept)
        #expect(try h.savedOriginals.all.allSatisfy { try Self.longEdge(of: $0) == 1800 })
        let linked = h.photosIndex.shotDigests(forComposite: composite.id)
        #expect(kept.map(PhotoLibraryIndex.digest).allSatisfy(linked.contains))
        #expect(!h.flow.shots.map(\.imageData).contains(where: kept.contains))
        #expect(h.store.lastError == nil)
    }

    @Test func withSaveToPhotosOffOriginalShotsStayOnTheDevice() async throws {
        let h = FlowHarness {
            $0.saveToPhotos = false
            $0.originalsSize = .print
        }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.camera.shotSize = CGSize(width: 3000, height: 2000)
        let composite = try #require(await Self.runPhoto(h))
        let kept = try h.store.originals(for: composite).map { try Data(contentsOf: $0.fileURL) }
        #expect(kept.count == 3)
        #expect(h.savedOriginals.all.isEmpty)
        let linked = h.photosIndex.shotDigests(forComposite: composite.id)
        #expect(!kept.map(PhotoLibraryIndex.digest).contains(where: linked.contains))
    }

    @Test func aTestSessionsShotsNeverGoToPhotos() async throws {
        let h = FlowHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        _ = try #require(await Self.runPhoto(h, isTest: true))
        #expect(h.savedOriginals.all.isEmpty)
    }

    @Test func aProtectedEventsOriginalShotsNeverGoToPhotosOrTheIndex() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await Self.runPhoto(h))
        #expect(ProtectedEventTests.files(in: Self.originalsFolder(h)).count == 3)
        #expect(h.savedOriginals.all.isEmpty)
        #expect(h.photosIndex.shotDigests(forComposite: composite.id).isEmpty)
    }

    @Test func aPhotosFailureIsReportedAndKeepsTheOriginalShots() async throws {
        let h = FlowHarness(saveOriginal: { _ in throw CocoaError(.fileWriteNoPermission) }) { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await Self.runPhoto(h))
        #expect(h.store.originals(for: composite).count == 3)
        #expect(h.store.lastError != nil)
        #expect(h.queue.items.map(\.composite.id) == [composite.id])
    }

    // MARK: - Protected Events

    @Test func aProtectedEventsOriginalShotsAreSealed() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await Self.runPhoto(h))
        let files = ProtectedEventTests.files(in: Self.originalsFolder(h))
        #expect(files.count == 3)
        #expect(files.allSatisfy { $0.pathExtension == SealedFile.fileExtension })
        #expect(ProtectedEventTests.plainMedia(in: [Self.originalsFolder(h)], allowing: { _ in false }).isEmpty)
        // Locked: nothing to read.
        #expect(h.store.originals(for: composite).isEmpty)

        try await h.store.unlock(password: ProtectedEventTests.password)
        // An unlock doesn't decrypt Original Shots in bulk; asking for a Composite's does.
        #expect(ProtectedEventTests.files(in: h.store.unlockedCacheURL.appendingPathComponent("Originals")).isEmpty)
        let originals = h.store.originals(for: composite)
        #expect(originals.map(\.position) == [1, 2, 3])
        #expect(originals.allSatisfy { $0.fileURL.path.hasPrefix(h.store.unlockedCacheURL.path) })
        #expect(originals.allSatisfy { UIImage(contentsOfFile: $0.fileURL.path) != nil })
        #expect(h.store.originals(for: composite) == originals)
        h.store.lock()
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedRootURL.path))
    }

    @Test func deleteEverywhereRemovesAProtectedEventsSealedOriginalShotsAndTheirUnlockedCopies() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness { $0.printingEnabled = false }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let composite = try #require(await Self.runPhoto(h))
        try await h.store.unlock(password: ProtectedEventTests.password)
        #expect(h.store.originals(for: composite).count == 3)
        let sealed = h.store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: composite.id))
        let opened = h.store.unlockedCacheURL.appendingPathComponent(OriginalShot.folder(for: composite.id))
        #expect(!ProtectedEventTests.files(in: opened).isEmpty)

        let deleter = EverywhereDeleter(store: h.store, printQueue: h.queue, index: h.photosIndex, photos: NoPhotos())
        try await deleter.delete(await deleter.plan(for: .composite(composite)), photoIDs: [])
        #expect(!FileManager.default.fileExists(atPath: sealed.path))
        #expect(!FileManager.default.fileExists(atPath: opened.path))
        #expect(h.store.originals(for: composite).isEmpty)
        #expect(h.store.sealedFileURL(id: composite.id) == nil)
    }

    // MARK: - Recovery

    @Test func aSaveFailureReachesRecoveryAndReimports() async throws {
        let h = FlowHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let blocker = Self.originalsFolder(h)
        try Data("blocked".utf8).write(to: blocker)
        let composite = try #require(await Self.runPhoto(h))
        // The Session itself went through.
        #expect(h.queue.items.map(\.composite.id) == [composite.id])
        #expect(h.store.lastError != nil)

        let records = h.store.recoveryRecords().filter { if case .original = $0.payload { true } else { false } }
        #expect(records.count == 3)
        #expect(records.allSatisfy { $0.canImport && $0.payload?.kind == "Original Shot" })

        try FileManager.default.removeItem(at: blocker)
        for record in records { try h.store.reimportRecovery(record) }
        #expect(h.store.originals(for: composite).map(\.position) == [1, 2, 3])
        let reloaded = h.store.recoveryRecords().filter { if case .original = $0.payload { true } else { false } }
        #expect(reloaded.count == 3 && reloaded.allSatisfy { $0.isImported })
        // Reimporting again is harmless.
        for record in h.store.recoveryRecords() where record.payload?.kind == "Original Shot" { try h.store.reimportRecovery(record) }
    }

    @Test func aProtectedSaveFailureIsRescuedSealedAndReimportsAsItIs() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let blocker = Self.originalsFolder(h)
        try FileManager.default.createDirectory(at: h.store.eventDirectory, withIntermediateDirectories: true)
        try Data("blocked".utf8).write(to: blocker)
        let composite = try #require(await Self.runPhoto(h))

        let rescued = ProtectedEventTests.files(in: h.store.rootURL.appendingPathComponent("Recovery"))
        #expect(rescued.count == 3)
        #expect(rescued.allSatisfy { $0.lastPathComponent.hasSuffix(".Originals_\(composite.id.uuidString).sealed") })
        let records = h.store.recoveryRecords()
        #expect(records.count == 3)
        #expect(records.allSatisfy { $0.sealedFolder == "Originals/\(composite.id.uuidString)" && $0.canImport })

        try FileManager.default.removeItem(at: blocker)
        for record in records { #expect(try h.store.reimportRecovery(record) == nil) }
        #expect(h.store.recoveryRecords().allSatisfy { $0.isImported })
        try await h.store.unlock(password: ProtectedEventTests.password)
        #expect(h.store.originals(for: composite).count == 3)
    }

    // MARK: - Export

    static func exportStore(named name: String) -> EventStore {
        let store = EventStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("Originals-\(UUID())"),
                               defaults: UserDefaults(suiteName: "Originals-\(UUID())")!)
        store.event.name = name
        return store
    }

    static func manifestLines(_ text: String) -> [String] {
        text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
    }

    static func occurrences(of text: String, in data: Data) -> Int {
        var count = 0
        var range = data.startIndex..<data.endIndex
        while let found = data.range(of: Data(text.utf8), in: range) {
            count += 1
            range = found.upperBound..<data.endIndex
        }
        return count
    }

    @Test func theExportHoldsEveryOriginalShotBySessionWithAManifestRow() async throws {
        let store = Self.exportStore(named: "Export \(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let photo = try Self.jpeg(width: 600, height: 400)
        let single = try store.saveComposite(jpegData: photo, layout: BuiltInLayouts.polaroid)
        let singleShots = [Shot(imageData: try Self.jpeg(width: 300, height: 200), cardFilename: "DSC00001.JPG")]
        #expect(await store.saveOriginals(singleShots, for: single).count == 1)
        let collage = try store.saveComposite(jpegData: photo, layout: store.collageLayout)
        let collageShots = [Shot(imageData: try Self.jpeg(width: 310, height: 200), cardFilename: "DSC00002.JPG"),
                            Shot(imageData: try Self.jpeg(width: 320, height: 200), cardFilename: nil),
                            Shot(imageData: try Self.jpeg(width: 330, height: 200), cardFilename: "DSC00004.JPG")]
        #expect(await store.saveOriginals(collageShots, for: collage).count == 3)
        // Deleted: its Original Shots are still on disk until Delete everywhere removes them (04).
        let deleted = try store.saveComposite(jpegData: photo, layout: BuiltInLayouts.polaroid)
        #expect(await store.saveOriginals(singleShots, for: deleted).count == 1)
        store.deleteComposite(deleted)
        // A Test Session keeps none, but even a stray folder for one stays out.
        let test = try store.saveComposite(jpegData: photo, layout: BuiltInLayouts.polaroid, isTest: true)
        let stray = OriginalShot(compositeID: test.id, position: 1, takenAt: Date(), cardFilename: "DSC09999.JPG", size: .large,
                                 fileURL: store.eventDirectory.appendingPathComponent(OriginalShot.folder(for: test.id)).appendingPathComponent("stray.jpg"))
        try EventStore.writeOriginal(stray, data: photo, sealingKey: nil)

        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = try store.stageExport(forEvent: store.event.id, named: "Event", in: staging)
        let singleFolder = OriginalsExport.folderName(for: single)
        let collageFolder = OriginalsExport.folderName(for: collage)
        #expect(singleFolder.hasSuffix(" \(BuiltInLayouts.polaroid.name)"))
        let folders = try FileManager.default.contentsOfDirectory(atPath: staged.appendingPathComponent("Originals").path).sorted()
        #expect(folders == [singleFolder, collageFolder].sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath: staged.appendingPathComponent("Originals/\(collageFolder)").path).sorted()
                == ["1.jpg", "2.jpg", "3.jpg"])
        #expect(try Data(contentsOf: staged.appendingPathComponent("Originals/\(singleFolder)/1.jpg")) == singleShots[0].imageData)
        for (index, shot) in collageShots.enumerated() {
            #expect(try Data(contentsOf: staged.appendingPathComponent("Originals/\(collageFolder)/\(index + 1).jpg")) == shot.imageData)
        }
        let everything = ProtectedEventTests.files(in: staged).map(\.path)
        #expect(!everything.contains { $0.contains(deleted.id.uuidString) || $0.contains(test.id.uuidString) })
        #expect(!everything.contains { $0.contains(single.id.uuidString + "/") || $0.contains(collage.id.uuidString + "/") })

        let manifest = try String(contentsOf: staged.appendingPathComponent(OriginalsExport.manifestFileName), encoding: .utf8)
        let lines = Self.manifestLines(manifest)
        #expect(lines.first == "session time,composite file,position,original shot file,card filename")
        #expect(lines.count == 5)
        let compositeFile = "Composites/\(collage.id.uuidString).jpg"
        #expect(lines.contains { $0.hasSuffix(",Composites/\(single.id.uuidString).jpg,1,Originals/\(singleFolder)/1.jpg,DSC00001.JPG") })
        #expect(lines.contains { $0.hasSuffix(",\(compositeFile),2,Originals/\(collageFolder)/2.jpg,") })
        #expect(lines.contains { $0.hasSuffix(",\(compositeFile),3,Originals/\(collageFolder)/3.jpg,DSC00004.JPG") })
        // Every Composite path the manifest names is in the export.
        #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent(compositeFile).path))
        let readme = try String(contentsOf: staged.appendingPathComponent(OriginalsExport.readmeFileName), encoding: .utf8)
        #expect(readme.contains("full-size versions"))

        // The zip lists its entry names in the clear.
        let zip = try store.exportArchive(forEvent: store.event.id)
        defer { try? FileManager.default.removeItem(at: zip) }
        let bytes = try Data(contentsOf: zip)
        for path in ["Originals/\(singleFolder)/1.jpg", "Originals/\(collageFolder)/3.jpg", "card-files.csv", "README.txt", "emails.csv"] {
            #expect(bytes.range(of: Data(path.utf8)) != nil, "\(path) missing from the zip")
        }
        #expect(bytes.range(of: Data(deleted.id.uuidString.utf8)) == nil)
        #expect(bytes.range(of: Data(test.id.uuidString.utf8)) == nil)
    }

    @Test func sessionFoldersAreSafeAndDistinct() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let a = Composite(createdAt: at, layoutID: "x", layoutName: "Mum: \"best\" 4/6? Mr.", fileURL: URL(fileURLWithPath: "/a.jpg"))
        let b = Composite(createdAt: at, layoutID: "x", layoutName: "Mum: \"best\" 4/6? Mr.", fileURL: URL(fileURLWithPath: "/b.jpg"))
        let name = OriginalsExport.folderName(for: a)
        #expect(!name.contains { "<>:\"/\\|?*".contains($0) })
        #expect(name.hasSuffix(" Mr"))
        let shot = { (c: Composite) in OriginalShot(compositeID: c.id, position: 1, takenAt: at, cardFilename: "DSC,1.JPG", size: .print,
                                                    fileURL: URL(fileURLWithPath: "/\(c.id).jpg")) }
        let export = OriginalsExport([(a, "Composites/a.jpg", [shot(a)]), (b, "Composites/b.jpg", [shot(b)])])
        #expect(export.entries.map(\.path) == ["Originals/\(name)/1.jpg", "Originals/\(name) 2/1.jpg"])
        #expect(export.manifest.contains(",\"DSC,1.JPG\"\r\n"))
        // No Original Shots: the manifest is just its header.
        #expect(Self.manifestLines(OriginalsExport([]).manifest).count == 1)
    }

    @Test func theProtectedExportHoldsTheOriginalShotsEncrypted() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        _ = await Self.runPhoto(h)
        _ = await Self.runPhoto(h)
        _ = await Self.runPhoto(h)
        _ = await Self.runPhoto(h, isTest: true)
        try await h.store.unlock(password: ProtectedEventTests.password)
        let composites = h.store.composites()
        #expect(composites.count == 3)
        h.store.deleteComposite(composites[2])
        let kept = Array(composites.prefix(2))

        let zip = try await h.store.exportProtectedArchive(password: "zip-password")
        let bytes = try Data(contentsOf: zip)
        let prefix = "\(h.store.event.name)/"
        // Two Sessions' three Shots each; every name shows twice (local and central headers).
        #expect(Self.occurrences(of: prefix + "Originals/", in: bytes) == 2 * 6)
        for composite in kept {
            for position in 1...3 {
                let path = prefix + "Originals/\(OriginalsExport.folderName(for: composite))/\(position).jpg"
                #expect(bytes.range(of: Data(path.utf8)) != nil, "\(path) missing from the zip")
            }
        }
        #expect(bytes.range(of: Data((prefix + "card-files.csv").utf8)) != nil)
        #expect(bytes.range(of: Data((prefix + "README.txt").utf8)) != nil)
        #expect(bytes.range(of: Data(composites[2].id.uuidString.utf8)) == nil)
        #expect(bytes.range(of: Data("TestSessions".utf8)) == nil)
        // Encrypted: no plain JPEG and no plain manifest. A 64-byte run of a real Original Shot, since
        // a 3-byte JPEG marker turns up in ciphertext this size about one run in a hundred.
        let plain = try #require(h.store.originals(for: kept[0]).first)
        let sample = try Data(contentsOf: plain.fileURL).prefix(64)
        #expect(sample.count == 64)
        #expect(bytes.range(of: sample) == nil)
        #expect(bytes.range(of: Data("card filename".utf8)) == nil)
        h.store.lock()
        #expect(!FileManager.default.fileExists(atPath: zip.path))
    }

    @Test func aLowSpaceExportIsRefusedBeforeWriting() async throws {
        let name = "Low Space \(UUID().uuidString.prefix(6))"
        let store = Self.exportStore(named: name)
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let composite = try store.saveComposite(jpegData: try Self.jpeg(width: 600, height: 400), layout: BuiltInLayouts.polaroid)
        _ = await store.saveOriginals([Shot(imageData: try Self.jpeg(width: 300, height: 200))], for: composite)
        let needed = store.exportableSize(ofEventDirectory: store.eventDirectory) * 2
        store.availableExportSpace = { needed - 1 }
        #expect(throws: EventExportError.notEnoughSpace(needed: needed, available: needed - 1)) {
            _ = try store.exportArchive(forEvent: store.event.id)
        }
        let message = EventExportError.notEnoughSpace(needed: needed, available: needed - 1).localizedDescription
        #expect(message.hasPrefix("There isn't enough free space."))
        let tmp = FileManager.default.temporaryDirectory
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        #expect(!leftovers.contains { $0.hasPrefix(name) })
        #expect(!leftovers.filter { $0.hasPrefix("export-") }.contains {
            FileManager.default.fileExists(atPath: tmp.appendingPathComponent($0).appendingPathComponent(name).path)
        })
        // With room, the same export goes through.
        store.availableExportSpace = { needed }
        let zip = try store.exportArchive(forEvent: store.event.id)
        try? FileManager.default.removeItem(at: zip)
    }

    @Test func aLowSpaceProtectedExportIsRefusedBeforeDecrypting() async throws {
        let (h, _) = try await ProtectedEventTests.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        _ = await Self.runPhoto(h)
        try await h.store.unlock(password: ProtectedEventTests.password)
        h.store.availableExportSpace = { 1 }
        await #expect(throws: EventExportError.self) {
            _ = try await h.store.exportProtectedArchive(password: "zip-password")
        }
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedRootURL.appendingPathComponent("Export").path))
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedCacheURL.appendingPathComponent("Originals").path))
    }
}

@MainActor
private struct NoPhotos: PhotosLibraryAccess {
    func authorize() async -> Bool { false }
    func existing(_ ids: [String]) -> [String] { [] }
    func ids(createdFrom start: Date, to end: Date, videos: Bool) -> [String] { [] }
    func delete(_ ids: [String]) async throws {}
}
