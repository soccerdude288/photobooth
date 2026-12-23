import Foundation
import Observation
import UIKit

/// Persists the current Event as JSON in Application Support, plus the Event's Composites,
/// Guestbook Messages and Overlay. Layout on disk:
///
///     <root>/current-event-id                  UUID of the current Event
///     <root>/Events/<id>/event.json            the Event
///     <root>/Events/<id>/vault.json            a Protected Event's keys (`EventVault`)
///     <root>/Events/<id>/overlay.png           its Overlay (Event.overlayFileName)
///     <root>/Events/<id>/logo-original.png     its host logo as imported, if any (was logo.png)
///     <root>/Events/<id>/logo-<key>.png        cached variants of it (`logoImage(for:)`)
///     <root>/Events/<id>/Composites/<c>.jpg    + <c>.json (Composite metadata)
///     <root>/Events/<id>/Gifs/<g>.gif          + <g>.json (GIF metadata)
///     <root>/Events/<id>/Guestbook/<m>.mov     + <m>.json (GuestbookMessage metadata)
///     <root>/Events/<id>/Originals/<c>/…       Original Shots of Composite <c> (`EventStore+Originals`)
///     <root>/Events/<id>/TestSessions/…        Test Session output, kept out of the gallery
///
/// A Protected Event keeps each Composite, GIF and Guestbook Message (metadata included) as one
/// `<id>.sealed` file in those folders instead (`SealedFile`, `SealedItemHeader`). The current
/// Session's own output also sits in plaintext in `sessionScratchURL` until the Session ends.
///     <root>/Layouts/…                         the Operator's saved Layouts, shared by every Event (`LayoutStore`)
///
/// The Operator PIN lives in UserDefaults ("operatorPIN", default "1234"), and so does whether this
/// device has finished first-time setup ("onboardingCompleted").
@Observable
@MainActor
final class EventStore {
    static let defaultPIN = "1234"
    static let pinDefaultsKey = "operatorPIN"
    static let lastTestSessionKey = "lastTestSession"
    static let onboardingDefaultsKey = "onboardingCompleted"
    static let holdHintDefaultsKey = "operatorHoldHintPending"

    @ObservationIgnored let rootURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    /// The saved Layout library, shared by every Event.
    @ObservationIgnored let layouts: LayoutStore
    @ObservationIgnored let recovery: MediaRecovery
    @ObservationIgnored let saveErrors: SaveErrorHistory
    @ObservationIgnored private let fileManager = FileManager.default

    /// The current Event. Assigning saves it. Protection can't be added or removed after creation,
    /// and a Protected Event's settings stay within `Event.enforceProtection()`.
    var event: Event {
        get { storedEvent }
        set {
            var updated = newValue
            if updated.id == storedEvent.id { updated.isProtected = storedEvent.isProtected }
            updated.enforceProtection()
            guard updated != storedEvent else { return }
            let switched = updated.id != storedEvent.id
            storedEvent = updated
            if switched {
                loadVault()
                logoRevision += 1
            }
            persistCurrentEvent()
        }
    }
    private var storedEvent: Event

    // MARK: - Protected Events

    enum VaultState: Equatable { case unprotected, locked, unlocked }

    /// Whether the current Event is protected, and if so whether the Operator has unlocked it.
    private(set) var vaultState: VaultState = .unprotected
    /// The current Protected Event's keys; nil for an ordinary Event.
    @ObservationIgnored private(set) var vault: EventVault?
    /// The current Protected Event's private key, held only while unlocked.
    @ObservationIgnored private(set) var unlockedVault: UnlockedVault?
    /// PBKDF2 rounds for new vaults (tests lower it).
    @ObservationIgnored var vaultIterations = EventVault.defaultIterations
    /// The collage picker's recent Original Shot thumbnails, in memory; emptied on lock and Event switch.
    @ObservationIgnored let originalShotThumbnails = OriginalShotThumbnailCache()

    /// Creates a Protected Event, makes it current (locked) and returns its one-time recovery key.
    func startProtectedEvent(named name: String, password: String) async throws -> String {
        let iterations = vaultIterations
        let (vault, recoveryKey) = try await Task.detached { try EventVault.create(password: password, iterations: iterations) }.value
        let fresh = Event(name: name, isProtected: true)
        try vault.write(toEventDirectory: Self.eventDirectory(root: rootURL, id: fresh.id))
        event = fresh
        return recoveryKey
    }

    /// Who holds the current Protected Event's key in memory. The key has one slot; each
    /// holder got there through the password (or the recovery key) on its own.
    enum VaultHolder: Hashable, Sendable {
        /// The Operator unlocked it in Operator Mode at the iPad.
        case booth
        /// A paired Remote's connection unlocked it for its Gallery.
        case remote(UUID)
    }

    /// Everyone holding the key now; empty while locked.
    private(set) var vaultHolders: Set<VaultHolder> = []

    /// The Operator unlocked the current Protected Event at the iPad. Operator Mode's protected screens
    /// (Gallery, collages, Test Sessions, Party Reel, export) check this, not `vaultState`: a Remote's
    /// unlock never opens them at the iPad.
    var isUnlockedAtBooth: Bool { vaultState == .unlocked && vaultHolders.contains(.booth) }

    /// The key is in memory only because a Remote unlocked the Event.
    var isUnlockedOnlyByRemote: Bool { vaultState == .unlocked && !vaultHolders.isEmpty && !vaultHolders.contains(.booth) }

    /// Unlocks for `holder`: Operator Mode at the iPad unless a Remote asks. When the key is already
    /// in memory for someone else, this password is still derived and checked the same way first.
    func unlock(password: String, for holder: VaultHolder = .booth) async throws {
        try await unlock(for: holder) { try $0.unlock(password: password) }
    }

