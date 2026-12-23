import Foundation
import Security
import Testing
@testable import PhotoboothPOC

/// `-testSandbox` (`KioskLaunch.storage`): the unit-test host runs in it, every store's root is
/// under `TestSandbox/`, its defaults suite and Keychain services aren't the booth's, and nothing is
/// saved to the Photo Library. The booth's own places stay exactly what every release has used.
@MainActor
struct TestSandboxTests {
    private let sandbox = KioskLaunch.storage

    private func isInSandbox(_ url: URL) -> Bool {
        let root = sandbox.supportURL.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return url.standardizedFileURL.resolvingSymlinksInPath().pathComponents.starts(with: root)
    }

    @Test func theTestHostRunsInTheSandbox() {
        print("[SandboxGuard] a Swift Testing test ran")
        #expect(KioskLaunch.testSandbox)
        #expect(sandbox.isSandbox)
        #expect(sandbox.supportURL == BoothStorage.booth.supportURL.appendingPathComponent("TestSandbox", isDirectory: true))
    }

    @Test func everyStoreRootIsUnderTheSandbox() {
        #expect(isInSandbox(EventStore.defaultRootURL))
        let store = EventStore()
        #expect(isInSandbox(store.rootURL))
        #expect(isInSandbox(store.sessionScratchURL))
        #expect(isInSandbox(store.unlockedRootURL))
        #expect(isInSandbox(store.recovery.temporaryRootURL))
        #expect(isInSandbox(store.layouts.directory))
        #expect(isInSandbox(store.eventLog.url))
        #expect(isInSandbox(DeletionJournal(rootURL: store.rootURL).rootURL))
        #expect(isInSandbox(LogDump.cameraLogURL))
        #expect(isInSandbox(RemoteDownload.defaultFolder))
        #expect(isInSandbox(sandbox.documentsURL) && isInSandbox(sandbox.temporaryURL))

        // The launch's environment: its store, its Print Queue and the Photos index.
        let env = AppEnvironment.forLaunch()
        #expect(isInSandbox(env.store.rootURL))
        #expect(isInSandbox(env.printQueue.storageURL ?? URL(fileURLWithPath: "/")))
        #expect(isInSandbox(env.store.recovery.temporaryRootURL))
    }

    @Test func theDefaultsSuiteAndKeychainServicesAreNotTheBooths() {
        let booth = BoothStorage.booth
        #expect(sandbox.defaultsSuite == "com.example.photobooth.testsandbox")
        #expect(sandbox.defaults !== UserDefaults.standard)
        #expect(sandbox.defaults(named: "KioskPreview") !== booth.defaults(named: "KioskPreview"))
        #expect(sandbox.suiteName("KioskPreview") == "com.example.photobooth.testsandbox.KioskPreview")

        #expect(KeychainSecretStore().service == "com.example.photobooth.testsandbox.remote")
        #expect(AssistantKey.service == "com.example.photobooth.testsandbox.assistant")
        #expect(Set(sandbox.keychainServices).isDisjoint(with: booth.keychainServices))

        // A sandboxed booth pairing is new, and its Bonjour name says it's a test booth.
        let pairing = BoothPairingStore(store: InMemorySecretStore(), namePrefix: sandbox.boothNamePrefix)
        #expect(pairing.pairing.name.hasPrefix("Test Booth "))
    }

    /// What the booth has always used: changing one of these orphans a booth's data on update.
    @Test func theBoothKeepsItsOwnPlaces() {
        let booth = BoothStorage.booth
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #expect(!booth.isSandbox)
        #expect(booth.kioskRootURL == support.appendingPathComponent("Kiosk", isDirectory: true))
        #expect(booth.cameraLogURL == documents.appendingPathComponent("camera-log.txt"))
        #expect(booth.temporaryURL == FileManager.default.temporaryDirectory)
        #expect(booth.recoveryTemporaryURL == FileManager.default.temporaryDirectory.appendingPathComponent("Kiosk-Recovery", isDirectory: true))
        #expect(booth.remoteDownloadsURL == FileManager.default.temporaryDirectory.appendingPathComponent("RemoteDownloads", isDirectory: true))
        #expect(booth.defaultsSuite == nil && booth.defaults === UserDefaults.standard)
        #expect(booth.suiteName("KioskPreview") == "KioskPreview")
        #expect(booth.keychainService("remote") == "com.example.photobooth.remote")
        #expect(booth.keychainService("assistant") == "com.example.photobooth.assistant")
        #expect(booth.boothNamePrefix.isEmpty)
    }

    @Test func aPhotosSaveIsNotAttempted() async throws {
        let id = try #require(try await PhotoLibrary.save(photo: Data([0xFF, 0xD8, 0xFF])))
        #expect(id.hasPrefix(PhotoLibrary.sandboxIDPrefix))
        #expect(PreviewPhotosLibrary.shared.library.contains(id))
        #expect(PreviewPhotosLibrary.forLaunch is PreviewPhotosLibrary)
        // Delete everywhere's Photos step uses the same library.
        let store = EventStore(rootURL: sandbox.temporaryURL.appendingPathComponent("photos-\(UUID().uuidString)"))
        let deleter = EverywhereDeleter(store: store, printQueue: PrintQueue(printer: FakePhotoPrinter(clock: TestClock())))
        #expect(deleter.photos is PreviewPhotosLibrary)
        try await deleter.photos.delete([id])
        #expect(!PreviewPhotosLibrary.shared.library.contains(id))
    }

    // MARK: - The footprint and the wipe

