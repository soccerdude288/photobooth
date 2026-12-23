import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

@MainActor
struct EventDuplicateTests {
    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("EventDuplicateTests-\(UUID().uuidString)")
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "EventDuplicateTests-\(UUID().uuidString)")!
    }

    private func png(_ size: CGSize, color: UIColor = .red) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }.pngData()!
    }

    @Test func duplicatesEverySettingAndResetsIdentityAndCycleRound() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = makeDefaults()
        let store = EventStore(rootURL: root, defaults: defaults)

        var configured = store.event
        configured.name = "Jess's 30th"
        configured.primarySession = .strip
        configured.extraSessions = [.collage, .boomerang, .nonstop]
        configured.layoutID = LayoutPreset.classicFourUp.rawValue
        configured.singleLayoutID = BuiltInLayouts.defaultSingleID
        configured.stripLayoutID = BuiltInLayouts.defaultStripID
        configured.copiesPerSession = 3
        configured.allowRetake = false
        configured.reviewSeconds = 45
        configured.printingEnabled = true
        configured.printsOnRequest = true
        configured.firstShotCountdown = 4
        configured.betweenShotsCountdown = 2
        configured.countdownSounds = false
        configured.nonstopReviewSeconds = 5
        configured.nonstopCheckInEvery = 20
        configured.poseHints = true
        configured.customGuestbookPrompt = "Say cheers to Jess!"
        configured.playbackSound = true
        configured.saveToPhotos = false
        configured.keepOriginals = true
        configured.originalsSize = .full
        configured.themeID = .weddingEditorial
        configured.customAccent = "#123456"
        configured.customLogoText = "J30"
        configured.cameraProfile = CameraProfile(iso: 400, shutterSpeed: "1/200", aperture: 2.8,
                                                 whiteBalance: .flash, focusMode: .afContinuous)
        configured.reapplyCameraProfileOnReconnect = false
        configured.showRecentOnStart = false
        configured.showcaseWhenIdle = false
        configured.guestLayoutSwitch = true
        configured.guestLayoutExcludedIDs = [LayoutPreset.stripOfThree.rawValue]
        configured.jumpScare = .oneIn4
        configured.layoutCycleIDs = [LayoutPreset.heroAndTwo.rawValue, LayoutPreset.classicFourUp.rawValue]
        configured.layoutCycleRound = ShuffledRound(order: [LayoutPreset.classicFourUp.rawValue, LayoutPreset.heroAndTwo.rawValue],
                                                    position: 1, last: LayoutPreset.classicFourUp.rawValue)
        configured.smartCrop = false
        configured.logoVariants = LogoVariants(defaultTreatment: LogoTreatment(colour: .ivory),
                                               overrides: [.corner: LogoTreatment(colour: .white, backing: .plate(.dark))])
        configured.oneStripBlackAndWhite = true
        configured.qrCodeOnReview = true
        configured.showBrandWatermark = true
        store.event = configured

        let source = store.event
        let copy = try store.duplicateEvent(id: source.id, named: "Sam's 40th")

        #expect(copy.id != source.id)
        #expect(copy.name == "Sam's 40th")
        #expect(copy.createdAt >= source.createdAt)
        #expect(store.event == copy)

        // Compare every setup field by normalizing only the fields that intentionally differ.
        var expected = source
        expected.id = copy.id
        expected.name = copy.name
        expected.createdAt = copy.createdAt
        expected.layoutCycleRound = ShuffledRound()
        #expect(copy == expected)
        #expect(copy.layoutCycleRound == ShuffledRound())

        // Persists across relaunch and leaves the source Event intact.
        let reopened = EventStore(rootURL: root, defaults: defaults)
        #expect(reopened.event == copy)
        #expect(Set(reopened.allEvents().map(\.id)) == [source.id, copy.id])
        #expect(reopened.allEvents().first { $0.id == source.id } == source)
    }

    @Test func copiesSetupAssetsAndExcludesGalleryAndRuntimeData() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        let source = store.event

        // Setup assets: Overlay, host logo + cached variant, Logo lab backdrop, Party Reel soundtrack.
        let overlayData = png(store.collageLayout.canvasSize, color: .blue)
        try store.importOverlay(pngData: overlayData)
        let logoData = png(CGSize(width: 80, height: 80), color: .green)
        try store.setLogo(pngData: logoData)
        store.event.logoVariants = LogoVariants(defaultTreatment: LogoTreatment(colour: .white))
        _ = store.logoImage(for: .corner) // creates cached logo-<key>.png
        try store.writeKeptLogoBackdrop(Data([0xFF, 0xD8, 0x01]), digest: "abc123", kind: .venueTestShot)

        let sourceDir = store.directory(forEvent: source.id)
        let song = ReelSong(id: UUID(), title: "Party Track", fileName: "track.m4a", duration: 90)
        let musicDir = sourceDir.appendingPathComponent("Reel/Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try Data("audio-bytes".utf8).write(to: musicDir.appendingPathComponent(song.fileName))
        let excludedGalleryID = UUID()
        ReelSettingsStore(eventDirectory: sourceDir).save(ReelSettings(excluded: [excludedGalleryID], songs: [song]))

        // Gallery & runtime data that must NOT be copied.
        let composite = try store.saveComposite(jpegData: Data([0xFF, 0xD8, 0xAA]), preset: .heroAndTwo)
        let retakenBytes = Data([0xFF, 0xD8, 0xBB])
        let retaken = try store.saveComposite(jpegData: retakenBytes, preset: .heroAndTwo)
        _ = try store.markRetaken(retaken, jpeg: retakenBytes)
        _ = try store.saveComposite(jpegData: Data([0xFF, 0xD8, 0xCC]), preset: .heroAndTwo, isTest: true)
        _ = try store.saveGif(data: Data("GIF89a".utf8), style: .boomerang)
        let tempMovie = root.appendingPathComponent("msg.mov")
        try Data("movie-bytes".utf8).write(to: tempMovie)
        _ = try store.importGuestbookMessage(GuestbookMessage(fileURL: tempMovie, duration: 5))
        _ = await store.saveOriginals([Shot(imageData: Data([0xFF, 0xD8, 0x01]), takenAt: Date())], for: composite)
        try store.addShareRecord(ShareRecord(email: "guest@example.com", fileName: composite.fileURL.lastPathComponent,
                                             kind: .photo, eventID: source.id))
        store.eventLog.append(EventLogEntry(at: Date(), kind: .sessionStart, session: "collage"))
        #expect(store.lastTestSession != nil)

        // Duplicate!
        let copy = try store.duplicateEvent(id: source.id, named: "Clean Copy")
        let copyDir = store.directory(forEvent: copy.id)

        // Setup assets copied.
        #expect(copy.overlayFileName == "overlay.png")
        let copiedOverlayURL = try #require(store.overlayURL)
        #expect(try Data(contentsOf: copiedOverlayURL) == overlayData)
        let copiedLogoURL = try #require(store.logoURL)
        #expect(try Data(contentsOf: copiedLogoURL) == logoData)
        let copyFiles = try FileManager.default.contentsOfDirectory(atPath: copyDir.path)
        #expect(copyFiles.filter { $0.hasPrefix("logo-") && $0.hasSuffix(".png") && $0 != EventStore.logoOriginalFileName }.count >= 1)
        #expect(store.keptLogoBackdropFiles().map(\.digest) == ["abc123"])

        let copiedReel = ReelSettingsStore(eventDirectory: copyDir).load()
        #expect(copiedReel.songs == [song])
        #expect(copiedReel.excluded.isEmpty)
        #expect(try Data(contentsOf: ReelSettingsStore(eventDirectory: copyDir).url(for: song)) == Data("audio-bytes".utf8))

        // Gallery & runtime files/folders were never copied into the duplicate folder.
        for excluded in ["Composites", "Gifs", "Guestbook", "Originals", "TestSessions",
                         EventStore.shareRecordsFileName, EventLog.fileName] {
            #expect(!FileManager.default.fileExists(atPath: copyDir.appendingPathComponent(excluded).path),
                    "\(excluded) should not be copied")
        }
        #expect(store.composites(includingTests: true, includingRetaken: true).isEmpty)
        #expect(store.gifs(includingTests: true).isEmpty)
        #expect(store.guestbookMessages(includingTests: true).isEmpty)
        #expect(store.originalsSize(forEvent: copy.id) == 0)
        #expect(store.shareRecords(forEvent: copy.id).isEmpty)
        #expect(store.eventLog.entries().isEmpty)
        #expect(store.lastTestSession == nil)
        let summary = store.summary(forEvent: copy.id)
        #expect(summary.compositeCount == 0)
        #expect(summary.guestbookMessageCount == 0)

        // Removing assets from the copy never alters the source Event.
        store.removeOverlay()
        store.removeLogo()
        store.switchToEvent(id: source.id)
        #expect(store.overlayURL != nil)
        #expect(store.logoURL != nil)
        #expect(store.composites(includingTests: true, includingRetaken: true).count == 3)
        #expect(store.gifs().count == 1)
        #expect(store.guestbookMessages().count == 1)
        #expect(store.originalsSize(forEvent: source.id) > 0)
        #expect(store.shareRecords(forEvent: source.id).count == 1)
        #expect(store.eventLog.entries().count == 1)
    }

    @Test func duplicatesAPastNonCurrentEvent() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        store.event.name = "Past Gala"
        store.event.themeID = .blackTie
        store.event.copiesPerSession = 4
        try store.importOverlay(pngData: png(store.collageLayout.canvasSize))
        _ = try store.saveComposite(jpegData: Data([0xFF, 0xD8]), preset: .heroAndTwo)
        let pastID = store.event.id

        store.startNewEvent(named: "Other Party")
        store.event.themeID = .neonParty

        let copy = try store.duplicateEvent(id: pastID, named: "Next Gala")
        #expect(store.event.id == copy.id)
        #expect(copy.themeID == .blackTie)
        #expect(copy.copiesPerSession == 4)
        #expect(store.overlayURL != nil)
        #expect(store.composites().isEmpty)
        #expect(store.allEvents().count == 3)
    }

    @Test func migratesLegacyLogoFileWithoutMutatingSource() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        let sourceID = store.event.id
        let sourceDir = store.directory(forEvent: sourceID)
        let logoBytes = png(CGSize(width: 40, height: 40), color: .purple)
        try logoBytes.write(to: sourceDir.appendingPathComponent(EventStore.legacyLogoFileName))

        let copy = try store.duplicateEvent(id: sourceID, named: "Modern Copy")
        let copyDir = store.directory(forEvent: copy.id)
        #expect(FileManager.default.fileExists(atPath: copyDir.appendingPathComponent(EventStore.logoOriginalFileName).path))
        #expect(!FileManager.default.fileExists(atPath: copyDir.appendingPathComponent(EventStore.legacyLogoFileName).path))
        #expect(FileManager.default.fileExists(atPath: sourceDir.appendingPathComponent(EventStore.legacyLogoFileName).path))
    }

    @Test func clearsOverlayReferenceWhenSourceOverlayFileIsMissing() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        store.event.overlayFileName = "overlay.png" // never written to disk

        let copy = try store.duplicateEvent(id: store.event.id, named: "Safe Copy")
        #expect(copy.overlayFileName == nil)
        #expect(store.overlayURL == nil)
    }

    @Test func duplicatesLockedProtectedEventIntoFreshProtectedEvent() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        store.vaultIterations = 1_000

        _ = try await store.startProtectedEvent(named: "VIP Wedding", password: "old-password")
        store.event.themeID = .weddingEditorial
        try store.importOverlay(pngData: png(store.collageLayout.canvasSize))
        try store.setLogo(pngData: png(CGSize(width: 50, height: 50)))
        _ = try store.saveComposite(jpegData: Data([0xFF, 0xD8, 0x01]), preset: .heroAndTwo)
        let sourceID = store.event.id
        let sourceVault = try #require(try EventVault.load(fromEventDirectory: store.directory(forEvent: sourceID)))
        #expect(store.vaultState == .locked)

        // Duplicate while source is still locked, with a new password.
        let (copy, recoveryKey) = try await store.duplicateProtectedEvent(id: sourceID, named: "VIP Wedding 2", password: "new-password")
        #expect(copy.isProtected)
        #expect(copy.themeID == .weddingEditorial)
        #expect(store.overlayURL != nil)
        #expect(store.logoURL != nil)
        #expect(store.vaultState == .locked)
        #expect(recoveryKey.count == 29)

        // Fresh key pair: copy has a distinct publicKey, rejects old password, opens with new password & recovery key.
        let copyVault = try #require(try EventVault.load(fromEventDirectory: store.directory(forEvent: copy.id)))
        #expect(copyVault.publicKey != sourceVault.publicKey)
        await #expect(throws: EventVault.VaultError.wrongPassword) {
            try await store.unlock(password: "old-password")
        }
        try await store.unlock(password: "new-password")
        #expect(store.composites(includingTests: true, includingRetaken: true).isEmpty)
        store.lock()
        try await store.unlock(recoveryKey: recoveryKey)
        #expect(store.isUnlockedAtBooth)

        // Source Event is untouched and still opens with the old password.
        store.switchToEvent(id: sourceID)
        try await store.unlock(password: "old-password")
        #expect(store.composites().count == 1)
    }

    @Test func duplicatesProtectedEventAsUnprotectedAndOrdinaryAsProtected() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        store.vaultIterations = 1_000

        // Ordinary -> Protected enforces protection rules.
        store.event.name = "Open Party"
        store.event.saveToPhotos = true
        store.event.showRecentOnStart = true
        store.event.showcaseWhenIdle = true
        store.event.qrCodeOnReview = true
        let ordinaryID = store.event.id

        let (protectedCopy, _) = try await store.duplicateProtectedEvent(id: ordinaryID, named: "Private Party", password: "secret-password")
        #expect(protectedCopy.isProtected)
        #expect(!protectedCopy.saveToPhotos)
        #expect(!protectedCopy.showRecentOnStart)
        #expect(!protectedCopy.showcaseWhenIdle)
        #expect(!protectedCopy.qrCodeOnReview)
        #expect(FileManager.default.fileExists(atPath: store.directory(forEvent: protectedCopy.id).appendingPathComponent(EventVault.fileName).path))

        // Protected -> Ordinary drops vault and leaves it unprotected.
        let unprotectedCopy = try store.duplicateEvent(id: protectedCopy.id, named: "Public Again")
        #expect(!unprotectedCopy.isProtected)
        #expect(store.vaultState == .unprotected)
        #expect(!FileManager.default.fileExists(atPath: store.directory(forEvent: unprotectedCopy.id).appendingPathComponent(EventVault.fileName).path))
    }

    @Test func refusesUnknownOrPendingDeletionEvents() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EventStore(rootURL: root, defaults: makeDefaults())
        let firstID = store.event.id
        let current = store.startNewEvent(named: "Current")

        #expect(throws: EventStore.DuplicateEventError.eventNotFound) {
            try store.duplicateEvent(id: UUID(), named: "Ghost")
        }
        #expect(store.event.id == current.id)

        let journal = DeletionJournal(rootURL: root)
        let entry = DeletionJournal.Entry(itemID: DeletionJournal.eventEntryID(firstID), eventID: firstID,
                                          noun: "Event", steps: [.init(action: .event(.folder))])
        try journal.save(entry)
        #expect(throws: EventStore.DuplicateEventError.eventPendingDeletion) {
            try store.duplicateEvent(id: firstID, named: "Deleting")
        }
        #expect(store.event.id == current.id)
    }
}