    func unlock(recoveryKey: String) async throws {
        try await unlock(for: .booth) { try $0.unlock(recoveryKey: recoveryKey) }
    }

    /// Drops one holder. The key and the unlocked cache go only when nobody else holds them, so
    /// closing Operator Mode leaves a Remote's unlock alone and a Remote's expiry leaves the iPad's.
    func release(_ holder: VaultHolder) {
        vaultHolders.remove(holder)
        if vaultHolders.isEmpty { lock() }
    }

    /// Derives the key, then decrypts every sealed item into the unlocked cache, so the Gallery,
    /// Playback, Share and the Party Reel read plain files. `unlockProgress` runs from 0 to 1 meanwhile.
    private func unlock(for holder: VaultHolder, _ open: @escaping @Sendable (EventVault) throws -> UnlockedVault) async throws {
        guard let vault else { return }
        let generation = lockGeneration
        unlockProgress = 0
        defer { unlockProgress = nil }
        let unlocked = try await Task.detached { try open(vault) }.value
        // The Event may have been locked (Operator Mode timed out) or switched meanwhile.
        guard lockGeneration == generation else { return }
        // Already open for another holder: the password checked out, so this holder joins.
        if vaultState == .unlocked, unlockedVault != nil {
            vaultHolders.insert(holder)
            return
        }
        let sealed = sealedItemURLs()
        let cache = unlockedCacheURL
        var opened: [MediaRecovery.Payload] = []
        var failures: [String] = []
        for (index, url) in sealed.enumerated() {
            let result = await Task.detached { Self.decrypt(url, with: unlocked, into: cache) }.value
            await unlockStepHook?()
            guard lockGeneration == generation else { try? fileManager.removeItem(at: cache); return }
            switch result {
            case .success(let payload): opened.append(payload)
            case .failure(let error): failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            unlockProgress = Double(index + 1) / Double(max(sealed.count, 1))
        }
        if !failures.isEmpty {
            saveErrors.record(message: "\(failures.count) protected item(s) in \(event.name) couldn't be opened: \(failures.joined(separator: "; "))",
                              operation: "unlocking the Event", event: event)
        }
        unlockedVault = unlocked
        unlockedPayloads = opened
        vaultHolders.insert(holder)
        vaultState = .unlocked
        SealedMediaCache.shared.unlockedVault = unlocked
        contentRevision += 1
    }

    /// Forgets the private key and deletes the unlocked cache, for every holder. Switching Events,
    /// launch and Lock now at the iPad lock; leaving Operator Mode only `release`s the iPad's hold.
    func lock() {
        lockGeneration += 1
        vaultHolders = []
        wipeUnlockedCache()
        originalShotThumbnails.removeAll()
        unlockedVault = nil
        SealedMediaCache.shared.unlockedVault = nil
        vaultState = vault == nil ? .unprotected : .locked
    }

    /// Bumped by every lock and Event switch, so an unlock still in progress gives up.
    @ObservationIgnored private var lockGeneration = 0
    /// Tests: runs after each item an unlock decrypts.
    @ObservationIgnored var unlockStepHook: (@MainActor () async -> Void)?

    /// While unlocking, the share of sealed items decrypted so far; nil otherwise.
    private(set) var unlockProgress: Double?
    /// The unlocked Protected Event's items, pointing at their decrypted copies.
    @ObservationIgnored private var unlockedPayloads: [MediaRecovery.Payload] = []

    /// Root of every Event's unlocked cache under `tmp/` (the sandbox's in a test run).
    var unlockedRootURL: URL {
        KioskLaunch.storage.temporaryURL.appendingPathComponent("Unlocked", isDirectory: true)
            .appendingPathComponent(rootURL.lastPathComponent, isDirectory: true)
    }

    var unlockedCacheURL: URL { unlockedRootURL.appendingPathComponent(event.id.uuidString, isDirectory: true) }

    func unlockedItems(includingTests: Bool) -> [MediaRecovery.Payload] {
        _ = contentRevision
        guard vaultState == .unlocked else { return [] }
        return unlockedPayloads.filter { includingTests || !$0.isTest }
    }

    /// Decrypts sealed items that arrived while unlocked (a reimported rescue copy).
    func syncUnlockedCache() {
        guard let unlockedVault else { return }
        let known = Set(unlockedPayloads.map(\.id))
        for url in sealedItemURLs() {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent), !known.contains(id) else { continue }
            if case .success(let payload) = Self.decrypt(url, with: unlockedVault, into: unlockedCacheURL) {
                unlockedPayloads.append(payload)
            }
        }
        contentRevision += 1
    }

    /// A Protected Event item's sealed file in the current Event, by id.
    func sealedFileURL(id: UUID) -> URL? {
        MediaRecovery.sealedFolders.lazy
            .map { self.eventDirectory.appendingPathComponent($0, isDirectory: true).appendingPathComponent("\(id.uuidString).\(SealedFile.fileExtension)") }
            .first { self.fileManager.fileExists(atPath: $0.path) }
    }

    /// Where an Event's Party Reel reads its Composites, GIFs and Guestbook Messages: the Event
    /// folder, or for the unlocked current Protected Event its unlocked cache. Nil while locked.
    func reelContentDirectory(forEvent event: Event) -> URL? {
        guard event.isProtected else { return directory(forEvent: event.id) }
        return event.id == self.event.id && vaultState == .unlocked ? unlockedCacheURL : nil
    }

    func removeUnlockedCopy(id: UUID) {
        for payload in unlockedPayloads where payload.id == id {
            try? fileManager.removeItem(at: payload.fileURL)
            try? fileManager.removeItem(at: payload.fileURL.deletingPathExtension().appendingPathExtension("json"))
        }
        unlockedPayloads.removeAll { $0.id == id }
    }

