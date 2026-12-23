import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Serialized: `SealedMediaCache.shared` (the in-memory Composites and the unlocked key) is process-wide.
@Suite(.serialized)
@MainActor
struct ProtectedEventTests {
    static let password = "correct horse"

    /// A FlowHarness whose current Event is a fresh Protected Event (quick PBKDF2).
    static func protectedHarness(configure: (inout Event) -> Void = { _ in }) async throws -> (FlowHarness, recoveryKey: String) {
        let h = FlowHarness(configure: configure)
        h.store.vaultIterations = EventVaultTests.iterations
        let recoveryKey = try await h.store.startProtectedEvent(named: "Secret Wedding", password: password)
        var event = h.store.event
        event.printingEnabled = true
        configure(&event)
        h.store.event = event
        return (h, recoveryKey)
    }

    @Test func aProtectedEventIsCreatedLockedWithAVault() async throws {
        let (h, recoveryKey) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        #expect(h.store.event.isProtected)
        #expect(h.store.event.name == "Secret Wedding")
        #expect(h.store.vaultState == .locked)
        #expect(FileManager.default.fileExists(atPath: h.store.eventDirectory.appendingPathComponent(EventVault.fileName).path))
        #expect(!recoveryKey.isEmpty)
    }

    @Test func protectionForcesPhotosRecentsAndShowcaseOff() async throws {
        let (h, _) = try await Self.protectedHarness { event in
            event.saveToPhotos = true
            event.showRecentOnStart = true
            event.showcaseWhenIdle = true
        }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        #expect(!h.store.event.saveToPhotos)
        #expect(!h.store.event.showRecentOnStart)
        #expect(!h.store.event.showcaseWhenIdle)
        h.store.event.saveToPhotos = true
        #expect(!h.store.event.saveToPhotos)
    }

