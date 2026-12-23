import Foundation
import Network
import UIKit

/// `-remoteDemoBooth`: a booth on fake devices inside the Remote's own process, listening on
/// loopback with a pairing kept in memory and never advertised. UI tests drive every Remote action
/// against it over real TLS on one simulator; it stands in for a second device.
///
/// It opens with three Prints: the first failed (holding the line), two waiting behind it. Each
/// sheet takes 30 s, so a retried Print is still printing while the test looks at it. Its Gallery
/// also holds a GIF, a Guestbook Message (no movie, as the fake recorder makes) and a Test Session
/// Composite that a Remote must never see.
@MainActor
final class RemoteDemoBooth {
    let env: AppEnvironment
    var pairing: BoothPairing { env.boothPairing.pairing }

    init() {
        let fakes = FakeDevices()
        fakes.recorder.requiresCaptureCard = false
        fakes.printer.printDuration = .seconds(30)
        let root = KioskLaunch.storage.temporaryURL.appendingPathComponent("RemoteDemoBooth-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: KioskLaunch.storage.defaults(named: "RemoteDemoBooth"),
                               defaultEventName: "Demo Party")
        store.event.printingEnabled = true
        // Sessions started from the Remote stay out of the simulator's Photos library.
        store.event.saveToPhotos = false
        env = AppEnvironment(usesFakeDevices: true, camera: fakes.camera, preview: fakes.preview, recorder: fakes.recorder,
                             printer: fakes.printer, store: store, fakes: fakes,
                             pocCamera: CameraController(), pocHDMI: HDMICapture(), pocGIF: GIFMaker(),
                             printQueueURL: root.appendingPathComponent("print-queue.json"),
                             pairingSecrets: InMemorySecretStore(), advertisesRemote: false)
        env.boothPairing.rename("Demo booth")
        seedPrints(fakes.printer)
        seedGallery()
    }

    /// `-remoteDemoProtected`: the demo Protected Event's password, a test value for UI tests only.
    static let protectedPassword = "demo-party-password"

    /// Starts the booth and, once it's listening, shows it to the Remote's discovery.
    func start(publishingTo discovery: BoothDiscovery) async {
        if KioskLaunch.remoteDemoProtected { await startProtectedEvent() }
        await env.start()
        while env.remoteServer.port == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if let port = env.remoteServer.port.flatMap(NWEndpoint.Port.init(rawValue:)) {
            discovery.publish(pairing.boothID, at: .hostPort(host: "127.0.0.1", port: port))
        }
    }

    func stop() {
        env.shutDown()
        try? FileManager.default.removeItem(at: env.store.rootURL)
    }

    /// Switches to a locked Protected Event holding two sealed Composites and a GIF, as a booth
    /// relaunched mid-party would be. Few PBKDF2 rounds: it's a demo.
    private func startProtectedEvent() async {
        let store = env.store
        store.vaultIterations = 1_000
        guard (try? await store.startProtectedEvent(named: "Secret Wedding", password: Self.protectedPassword)) != nil else { return }
        store.event.printingEnabled = true
        for variant in [1, 2] {
            _ = try? store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1200, height: 800), variant: variant),
                                         layout: store.singleLayout)
        }
        let frames = (0..<4).compactMap { PartyScene.image(size: CGSize(width: 480, height: 480), time: Double($0) * 0.4, lit: true, variant: 3)?.cgImage }
        if let gif = GifEncoder.encode(frames, style: .boomerang) { _ = try? store.saveGif(data: gif, style: .boomerang) }
        // Saving left plaintext copies in the Session scratch, as a Session would; it ends here.
        store.clearSessionScratch()
    }

    private func seedPrints(_ printer: FakePhotoPrinter) {
        let shot = PartyScene.image(size: CGSize(width: 1500, height: 1000), time: 1.3, lit: true, variant: 1)
        guard let shot, let jpeg = shot.jpegData(compressionQuality: 0.8) else { return }
        // Three failed sheets fail the first Print; the two behind it wait.
        printer.sheetsToFail = 3
        var newest: Composite?
        for copies in [1, 2, 1] {
            if let composite = try? env.store.saveComposite(jpegData: jpeg, layout: env.store.singleLayout) {
                env.printQueue.enqueue(composite, copies: copies)
                newest = composite
            }
        }
        // The newest one was uploaded for a QR code on Review, so the Gallery's QR code page has a link.
        if let newest { _ = try? env.store.recordShareURL(FakePhotoUploader.sampleURL, for: newest) }
    }

    private func seedGallery() {
        // `-remoteDemoGallery <n>`: enough Composites that the Remote's Gallery pages as it scrolls.
        if KioskLaunch.remoteDemoGalleryExtras > 0 {
            let shots = (1...4).map { PartyScene.shotJPEG(size: CGSize(width: 600, height: 400), variant: $0) }
            for index in 0..<KioskLaunch.remoteDemoGalleryExtras {
                _ = try? env.store.saveComposite(jpegData: shots[index % shots.count], layout: env.store.singleLayout)
            }
        }
        let frames = (0..<4).compactMap { PartyScene.image(size: CGSize(width: 480, height: 480), time: Double($0) * 0.4, lit: true, variant: 2)?.cgImage }
        if let gif = GifEncoder.encode(frames, style: .boomerang) { _ = try? env.store.saveGif(data: gif, style: .boomerang) }
        let movie = KioskLaunch.storage.temporaryURL.appendingPathComponent("RemoteDemoBooth-\(UUID().uuidString).mov")
        _ = try? env.store.importGuestbookMessage(GuestbookMessage(fileURL: movie, duration: 12))
        _ = try? env.store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1200, height: 800), variant: 4),
                                         layout: env.store.singleLayout, isTest: true)
    }

    /// `-screen` previews of the Remote's Gallery, which never connect: what this booth lists.
    static func sampleMedia(now: Date = Date()) -> RemoteMediaPage {
        let items = [
            RemoteMediaItem(id: UUID(), kind: .composite, createdAt: now.addingTimeInterval(-60), layoutName: "Photo strip",
                            canFetchFullSize: true, canReprint: true, shareURL: FakePhotoUploader.sampleURL),
            RemoteMediaItem(id: UUID(), kind: .gif, createdAt: now.addingTimeInterval(-300), layoutName: nil,
                            canFetchFullSize: true, canReprint: false),
            RemoteMediaItem(id: UUID(), kind: .message, createdAt: now.addingTimeInterval(-900), layoutName: nil,
                            canFetchFullSize: false, canReprint: false),
            RemoteMediaItem(id: UUID(), kind: .composite, createdAt: now.addingTimeInterval(-1800), layoutName: "Single",
                            canFetchFullSize: true, canReprint: true, canUploadForQRCode: true),
        ]
        return RemoteMediaPage(page: 0, pageSize: 30, items: items, total: items.count)
    }

    /// `-screen remoteEventSetup`: a fresh Event's setup with the built-in Layouts, as a new booth has.
    @MainActor
    static func sampleEventSetup() -> RemoteEventSetupForm {
        let root = KioskLaunch.storage.temporaryURL.appendingPathComponent("RemoteEventSetupPreview-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: KioskLaunch.storage.defaults(named: "RemoteEventSetupPreview"),
                               defaultEventName: "Jess's 30th")
        store.event.printingEnabled = true
        store.event.extraSessions = [.boomerang, .message]
        let form = store.remoteEventSetupForm
        try? FileManager.default.removeItem(at: root)
        return form
    }
}