    private func wipeUnlockedCache() {
        unlockedPayloads = []
        try? fileManager.removeItem(at: unlockedRootURL)
    }

    /// Every `<id>.sealed` item in the current Event's media folders.
    private func sealedItemURLs() -> [URL] {
        MediaRecovery.sealedFolders.flatMap { folder in
            let dir = eventDirectory.appendingPathComponent(folder, isDirectory: true)
            return ((try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == SealedFile.fileExtension }
        }
    }

    nonisolated static func decrypt(_ url: URL, with vault: UnlockedVault, into cache: URL) -> Result<MediaRecovery.Payload, Error> {
        Result {
            let header = try SealedFile.openHeader(url, privateKey: vault.privateKey)
            let payload = try JSONDecoder().decode(SealedItemHeader.self, from: header).payload
            let file = cache.appendingPathComponent(payload.folder, isDirectory: true)
                .appendingPathComponent("\(payload.id.uuidString).\(payload.plainExtension)")
            try vault.open(url, writingBodyTo: file)
            // The model beside it, so folder readers (the Party Reel) read the cache like an Event folder.
            let opened = payload.rebased(to: file)
            try opened.encodedModel().write(to: file.deletingPathExtension().appendingPathExtension("json"),
                                            options: [.atomic, .completeFileProtection])
            return opened
        }
    }

    private func loadVault() {
        lockGeneration += 1
        vaultHolders = []
        wipeUnlockedCache()
        originalShotThumbnails.removeAll()
        unlockedVault = nil
        SealedMediaCache.shared.unlockedVault = nil
        vault = event.isProtected ? (try? EventVault.load(fromEventDirectory: eventDirectory)) : nil
        if event.isProtected, vault == nil {
            saveErrors.record(message: "\(event.name) is protected but its vault.json is missing or unreadable; its guest content can't be saved.",
                              operation: "the Event vault", event: event)
        }
        vaultState = event.isProtected ? .locked : .unprotected
    }

    /// Bumped whenever a Composite or Guestbook Message is added or removed, so gallery views
    /// that call `composites()` / `guestbookMessages()` refresh. Only the store and its extensions bump it.
    var contentRevision = 0
    /// No current Event was on disk at launch: this is the device's first run.
    @ObservationIgnored let isFreshInstall: Bool
    /// First-time setup has been finished or skipped on this device.
    var onboardingCompleted: Bool {
        didSet { defaults.set(onboardingCompleted, forKey: Self.onboardingDefaultsKey) }
    }
    /// The Attract Screen still owes the Operator its one-time pointer to the Status Light.
    var operatorHoldHintPending: Bool {
        didSet { defaults.set(operatorHoldHintPending, forKey: Self.holdHintDefaultsKey) }
    }
    /// The last save failure, retained until the Operator acknowledges it. Unrelated successful
    /// saves must not hide a failed Session or a late Photos backup from a previous Event.
    var lastError: String? { saveErrors.persistenceError ?? saveErrors.unacknowledged.last?.message }

    func reportSaveFailure(_ error: Error, operation: String, event failedEvent: Event) {
        saveErrors.record(message: "Couldn't save \(operation) for \(failedEvent.name) (\(failedEvent.id)): \(error.localizedDescription)",
                          operation: operation, event: failedEvent)
    }

    func clearError() { saveErrors.acknowledgeAll() }

    /// `Application Support/Kiosk`, or the test sandbox's (`KioskLaunch.storage`).
    nonisolated static var defaultRootURL: URL { KioskLaunch.storage.kioskRootURL }

    /// A Protected Event's current Session output, in plaintext for Review, Share and Playback.
    /// Cleared when the Session ends and at launch.
    @ObservationIgnored let sessionScratchURL: URL

    init(rootURL: URL = EventStore.defaultRootURL, defaults: UserDefaults = KioskLaunch.storage.defaults,
         defaultEventName: String = "Party",
         temporaryRecoveryRootURL: URL = KioskLaunch.storage.recoveryTemporaryURL) {
        self.rootURL = rootURL
        sessionScratchURL = KioskLaunch.storage.temporaryURL
            .appendingPathComponent("SessionScratch", isDirectory: true)
            .appendingPathComponent(rootURL.lastPathComponent, isDirectory: true)
        self.defaults = defaults
        layouts = LayoutStore(rootURL: rootURL)
        recovery = MediaRecovery(rootURL: rootURL, temporaryRootURL: temporaryRecoveryRootURL)
        saveErrors = SaveErrorHistory(url: rootURL.appendingPathComponent("save-errors.json"))
        try? FileManager.default.createDirectory(at: rootURL.appendingPathComponent("Events"), withIntermediateDirectories: true)
        let currentIDFile = rootURL.appendingPathComponent("current-event-id")
        if let text = try? String(contentsOf: currentIDFile, encoding: .utf8),
           let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)),
           let loaded = Self.loadEvent(at: Self.eventDirectory(root: rootURL, id: id)) {
            storedEvent = loaded
            isFreshInstall = false
        } else {
            storedEvent = Event(name: defaultEventName)
            isFreshInstall = true
        }
        // A booth set up before onboarding existed already has its Event; don't walk it through setup.
        // A fresh install records "not yet" at once, so quitting halfway resumes setup next launch.
        onboardingCompleted = defaults.object(forKey: Self.onboardingDefaultsKey) as? Bool ?? !isFreshInstall
        operatorHoldHintPending = defaults.bool(forKey: Self.holdHintDefaultsKey)
        loadVault()
        clearSessionScratch()
        if isFreshInstall {
            if defaults.object(forKey: Self.onboardingDefaultsKey) == nil { defaults.set(false, forKey: Self.onboardingDefaultsKey) }
            persistCurrentEvent()
        }
    }

    // MARK: - Folders

    static func eventDirectory(root: URL, id: UUID) -> URL {
        root.appendingPathComponent("Events", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    var eventDirectory: URL { Self.eventDirectory(root: rootURL, id: event.id) }
    var compositesDirectory: URL { folder("Composites") }
    var gifsDirectory: URL { folder("Gifs") }
    var guestbookDirectory: URL { folder("Guestbook") }
    var testSessionsDirectory: URL { folder("TestSessions") }

    private func folder(_ name: String) -> URL {
        let url = eventDirectory.appendingPathComponent(name, isDirectory: true)
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Layouts

    /// The Layout Collage Sessions use. A deleted Layout reads as the default built-in.
    var collageLayout: Layout { layouts.resolve(id: event.layoutID, fallbackID: BuiltInLayouts.defaultCollageID) }
    /// The 1-slot Layout Single Sessions use.
    var singleLayout: Layout {
        let layout = layouts.resolve(id: event.singleLayoutID, fallbackID: BuiltInLayouts.defaultSingleID)
        return layout.slotCount == 1 ? layout : BuiltInLayouts.polaroid
    }
    /// The Layout Photo strip Sessions use: always one printed as cut strips.
    var stripLayout: Layout {
        let layout = layouts.resolve(id: event.stripLayoutID, fallbackID: BuiltInLayouts.defaultStripID)
        return layout.printsAsStrips ? layout : BuiltInLayouts.stripPair
    }

    // MARK: - Host logo

    /// Bumps when the logo changes, so views showing it refresh.
    private(set) var logoRevision = 0

    static let logoOriginalFileName = "logo-original.png"
    /// Where an Event kept its only logo file before variants (`logoURL` moves it on first read).
    static let legacyLogoFileName = "logo.png"

    /// The current Event's imported host logo or monogram, kept as picked (`logo-original.png` in the
    /// Event folder), nil when none. An Event's older `logo.png` is moved here on first read.
    var logoURL: URL? {
        _ = logoRevision
        let url = eventDirectory.appendingPathComponent(Self.logoOriginalFileName)
        if fileManager.fileExists(atPath: url.path) { return url }
        let legacy = eventDirectory.appendingPathComponent(Self.legacyLogoFileName)
        guard fileManager.fileExists(atPath: legacy.path), (try? fileManager.moveItem(at: legacy, to: url)) != nil else { return nil }
        return url
    }

    /// The imported logo as it is, before any treatment.
    func originalLogoImage() -> UIImage? {
        logoURL.flatMap { UIImage(contentsOfFile: $0.path) }
    }

    /// The logo as `place` draws it: the original with the place's treatment (`Event.logoVariants`)
    /// applied, in `look`'s palette (the Event's Look when nil). Rendered variants are cached as
    /// `logo-<key>.png` beside the original and rebuilt when missing.
    func logoImage(for place: LogoPlace, look: BoothLook? = nil) -> UIImage? {
        guard let original = originalLogoImage() else { return nil }
        let treatment = event.logoVariants.treatment(for: place)
        guard !treatment.isOriginal else { return original }
        let palette = LogoPalette(look: look ?? event.look)
        let cached = eventDirectory.appendingPathComponent("logo-\(LogoVariantRenderer.cacheKey(treatment, palette: palette)).png")
        if let image = UIImage(contentsOfFile: cached.path) { return image }
        let image = LogoVariantRenderer.render(original, treatment, palette: palette)
        if let png = image.pngData() { try? png.write(to: cached, options: .atomic) }
        return image
    }

    /// The backing `place`'s variant carries (`.none` when the place should add its own shadow).
    func logoBacking(for place: LogoPlace) -> LogoTreatment.Backing {
        event.logoVariants.treatment(for: place).backing
    }

    func setLogo(pngData: Data) throws {
        try fileManager.createDirectory(at: eventDirectory, withIntermediateDirectories: true)
        removeLogoFiles()
        try pngData.write(to: eventDirectory.appendingPathComponent(Self.logoOriginalFileName), options: .atomic)
        logoRevision += 1
    }

    /// Removes the original, its variants and the cache.
    func removeLogo() {
        removeLogoFiles()
        logoRevision += 1
    }

    /// Every logo file in the Event folder: the original, the legacy `logo.png` and each cached variant.
    private func removeLogoFiles() {
        let names = (try? fileManager.contentsOfDirectory(atPath: eventDirectory.path)) ?? []
        for name in names where Self.isLogoFile(name) {
            try? fileManager.removeItem(at: eventDirectory.appendingPathComponent(name))
        }
    }

    static func isLogoFile(_ name: String) -> Bool {
        name == legacyLogoFileName || (name.hasPrefix("logo-") && name.hasSuffix(".png"))
    }

    // MARK: - Overlay

    /// The current Event's Overlay PNG, if it has one.
    var overlayURL: URL? {
        event.overlayFileName.map { eventDirectory.appendingPathComponent($0) }
    }

    func overlayImage() -> UIImage? {
        overlayURL.flatMap { UIImage(contentsOfFile: $0.path) }
    }

    /// Stores `pngData` as the current Event's Overlay.
    func setOverlay(pngData: Data) throws {
        let name = "overlay.png"
        try fileManager.createDirectory(at: eventDirectory, withIntermediateDirectories: true)
        try pngData.write(to: eventDirectory.appendingPathComponent(name), options: .atomic)
        event.overlayFileName = name
    }

    /// Validates `pngData` against the current Layout, then stores it. Nothing is saved on failure.
    func importOverlay(pngData: Data) throws {
        try OverlayTemplate.validate(pngData: pngData, canvas: collageLayout.canvasSize)
        try setOverlay(pngData: pngData)
    }

    func removeOverlay() {
        if let url = overlayURL { try? fileManager.removeItem(at: url) }
        event.overlayFileName = nil
    }

    /// Pixel size of the stored Overlay, if there is one.
    var overlayPixelSize: CGSize? {
        overlayURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.flatMap(OverlayTemplate.pixelSize(of:))
    }

    /// Switches the current Event's Collage Layout. An Overlay drawn for a different canvas size no
    /// longer fits, so it is removed. Returns true when that happened.
    @discardableResult
    func changeLayout(to layout: Layout) -> Bool {
        guard layout.id != event.layoutID else { return false }
        var removedOverlay = false
        if event.overlayFileName != nil, overlayPixelSize != layout.canvasSize {
            removeOverlay()
            removedOverlay = true
        }
        event.layoutID = layout.id
        return removedOverlay
    }

    @discardableResult
    func changeLayout(to preset: LayoutPreset) -> Bool { changeLayout(to: preset.layout) }

    // MARK: - Composites

    func saveComposite(jpegData: Data, preset: LayoutPreset, isTest: Bool = false) throws -> Composite {
        try saveComposite(jpegData: jpegData, layout: preset.layout, isTest: isTest)
    }

    /// Writes a rendered Composite (JPEG) into the current Event and returns it. A collage names the
    /// Composites its Original Shots came from.
    func saveComposite(jpegData: Data, layout: Layout, isTest: Bool = false, sourceCompositeIDs: [UUID] = []) throws -> Composite {
        let dir = isTest ? testSessionsDirectory : compositesDirectory
        let id = UUID()
        let url = dir.appendingPathComponent("\(id.uuidString).jpg")
        let composite = Composite(id: id, layoutID: layout.id, layoutName: layout.name, fileURL: url, isTest: isTest,
                                  sourceCompositeIDs: sourceCompositeIDs)
        do {
            if event.isProtected {
                guard case .composite(let scratch) = try sealItem(.composite(composite), body: .data(jpegData), in: dir) else {
                    throw MediaRecovery.RecoveryError.invalidRecord
                }
                if isTest { noteTestSession() }
                return scratch
            }
            try writeMedia(jpegData, at: url, metadata: composite, id: id)
            if isTest { noteTestSession() }
        } catch {
            reportSaveFailure(error, operation: "the Composite", event: event)
            throw error
        }
        contentRevision += 1
        return composite
    }

    /// The current Event's Composites, oldest first. Test Session Composites and Retaken Composites
    /// only when asked: every guest surface, the Remote and collage sources see neither.
    func composites(includingTests: Bool = false, includingRetaken: Bool = false) -> [Composite] {
        if event.isProtected {
            return unlockedItems(includingTests: includingTests).compactMap { if case .composite(let c) = $0 { c } else { nil } }
                .filter { includingRetaken || !$0.retaken }
                .sorted { $0.createdAt < $1.createdAt }
        }
        var dirs = [compositesDirectory]
        if includingTests { dirs.append(testSessionsDirectory) }
        let items: [Composite] = dirs.flatMap { dir in
            loadMetadata(in: dir, as: Composite.self, extensions: ["jpg"]).map { composite, folder in
                var c = composite
                c.fileURL = folder.appendingPathComponent(c.fileURL.lastPathComponent)
                return c
            }
        }
        return items.filter { includingRetaken || !$0.retaken }.sorted { $0.createdAt < $1.createdAt }
    }

    func deleteComposite(_ composite: Composite) {
        if event.isProtected { try? deleteSealedItem(id: composite.id); return }
        let dir = composite.fileURL.deletingLastPathComponent()
        try? deleteMedia(fileURL: composite.fileURL, metadataURL: dir.appendingPathComponent("\(composite.id.uuidString).json"))
    }

    func deleteGif(_ gif: Gif) {
        if event.isProtected { try? deleteSealedItem(id: gif.id); return }
        try? deleteMedia(fileURL: gif.fileURL,
                         metadataURL: gif.fileURL.deletingLastPathComponent().appendingPathComponent("\(gif.id.uuidString).json"))
    }

    func deleteGuestbookMessage(_ message: GuestbookMessage) {
        if event.isProtected { try? deleteSealedItem(id: message.id); return }
        try? deleteMedia(fileURL: message.fileURL,
                         metadataURL: message.fileURL.deletingLastPathComponent().appendingPathComponent("\(message.id.uuidString).json"))
    }

    /// Removes local media before the caller removes queue/email references. Restore metadata
    /// when media removal fails, so the gallery can still locate the captured output.
    func deleteMedia(fileURL: URL, metadataURL: URL, reportsFailure: Bool = true) throws {
        var metadata: Data?
        do {
            if fileManager.fileExists(atPath: metadataURL.path) {
                metadata = try Data(contentsOf: metadataURL)
                try fileManager.removeItem(at: metadataURL)
            }
            if fileManager.fileExists(atPath: fileURL.path) { try fileManager.removeItem(at: fileURL) }
        } catch {
            if let metadata, !fileManager.fileExists(atPath: metadataURL.path) {
                try? metadata.write(to: metadataURL, options: .atomic)
            }
            // A journaled deletion reports its own failure, with what a relaunch finishes.
            if reportsFailure { reportSaveFailure(error, operation: "the media deletion", event: event) }
            throw error
        }
        contentRevision += 1
    }

    // MARK: - GIF Sessions

    func saveGif(data: Data, style: GifStyle, isTest: Bool = false) throws -> Gif {
        let dir = isTest ? testSessionsDirectory : gifsDirectory
        let id = UUID()
        let url = dir.appendingPathComponent("\(id.uuidString).gif")
        let gif = Gif(id: id, style: style, fileURL: url, isTest: isTest)
        do {
            if event.isProtected {
                guard case .gif(let scratch) = try sealItem(.gif(gif), body: .data(data), in: dir) else {
                    throw MediaRecovery.RecoveryError.invalidRecord
                }
                return scratch
            }
            try writeMedia(data, at: url, metadata: gif, id: id)
        } catch {
            reportSaveFailure(error, operation: "the GIF", event: event)
            throw error
        }
        contentRevision += 1
        return gif
    }

    func gifs(includingTests: Bool = false) -> [Gif] {
        if event.isProtected {
            return unlockedItems(includingTests: includingTests).compactMap { if case .gif(let g) = $0 { g } else { nil } }
                .sorted { $0.createdAt < $1.createdAt }
        }
        var dirs = [gifsDirectory]
        if includingTests { dirs.append(testSessionsDirectory) }
        return dirs.flatMap { dir in
            loadMetadata(in: dir, as: Gif.self, extensions: ["gif"]).map { gif, folder in
                var saved = gif
                saved.fileURL = folder.appendingPathComponent(gif.fileURL.lastPathComponent)
                return saved
            }
        }.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: - Guestbook Messages

    /// Imports a just-recorded message, retaining the original until both media and metadata save.
    /// A missing source file (the fake recorder writes none) is recorded as-is.
    func importGuestbookMessage(_ message: GuestbookMessage) throws -> GuestbookMessage {
        let dir = message.isTest ? testSessionsDirectory : guestbookDirectory
        var stored = message
        let ext = message.fileURL.pathExtension.isEmpty ? "mov" : message.fileURL.pathExtension
        let destination = dir.appendingPathComponent("\(message.id.uuidString).\(ext)")
        if event.isProtected {
            do {
                var logical = message
                logical.fileURL = destination
                let body: SealedBody = fileManager.fileExists(atPath: message.fileURL.path) ? .file(message.fileURL) : .data(Data())
                guard case .message(let scratch) = try sealItem(.message(logical), body: body, in: dir) else {
                    throw MediaRecovery.RecoveryError.invalidRecord
                }
                return scratch
            } catch {
                reportSaveFailure(error, operation: "the Guestbook Message", event: event)
                throw error
            }
        }
        var copied = false
        do {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: message.fileURL.path), message.fileURL != destination {
                try fileManager.copyItem(at: message.fileURL, to: destination)
                copied = true
                stored.fileURL = destination
            }
            try writeMetadata(stored, named: message.id.uuidString, in: dir)
        } catch {
            if copied { try? fileManager.removeItem(at: destination) }
            reportSaveFailure(error, operation: "the Guestbook Message", event: event)
            throw error
        }
        if copied { try? fileManager.removeItem(at: message.fileURL) }
        contentRevision += 1
        return stored
    }

    /// The current Event's Guestbook Messages, oldest first.
    func guestbookMessages(includingTests: Bool = false) -> [GuestbookMessage] {
        if event.isProtected {
            return unlockedItems(includingTests: includingTests).compactMap { if case .message(let m) = $0 { m } else { nil } }
                .sorted { $0.recordedAt < $1.recordedAt }
        }
        var dirs = [guestbookDirectory]
        if includingTests { dirs.append(testSessionsDirectory) }
        let items: [GuestbookMessage] = dirs.flatMap { dir in
            loadMetadata(in: dir, as: GuestbookMessage.self, extensions: ["mov", "mp4"]).map { message, folder in
                var m = message
                let local = folder.appendingPathComponent(m.fileURL.lastPathComponent)
                m.fileURL = local
                return m
            }
        }
        return items.sorted { $0.recordedAt < $1.recordedAt }
    }

    // MARK: - Events

    /// Every Event on this iPad (including the current one), newest first.
    func allEvents() -> [Event] {
        let eventsDir = rootURL.appendingPathComponent("Events", isDirectory: true)
        let dirs = (try? fileManager.contentsOfDirectory(at: eventsDir, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap(Self.loadEvent(at:)).sorted { $0.createdAt > $1.createdAt }
    }

    /// Makes a fresh Event (default settings) the current one.
    @discardableResult
    func startNewEvent(named name: String) -> Event {
        let fresh = Event(name: name)
        event = fresh
        return fresh
    }

    /// Makes an existing Event current. Not one whose deletion a relaunch still has to finish: replay
    /// would delete its folder, with anything new in it.
    func switchToEvent(id: UUID) {
        guard !DeletionJournal(rootURL: rootURL).blocksDeletion(ofItem: DeletionJournal.eventEntryID(id)) else { return }
        guard let loaded = Self.loadEvent(at: Self.eventDirectory(root: rootURL, id: id)) else { return }
        event = loaded
    }

    /// Deletes a past Event and everything in it. The current Event can't be deleted.
    func deleteEvent(id: UUID) {
        guard id != event.id else { return }
        try? deletePastEvent(id: id)
    }

    /// The throwing variant lets Event deletion coordinate Print Queue references safely.
    func deletePastEvent(id: UUID) throws {
        guard id != event.id else { throw CocoaError(.fileWriteNoPermission) }
        try fileManager.removeItem(at: Self.eventDirectory(root: rootURL, id: id))
        contentRevision += 1
    }

    /// The folder holding everything for an Event (for size and export).
    func directory(forEvent id: UUID) -> URL { Self.eventDirectory(root: rootURL, id: id) }

    /// What the Events list shows for one Event. Test Session output is not counted.
    struct EventSummary: Hashable, Sendable {
        var bytesOnDisk: Int64
        var compositeCount: Int
        var guestbookMessageCount: Int
    }

    func summary(forEvent id: UUID) -> EventSummary {
        let dir = directory(forEvent: id)
        func count(_ folder: String) -> Int {
            let files = (try? fileManager.contentsOfDirectory(at: dir.appendingPathComponent(folder), includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "json" || $0.pathExtension == SealedFile.fileExtension }.count
        }
        return EventSummary(bytesOnDisk: Self.sizeOnDisk(of: dir, fileManager: fileManager),
                            compositeCount: count("Composites"), guestbookMessageCount: count("Guestbook"))
    }

    static func sizeOnDisk(of dir: URL, fileManager: FileManager) -> Int64 {
        guard let walker = fileManager.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Free space an export may use in temporary storage (`freeTemporarySpace`; tests replace it).
    @ObservationIgnored var availableExportSpace: () -> Int64? = EventStore.freeTemporarySpace

    /// Zips an Event's folder (Test Session output excluded) into a temporary file the share sheet
    /// can send, with its Original Shots renamed by Session and the card manifest
    /// (`OriginalsExport`). Refuses before writing anything when there isn't room.
    func exportArchive(forEvent id: UUID) throws -> URL {
        let source = directory(forEvent: id)
        guard fileManager.fileExists(atPath: source.path) else { throw CocoaError(.fileNoSuchFile) }
        try checkExportSpace(forEventDirectory: source)
        let name = allEvents().first { $0.id == id }?.name ?? "Event"
        let safeName = name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")

        let staging = fileManager.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        let staged = try stageExport(forEvent: id, named: safeName, in: staging)

        var coordinationError: NSError?
        var result: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator().coordinate(readingItemAt: staged, options: .forUploading, error: &coordinationError) { zipped in
            do {
                let out = fileManager.temporaryDirectory.appendingPathComponent("\(safeName)-\(UUID().uuidString.prefix(6)).zip")
                try fileManager.copyItem(at: zipped, to: out)
                result = .success(out)
            } catch {
                result = .failure(error)
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// Lays out an Event's export as `<staging>/<safeName>/` and returns that folder: a copy of the
    /// Event folder without Test Sessions, Retaken Composites, the Reel or the raw `Originals/<composite id>/`
    /// folders, plus `Originals/<session time> <layout>/`, `card-files.csv`, `README.txt` and `emails.csv`.
    func stageExport(forEvent id: UUID, named safeName: String, in staging: URL) throws -> URL {
        let source = directory(forEvent: id)
        let staged = staging.appendingPathComponent(safeName, isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        // A copy (an APFS clone) without TestSessions so the export holds only what guests made.
        try fileManager.copyItem(at: source, to: staged)
        try? fileManager.removeItem(at: staged.appendingPathComponent("TestSessions"))
        // The reel's song copies can be large; the reel's own settings aren't guest content either.
        try? fileManager.removeItem(at: staged.appendingPathComponent("Reel"))
        // The Logo lab's backdrops are the Operator's setup photos, not guest content.
        try? fileManager.removeItem(at: staged.appendingPathComponent(Self.logoBackdropsFolder))
        // Original Shots go back in below, by Session, and only for Composites still in the Event.
        try? fileManager.removeItem(at: staged.appendingPathComponent("Originals"))

        let compositesDir = source.appendingPathComponent("Composites", isDirectory: true)
        let listed = loadMetadata(in: compositesDir, as: Composite.self, extensions: ["jpg"]).map(\.0)
        // Retaken Composites stay on the device for the Operator; the host never gets them.
        for retaken in listed where retaken.retaken {
            let folder = staged.appendingPathComponent("Composites", isDirectory: true)
            for name in ["\(retaken.id.uuidString).json", retaken.fileURL.lastPathComponent] {
                let file = folder.appendingPathComponent(name)
                if fileManager.fileExists(atPath: file.path) { try fileManager.removeItem(at: file) }
            }
        }
        let sessions = listed
            .filter { !$0.isTest && !$0.retaken && fileManager.fileExists(atPath: compositesDir.appendingPathComponent($0.fileURL.lastPathComponent).path) }
            .map { (composite: $0, compositePath: "Composites/\($0.fileURL.lastPathComponent)",
                    originals: Self.plainOriginals(for: $0.id, inEventDirectory: source)) }
        let originals = OriginalsExport(sessions)
        for entry in originals.entries {
            let destination = staged.appendingPathComponent(entry.path)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: entry.source, to: destination)
        }
        try originals.writeManifest(into: staged)
        try writeEmailsCSV(forEvent: id, into: staged)
        return staged
    }

    // MARK: - Sessions offered

    /// Makes `preset` the big start button, dropping it from the extras.
    func setPrimarySession(_ preset: SessionPreset) {
        event.primarySession = preset
        event.extraSessions.removeAll { $0 == preset }
    }

    /// Adds or removes an extra Preset, keeping the extras in `SessionPreset.allCases` order.
    func setExtraSession(_ preset: SessionPreset, enabled: Bool) {
        var chosen = Set(event.extraSessions)
        if enabled { chosen.insert(preset) } else { chosen.remove(preset) }
        event.extraSessions = SessionPreset.allCases.filter { chosen.contains($0) && $0 != event.primarySession }
    }

    // MARK: - Operator PIN

    var operatorPIN: String {
        get { defaults.string(forKey: Self.pinDefaultsKey) ?? Self.defaultPIN }
        set { defaults.set(newValue, forKey: Self.pinDefaultsKey) }
    }

    // MARK: - Last Test Session

    /// When this Event last finished a photo Test Session. A plain time in the defaults, so a locked
    /// Protected Event knows too; its test photos stay sealed.
    var lastTestSession: Date? {
        guard let saved = defaults.dictionary(forKey: Self.lastTestSessionKey),
              saved["event"] as? String == event.id.uuidString else { return nil }
        return saved["time"] as? Date
    }

    private func noteTestSession() {
        defaults.set(["event": event.id.uuidString, "time": Date()] as [String: Any], forKey: Self.lastTestSessionKey)
    }

    // MARK: - Persistence

    private func persistCurrentEvent() {
        do {
            try fileManager.createDirectory(at: eventDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(event).write(to: eventDirectory.appendingPathComponent("event.json"), options: .atomic)
            try Data(event.id.uuidString.utf8).write(to: rootURL.appendingPathComponent("current-event-id"), options: .atomic)
        } catch {
            reportSaveFailure(error, operation: "the Event", event: event)
        }
    }

    static func loadEvent(at dir: URL) -> Event? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("event.json")) else { return nil }
        let decoder = JSONDecoder()
        return try? decoder.decode(Event.self, from: data)
    }

    private func writeMetadata<T: Encodable>(_ value: T, named name: String, in dir: URL) throws {
        let encoder = JSONEncoder()
        try encoder.encode(value).write(to: dir.appendingPathComponent("\(name).json"), options: .atomic)
    }

    /// A failed metadata write must not leave an unlisted media file behind.
    private func writeMedia<T: Encodable>(_ data: Data, at url: URL, metadata: T, id: UUID) throws {
        let dir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        do {
            try writeMetadata(metadata, named: id.uuidString, in: dir)
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
    }

    /// Emergency copies stay under the store root so persisted Print Queue paths survive reload.
    /// If the whole root is unwritable, a temporary fallback is retained but cannot be queued.
    /// New rescue envelopes preserve provenance; the inventory also accepts older model JSON.
    func recoverComposite(jpegData: Data, layout: Layout, isTest: Bool, event: Event, sourceCompositeIDs: [UUID] = [],
                          reason: String = "The Event Composite save failed.") throws -> Composite {
        let id = UUID()
        let original = Composite(id: id, layoutID: layout.id, layoutName: layout.name,
                                 fileURL: URL(fileURLWithPath: "\(id).jpg"), isTest: isTest, sourceCompositeIDs: sourceCompositeIDs)
        guard case .composite(let saved) = try recovery.rescue(.composite(original), event: event, reason: reason, data: jpegData,
                                                               sealingKey: try sealingKey(for: event)) else {
            throw MediaRecovery.RecoveryError.invalidRecord
        }
        if event.isProtected { SealedMediaCache.shared.insert(jpegData, for: saved.fileURL) }
        contentRevision += 1
        return saved
    }

    func recoverGif(data: Data, style: GifStyle, isTest: Bool, event: Event,
                    reason: String = "The Event GIF save failed.") throws -> Gif {
        let id = UUID()
        let original = Gif(id: id, style: style, fileURL: URL(fileURLWithPath: "\(id).gif"), isTest: isTest)
        guard case .gif(let saved) = try recovery.rescue(.gif(original), event: event, reason: reason, data: data,
                                                         sealingKey: try sealingKey(for: event)) else {
            throw MediaRecovery.RecoveryError.invalidRecord
        }
        contentRevision += 1
        return saved
    }

    /// Preserve the recorder file until the rescue file and its context are both durable.
    func recoverGuestbookMessage(_ message: GuestbookMessage, event: Event, reason: String) throws -> GuestbookMessage {
        guard case .message(let saved) = try recovery.rescue(.message(message), event: event, reason: reason,
                                                             sealingKey: try sealingKey(for: event)) else {
            throw MediaRecovery.RecoveryError.invalidRecord
        }
        // Temporary rescue still has a complete inventory, but can be purged by iPadOS.
        // Keep the recorder source as an additional copy in that case.
        if isDurableMedia(at: saved.fileURL) { try? fileManager.removeItem(at: message.fileURL) }
        contentRevision += 1
        return saved
    }

    func recoveryRecords() -> [MediaRecovery.Record] {
        recoveryInventory().records
    }

    func recoveryInventory() -> MediaRecovery.Inventory {
        _ = contentRevision
        return recovery.inventory(events: allEvents())
    }

    /// Copy back into the original Event without changing the active booth Event. A Protected
    /// Event's sealed rescue copy goes back as it is and returns nil (its model is sealed).
    @discardableResult
    func reimportRecovery(_ record: MediaRecovery.Record) throws -> MediaRecovery.Payload? {
        do {
            if record.sealedFolder != nil {
                try recovery.reimportSealed(record, events: allEvents())
                if record.eventID == event.id { syncUnlockedCache() }
                contentRevision += 1
                return nil
            }
            let payload = try recovery.reimport(record, events: allEvents())
            contentRevision += 1
            return payload
        } catch {
            let original = allEvents().first { $0.id == record.eventID }
                ?? Event(id: record.eventID, name: record.eventName ?? "Missing Event")
            reportSaveFailure(error, operation: "the recovered capture", event: original)
            throw error
        }
    }

    func isDurableMedia(at url: URL) -> Bool {
        StoragePath.isWithin(url, rootURL, resolvingSymlinks: true)
            && !StoragePath.isWithin(url, recovery.temporaryRootURL, resolvingSymlinks: true)
    }

    private func loadMetadata<T: Decodable>(in dir: URL, as type: T.Type, extensions: Set<String>) -> [(T, URL)] {
        let files = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let path = object["fileURL"] as? String, let fileURL = URL(string: path),
                  extensions.contains(fileURL.pathExtension.lowercased()),
                  let value = try? decoder.decode(T.self, from: data) else { return nil }
            return (value, dir)
        }
    }
}