    /// A booth laid out in a scratch folder, with its own suite and Keychain prefix.
    private func scratchBooth() -> BoothStorage {
        let root = sandbox.temporaryURL.appendingPathComponent("scratch-booth-\(UUID().uuidString)", isDirectory: true)
        let id = UUID().uuidString
        for name in ["Support", "Documents", "tmp"] {
            try? FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        return BoothStorage(supportURL: root.appendingPathComponent("Support", isDirectory: true),
                            documentsURL: root.appendingPathComponent("Documents", isDirectory: true),
                            temporaryURL: root.appendingPathComponent("tmp", isDirectory: true),
                            defaultsSuite: "com.example.photobooth.tests.\(id)",
                            keychainPrefix: "com.example.photobooth.tests.\(id)", boothNamePrefix: "", isSandbox: false)
    }

    @Test func theFootprintSeesWhatChangedOutsideTheSandbox() throws {
        let booth = scratchBooth()
        defer {
            try? FileManager.default.removeItem(at: booth.supportURL.deletingLastPathComponent())
            booth.defaults.removePersistentDomain(forName: booth.defaultsSuite!)
            booth.defaults.removePersistentDomain(forName: booth.suiteName("KioskPreview"))
            KeychainSecretStore(service: booth.keychainService("remote")).delete("booth-pairing")
        }
        let event = booth.kioskRootURL.appendingPathComponent("Events/e/event.json")
        try FileManager.default.createDirectory(at: event.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: event)
        let start = BoothFootprint.take(of: booth)
        #expect(BoothFootprint.take(of: booth).changes(since: start).isEmpty)

        // Inside its own TestSandbox folder: not the booth's.
        let inSandbox = BoothStorage.sandbox(in: booth).kioskRootURL.appendingPathComponent("event.json")
        try FileManager.default.createDirectory(at: inSandbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: inSandbox)
        #expect(BoothFootprint.take(of: booth).changes(since: start).isEmpty)

        let added = booth.documentsURL.appendingPathComponent("camera-log.txt")
        try Data("line\n".utf8).write(to: added)
        try Data("{\"name\":\"Changed\"}".utf8).write(to: event)
        booth.defaults.set("4321", forKey: "operatorPIN")
        booth.defaults(named: "KioskPreview").set(true, forKey: "onboardingCompleted")
        #expect(KeychainSecretStore(service: booth.keychainService("remote")).write(Data([1]), for: "booth-pairing"))
        let changes = BoothFootprint.take(of: booth).changes(since: start)
        #expect(changes.contains { $0.hasPrefix("+ defaults: KioskPreview:onboardingCompleted=") })
        #expect(changes.contains { $0.hasPrefix("+ documents: camera-log.txt|") })
        #expect(changes.contains { $0.hasPrefix("+ support: Kiosk/Events/e/event.json|") })
        #expect(changes.contains { $0.hasPrefix("- support: Kiosk/Events/e/event.json|") })
        #expect(changes.contains { $0.hasPrefix("+ defaults: operatorPIN=") })
        #expect(changes.contains { $0.hasPrefix("+ keychain: \(booth.keychainService("remote"))|booth-pairing|") })
        #expect(BoothFootprint.take(of: booth).summary != start.summary)
    }

    @Test func wipingTheSandboxLeavesTheBoothAlone() throws {
        let booth = scratchBooth()
        let test = BoothStorage.sandbox(in: booth)
        let boothSecrets = KeychainSecretStore(service: booth.keychainService("remote"))
        let testSecrets = KeychainSecretStore(service: test.keychainService("remote"))
        defer {
            try? FileManager.default.removeItem(at: booth.supportURL.deletingLastPathComponent())
            booth.defaults.removePersistentDomain(forName: booth.defaultsSuite!)
            boothSecrets.delete("booth-pairing")
            testSecrets.delete("booth-pairing")
        }
        let boothEvent = booth.kioskRootURL.appendingPathComponent("event.json")
        try FileManager.default.createDirectory(at: booth.kioskRootURL, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: boothEvent)
        booth.defaults.set("4321", forKey: "operatorPIN")
        #expect(boothSecrets.write(Data([1]), for: "booth-pairing"))

        let testEvent = test.kioskRootURL.appendingPathComponent("event.json")
        try FileManager.default.createDirectory(at: test.kioskRootURL, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: testEvent)
        test.defaults.set("9999", forKey: "operatorPIN")
        test.defaults(named: "KioskPreview").set(true, forKey: "onboardingCompleted")
        // On disk, as a previous launch's suites are when the next launch wipes them.
        test.defaults.synchronize()
        test.defaults(named: "KioskPreview").synchronize()
        #expect(testSecrets.write(Data([2]), for: "booth-pairing"))
        let footprint = BoothFootprint.take(of: booth)

        test.wipe()

        #expect(!FileManager.default.fileExists(atPath: testEvent.path))
        #expect(FileManager.default.fileExists(atPath: test.documentsURL.path))
        #expect(FileManager.default.fileExists(atPath: test.temporaryURL.path))
        #expect(test.defaults.string(forKey: "operatorPIN") == nil)
        #expect(test.defaults(named: "KioskPreview").object(forKey: "onboardingCompleted") == nil)
        #expect(testSecrets.read("booth-pairing") == nil)

        #expect(FileManager.default.fileExists(atPath: boothEvent.path))
        #expect(booth.defaults.string(forKey: "operatorPIN") == "4321")
        #expect(boothSecrets.read("booth-pairing") == Data([1]))
        #expect(BoothFootprint.take(of: booth).changes(since: footprint).isEmpty)
    }
}