    @Test func protectionCantBeTurnedOnOrOff() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.store.event.isProtected = false
        #expect(h.store.event.isProtected)
        h.store.startNewEvent(named: "Open party")
        h.store.event.isProtected = true
        #expect(!h.store.event.isProtected)
        #expect(h.store.vaultState == .unprotected)
    }

    @Test func unlockNeedsTheRightPasswordOrRecoveryKey() async throws {
        let (h, recoveryKey) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await #expect(throws: EventVault.VaultError.wrongPassword) { try await h.store.unlock(password: "nope") }
        #expect(h.store.vaultState == .locked)
        try await h.store.unlock(password: Self.password)
        #expect(h.store.vaultState == .unlocked)
        h.store.lock()
        #expect(h.store.vaultState == .locked)
        #expect(h.store.unlockedVault == nil)
        try await h.store.unlock(recoveryKey: recoveryKey)
        #expect(h.store.vaultState == .unlocked)
    }

    @Test func aRelaunchedStoreStartsLocked() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        try await h.store.unlock(password: Self.password)
        let relaunched = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "Relaunch-\(UUID())")!)
        #expect(relaunched.event.id == h.store.event.id)
        #expect(relaunched.event.isProtected)
        #expect(relaunched.vaultState == .locked)
    }

    @Test func switchingEventsLocks() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let protectedID = h.store.event.id
        try await h.store.unlock(password: Self.password)
        h.store.startNewEvent(named: "Open party")
        #expect(h.store.vaultState == .unprotected)
        h.store.switchToEvent(id: protectedID)
        #expect(h.store.vaultState == .locked)
    }

    @Test func leavingOperatorModeLocks() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode(.gallery)
        try await h.store.unlock(password: Self.password)
        #expect(h.store.vaultState == .unlocked)
        router.exitOperatorMode()
        #expect(h.store.vaultState == .locked)
    }

    @Test func oldEventsDecodeUnprotected() throws {
        let json = Data(#"{"id":"\#(UUID().uuidString)","name":"Old","saveToPhotos":true}"#.utf8)
        let event = try JSONDecoder().decode(Event.self, from: json)
        #expect(!event.isProtected)
        #expect(event.saveToPhotos)
    }

    // MARK: - Sealing

    /// Media files under a folder, by extension.
    static func files(in dir: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])
        return (walker?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    static func runPhoto(_ h: FlowHarness, isTest: Bool = false) async {
        h.flow.startPhoto(isTest: isTest)
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
    }

    static func runGif(_ h: FlowHarness) async {
        h.flow.offerGifChoice()
        h.flow.chooseGif(.boomerang)
        #expect(await h.clock.advance(until: { h.flow.screen == .gifReview }, limit: .seconds(30)))
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(60)))
    }

    static func runGuestbook(_ h: FlowHarness) async {
        h.flow.startGuestbook()
        #expect(await h.clock.advance(until: { h.recorder.isRecording }, limit: .seconds(10)))
        h.flow.finishRecording()
        #expect(await h.clock.advance(until: { h.flow.screen == .playback }, limit: .seconds(10)))
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(60)))
    }

    @Test func aPhotoSessionLeavesOnlyASealedCompositeAndQueuesItsSealedFile() async throws {
        let (h, _) = try await Self.protectedHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.flow.startPhoto()
        #expect(await h.clock.advance(until: { h.flow.screen == .review }, limit: .seconds(60)))
        // During Review the guest's own copy is plain, in the Session scratch.
        let onReview = try #require(h.flow.currentComposite)
        #expect(onReview.fileURL.path.hasPrefix(h.store.sessionScratchURL.path))
        #expect(UIImage(contentsOfFile: onReview.fileURL.path) != nil)
        h.flow.finishReview()
        #expect(await h.clock.advance(until: { h.flow.screen == .attract }, limit: .seconds(30)))
        await h.clock.settle()

        let stored = Self.files(in: h.store.eventDirectory.appendingPathComponent("Composites"))
        #expect(stored.count == 1)
        #expect(stored.allSatisfy { $0.pathExtension == "sealed" })
        #expect(!FileManager.default.fileExists(atPath: h.store.sessionScratchURL.path))
        #expect(h.saved.all.isEmpty)
        #expect(h.queue.items.first?.composite.fileURL.lastPathComponent == "\(onReview.id.uuidString).sealed")
        #expect(SealedMediaCache.shared.data(for: stored[0]) != nil)
        // Locked: nothing to list, but the Events list still counts it.
        #expect(h.store.composites().isEmpty)
        #expect(h.store.summary(forEvent: h.store.event.id).compositeCount == 1)
    }

    @Test func gifAndGuestbookSessionsAreSealedAndTheRecordingIsMoved() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        let movie = Data("....ftypqt  fake movie".utf8)
        h.recorder.recordingData = movie
        await Self.runGif(h)
        await Self.runGuestbook(h)
        await h.clock.settle()

        let gifs = Self.files(in: h.store.eventDirectory.appendingPathComponent("Gifs"))
        let messages = Self.files(in: h.store.eventDirectory.appendingPathComponent("Guestbook"))
        #expect(gifs.count == 1 && gifs.allSatisfy { $0.pathExtension == "sealed" })
        #expect(messages.count == 1 && messages.allSatisfy { $0.pathExtension == "sealed" })
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        #expect(!leftovers.contains { $0.hasPrefix("guestbook-") && (try? Data(contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent($0))) == movie })
        #expect(h.store.guestbookMessages().isEmpty)
        #expect(h.saved.all.isEmpty)

        try await h.store.unlock(password: Self.password)
        let message = try #require(h.store.guestbookMessages().first)
        #expect(try Data(contentsOf: message.fileURL) == movie)
        let gif = try #require(h.store.gifs().first)
        #expect(try Data(contentsOf: gif.fileURL).prefix(4) == Data("GIF8".utf8))
    }

    @Test func testSessionsAreSealedToo() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await Self.runPhoto(h, isTest: true)
        let tests = Self.files(in: h.store.eventDirectory.appendingPathComponent("TestSessions"))
        #expect(tests.count == 1 && tests.allSatisfy { $0.pathExtension == "sealed" })
        try await h.store.unlock(password: Self.password)
        #expect(h.store.composites().isEmpty)
        #expect(h.store.composites(includingTests: true).count == 1)
    }

    @Test func aFailedSaveIsRescuedSealedAndReimportsAsItIs() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        // A file where the Composites folder should be makes the Event save fail.
        let blocker = h.store.eventDirectory.appendingPathComponent("Composites")
        try FileManager.default.createDirectory(at: h.store.eventDirectory, withIntermediateDirectories: true)
        try Data("blocked".utf8).write(to: blocker)
        await Self.runPhoto(h)
        await h.clock.settle()

        let rescued = Self.files(in: h.store.rootURL.appendingPathComponent("Recovery"))
        #expect(rescued.count == 1)
        #expect(rescued.first?.lastPathComponent.hasSuffix(".Composites.sealed") == true)
        let record = try #require(h.store.recoveryRecords().first)
        #expect(record.sealedFolder == "Composites")
        #expect(record.canImport)
        #expect(record.fileURL == nil)
        // The Print still comes out: the rescue copy is held in memory.
        #expect(h.queue.items.first.map { SealedMediaCache.shared.data(for: $0.composite.fileURL) != nil } == true)

        try FileManager.default.removeItem(at: blocker)
        #expect(try h.store.reimportRecovery(record) == nil)
        #expect(h.store.recoveryRecords().first?.isImported == true)
        try await h.store.unlock(password: Self.password)
        #expect(h.store.composites().count == 1)
    }

    // MARK: - Unlocked view

    @Test func unlockingDecryptsIntoACacheThatLockingWipes() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await Self.runPhoto(h)
        await Self.runPhoto(h)
        try await h.store.unlock(password: Self.password)
        let composites = h.store.composites()
        #expect(composites.count == 2)
        #expect(composites.allSatisfy { $0.fileURL.path.hasPrefix(h.store.unlockedRootURL.path) })
        #expect(composites.allSatisfy { UIImage(contentsOfFile: $0.fileURL.path) != nil })
        h.store.lock()
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedRootURL.path))
        #expect(h.store.composites().isEmpty)
    }

    @Test func deletingWhileUnlockedRemovesTheSealedFile() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await Self.runPhoto(h)
        try await h.store.unlock(password: Self.password)
        let composite = try #require(h.store.composites().first)
        h.store.deleteComposite(composite)
        #expect(h.store.composites().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: composite.fileURL.path))
        #expect(Self.files(in: h.store.eventDirectory.appendingPathComponent("Composites")).isEmpty)
    }

    // MARK: - Export

    @Test func exportWritesAnAESZipOfThePlainMediaOnly() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        h.recorder.recordingData = Data("....ftypqt  fake movie".utf8)
        await Self.runPhoto(h)
        await Self.runPhoto(h, isTest: true)
        await Self.runGuestbook(h)
        await #expect(throws: ProtectedEventError.self) {
            _ = try await h.store.exportProtectedArchive(password: "zip-password")
        }
        try await h.store.unlock(password: Self.password)
        let zip = try await h.store.exportProtectedArchive(password: "zip-password")
        let bytes = try Data(contentsOf: zip)
        // Two entries (the Test Session is left out), each AES (method 99, AE-2 extra), no plain media.
        #expect(bytes.prefix(4) == Data([0x50, 0x4b, 0x03, 0x04]))
        #expect(bytes.range(of: Data([0x50, 0x4b, 0x01, 0x02])) != nil)
        let names = String(decoding: bytes, as: UTF8.self)
        #expect(names.contains("Secret Wedding/Composites/"))
        #expect(names.contains("Secret Wedding/Guestbook/"))
        #expect(!names.contains("TestSessions"))
        #expect(bytes.range(of: Data([0xFF, 0xD8, 0xFF])) == nil)
        #expect(bytes.range(of: Data("ftypqt".utf8)) == nil)
        // `TEST_RUNNER_PB_ZIP_OUT=<dir>` keeps a copy for checking with 7-Zip on the Mac.
        if let out = ProcessInfo.processInfo.environment["PB_ZIP_OUT"] {
            let kept = URL(fileURLWithPath: out).appendingPathComponent("protected-export.zip")
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.copyItem(at: zip, to: kept)
        }
        h.store.lock()
        #expect(!FileManager.default.fileExists(atPath: zip.path))
    }

    @Test func zipCounterAndKeysMatchWinZipAES() throws {
        // PBKDF2-HMAC-SHA1 test vector (RFC 6070, 1 iteration differs; 1000 is the AE spec's count):
        // check the split and that the same salt gives the same keys, a different one different keys.
        let salt = Data(repeating: 7, count: 16)
        let a = try AESZipWriter.deriveKeys(password: "pw", salt: salt)
        let b = try AESZipWriter.deriveKeys(password: "pw", salt: salt)
        let c = try AESZipWriter.deriveKeys(password: "pw", salt: Data(repeating: 8, count: 16))
        #expect(a.aes.count == 32 && a.hmac.count == 32 && a.check.count == 2)
        #expect(a.aes == b.aes && a.aes != c.aes)
        // CTR over two calls equals one call (the counter carries across chunks).
        let plain = Data((0..<100).map { UInt8($0) })
        let whole = try AESZipWriter.CTRCipher(key: a.aes).apply(plain)
        let split = try AESZipWriter.CTRCipher(key: a.aes)
        let joined = try split.apply(plain.prefix(37)) + split.apply(plain.dropFirst(37))
        #expect(whole == joined)
        #expect(whole != plain)
    }

    @Test func zip64RecordsAreWrittenWhenNeeded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Zip64-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.txt")
        try Data("hello zip64".utf8).write(to: source)
        let url = dir.appendingPathComponent("zip64.zip")
        let zip = try AESZipWriter(url: url, password: "zip-password", forceZip64: true)
        try zip.addFile(at: source, as: "folder/a.txt")
        try zip.addFile(at: source, as: "folder/b.txt")
        try zip.finish()
        let bytes = try Data(contentsOf: url)
        #expect(bytes.range(of: Data([0x50, 0x4b, 0x06, 0x06])) != nil)
        #expect(bytes.range(of: Data([0x50, 0x4b, 0x06, 0x07])) != nil)
        if let out = ProcessInfo.processInfo.environment["PB_ZIP_OUT"] {
            let kept = URL(fileURLWithPath: out).appendingPathComponent("zip64.zip")
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.copyItem(at: url, to: kept)
        }
    }

    // MARK: - Printing while locked

    @Test func aJustSealedCompositePrintsWhileLocked() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await Self.runPhoto(h)
        #expect(h.store.vaultState == .locked)
        let print = try #require(h.queue.items.first)
        #expect(h.queue.lockedCount == 0)
        #expect(try SealedMediaCache.shared.plaintext(for: print.composite.fileURL).prefix(3) == Data([0xFF, 0xD8, 0xFF]))
        #expect(await h.clock.advance(until: { h.queue.items.first?.status == .done }, limit: .seconds(120)))
    }

    @Test func aPrintQueuedBeforeARestartWaitsForTheUnlock() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        // Not yet heard from (a just-launched booth) queues as before; a printer known to be out of paper
        // would make the Session digital.
        h.printer.status = .outOfPaper
        h.printer.hasReportedStatus = false
        await Self.runPhoto(h)
        let queued = try #require(h.queue.items.first)
        #expect(queued.status == .waiting)

        // A restart: the in-memory copies and the key are gone; the saved queue comes back.
        h.queue.stop()
        SealedMediaCache.shared.removeAll()
        let relaunched = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "Relaunch-\(UUID())")!)
        h.printer.status = .ready
        let queue = PrintQueue(printer: h.printer, storageURL: h.store.rootURL.appendingPathComponent("PrintQueue.json"), clock: h.clock)
        #expect(queue.items.map(\.id) == [queued.id])
        #expect(queue.lockedCount == 1)
        #expect(throws: ProtectedEventError.self) { try SealedMediaCache.shared.plaintext(for: queued.composite.fileURL) }
        await h.clock.advance(by: .seconds(60))
        #expect(queue.items.first?.status == .waiting)

        try await relaunched.unlock(password: Self.password)
        #expect(queue.lockedCount == 0)
        #expect(await h.clock.advance(until: { queue.items.first?.status == .done }, limit: .seconds(120)))
        relaunched.lock()
    }

    // MARK: - Leak sweep

    /// Plain media magic anywhere in a file's first bytes: JPEG, GIF, QuickTime/MP4 (`ftyp`).
    static func plainMedia(in roots: [URL], allowing allowed: (URL) -> Bool) -> [String] {
        let jpeg = Data([0xFF, 0xD8, 0xFF]), gif = Data("GIF8".utf8), ftyp = Data("ftyp".utf8)
        return roots.flatMap { root in
            files(in: root).compactMap { url -> String? in
                guard !allowed(url), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? handle.close() }
                let head = (try? handle.read(upToCount: 16)) ?? Data()
                if head.starts(with: jpeg) || head.starts(with: gif) || head.range(of: ftyp) != nil { return url.path }
                return nil
            }
        }
    }

    @Test func nothingPlainIsLeftOnDiskAfterEveryKindOfSession() async throws {
        let (h, _) = try await Self.protectedHarness { $0.saveToPhotos = true }
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        // The whole app container (tmp, Documents, Library/Caches…); only files this test makes
        // count, since other suites share it.
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let before = Set(Self.files(in: home).map(\.path))
        h.recorder.recordingData = Data("....ftypqt  a guest's message".utf8)

        await Self.runPhoto(h)
        await Self.runGif(h)
        await Self.runGuestbook(h)
        await Self.runPhoto(h, isTest: true)
        #expect(await h.clock.advance(until: { h.queue.items.allSatisfy { $0.status == .done } }, limit: .seconds(300)))
        try await h.store.unlock(password: Self.password)
        #expect(h.store.composites().count == 1 && h.store.gifs().count == 1 && h.store.guestbookMessages().count == 1)
        _ = try await h.store.exportProtectedArchive(password: "zip-password")
        h.store.lock()
        _ = EventStore(rootURL: h.store.rootURL, defaults: UserDefaults(suiteName: "Sweep-\(UUID())")!)
        await h.clock.settle()

        let new = Set(Self.files(in: home).map(\.path)).subtracting(before)
        let leaks = Self.plainMedia(in: [h.store.rootURL], allowing: { _ in false })
            + Self.plainMedia(in: [home], allowing: { url in !new.contains(url.path) || url.path.hasPrefix(h.store.rootURL.path) })
        #expect(leaks.isEmpty, "Plain media left behind: \(leaks)")
        #expect(h.saved.all.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.store.sessionScratchURL.path))
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedRootURL.path))
        // The Event's setup stays readable; nothing a guest made does.
        let names = Self.files(in: h.store.eventDirectory).map(\.lastPathComponent)
        #expect(names.contains("event.json") && names.contains(EventVault.fileName))
        #expect(names.allSatisfy { ["event.json", EventVault.fileName, "log.jsonl"].contains($0) || $0.hasSuffix(".sealed") })
    }

    @Test func lockingDuringAnUnlockWins() async throws {
        let (h, _) = try await Self.protectedHarness()
        defer { try? FileManager.default.removeItem(at: h.store.rootURL) }
        await Self.runPhoto(h)
        await Self.runPhoto(h)
        // Operator Mode times out after the first item is decrypted.
        h.store.unlockStepHook = { [store = h.store] in store.lock() }
        try await h.store.unlock(password: Self.password)
        #expect(h.store.vaultState == .locked)
        #expect(h.store.unlockedVault == nil)
        #expect(SealedMediaCache.shared.unlockedVault == nil)
        #expect(!FileManager.default.fileExists(atPath: h.store.unlockedRootURL.path))
        #expect(h.store.composites().isEmpty)
    }
}
