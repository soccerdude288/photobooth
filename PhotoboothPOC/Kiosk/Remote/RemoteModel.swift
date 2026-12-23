import Foundation
import Observation
import UIKit

/// The app in Remote role: this phone's pairings, which booths are on the network, the booth
/// being looked at and its link. Nothing runs in the background.
@Observable
@MainActor
final class RemoteModel {
    let pairings: RemotePairingsStore
    let discovery: BoothDiscovery
    /// The booth open on screen, and its link.
    private(set) var link: BoothLink?
    /// What booths call this phone.
    var deviceName: String {
        didSet { names.set(deviceName) }
    }
    /// "Use as booth" (set by `AppShell`).
    @ObservationIgnored var onUseAsBooth: () -> Void = {}

    @ObservationIgnored private let names: RemoteDeviceName
    @ObservationIgnored private let timing: BoothLink.Timing
    @ObservationIgnored private var isActive = false
    /// A `-screen` preview: pinned to sample state, nothing browses or connects.
    @ObservationIgnored private var isPreview = false
    /// `-remoteDemoBooth`: the in-app booth this Remote is paired with.
    @ObservationIgnored private var demoBooth: RemoteDemoBooth?
    /// UI tests inspect the in-app booth's actual Gallery; real Remotes never have this environment.
    var demoEnvironment: AppEnvironment? { demoBooth?.env }
    /// `-screen remoteGallery…`: the Gallery opens at once and lists sample items, never the link's.
    @ObservationIgnored private(set) var previewGallery: RemoteGalleryPreviewSource?
    /// `-screen remoteGalleryViewer`: the Gallery also opens its first item.
    @ObservationIgnored private(set) var previewOpensViewer = false
    /// `-screen remoteEventSetup`: the booth opens on its Event setup, with a sample setup.
    @ObservationIgnored private(set) var previewOpensSetup = false
    /// `-screen remoteLive`: the booth opens on its Live screen, with a sample frame.
    @ObservationIgnored private(set) var previewOpensLive = false

    /// Where the open booth's Gallery comes from.
    func gallerySource(for link: BoothLink) -> any RemoteGallerySource { previewGallery ?? link }

    init(secrets: any SecretStore, defaults: UserDefaults, discovery: BoothDiscovery? = nil,
         deviceModel: String = "iPhone", timing: BoothLink.Timing = BoothLink.Timing()) {
        pairings = RemotePairingsStore(store: secrets)
        self.discovery = discovery ?? BoothDiscovery()
        names = RemoteDeviceName(defaults: defaults, model: deviceModel)
        deviceName = names.current
        self.timing = timing
    }

    /// The Remote for this launch: the real Keychain, except in previews and tests.
    static func forLaunch() -> RemoteModel {
        let isPreview = KioskLaunch.screen != nil || KioskLaunch.isHostingUnitTests || KioskLaunch.remoteDemoBooth
        // Previews and the demo booth publish their booths by hand; a browser would wipe them.
        let model = RemoteModel(secrets: isPreview ? InMemorySecretStore() : KeychainSecretStore(),
                                defaults: isPreview ? KioskLaunch.storage.defaults(named: "KioskPreview") : KioskLaunch.storage.defaults,
                                discovery: BoothDiscovery(browses: !isPreview),
                                deviceModel: UIDevice.current.model)
        // A full-size file from a Gallery viewer open when the app was last killed.
        if !KioskLaunch.isHostingUnitTests { RemoteDownload.removeLeftovers() }
        if let screen = KioskLaunch.screen, screen.isRemote {
            model.applyScreenPreview(screen)
        } else if KioskLaunch.remoteDemoBooth {
            let demo = RemoteDemoBooth()
            model.demoBooth = demo
            model.pair(code: RemotePairingLink.url(for: demo.pairing).absoluteString)
            Task { await demo.start(publishingTo: model.discovery) }
        }
        return model
    }

    /// The Remote is on screen (true) or went to the background (false).
    func setActive(_ active: Bool) {
        guard active != isActive, !isPreview else { return }
        isActive = active
        if active {
            discovery.start()
            link?.start()
        } else {
            link?.stop()
            discovery.stop()
        }
    }

    /// Leaving Remote role.
    func stop() {
        setActive(false)
        link = nil
        demoBooth?.stop()
        demoBooth = nil
    }

    // MARK: - Booths

    var openBoothID: UUID? { link?.pairing.boothID }

    func open(_ boothID: UUID) {
        guard openBoothID != boothID, let pairing = pairings.pairing(for: boothID) else { return }
        link?.stop()
        let link = BoothLink(pairing: pairing, discovery: discovery, deviceName: { [weak self] in self?.names.current ?? "Remote" },
                             timing: timing)
        self.link = link
        if isActive { link.start() }
    }

    func close() {
        link?.stop()
        link = nil
    }

    func isFound(_ boothID: UUID) -> Bool { discovery.found[boothID] != nil }

    /// A scanned or pasted pairing code. Rescanning a booth replaces its pairing, and an open link
    /// to it starts over with the new key.
    @discardableResult
    func pair(code: String) -> Result<BoothPairing, RemotePairingLink.ParseError> {
        let result = RemotePairingLink.pairing(from: code.trimmingCharacters(in: .whitespacesAndNewlines))
        guard case .success(let pairing) = result else { return result }
        pairings.add(pairing)
        if openBoothID == pairing.boothID {
            close()
            open(pairing.boothID)
        }
        return result
    }

    func forget(_ boothID: UUID) {
        if openBoothID == boothID { close() }
        pairings.remove(boothID)
    }
}

// MARK: - Screen previews (-screen)

extension RemoteModel {
    /// Pins the Remote to sample booths and a fixed snapshot, for `scripts/screenshots.sh`.
    func applyScreenPreview(_ screen: ScreenPreview) {
        isPreview = true
        let ballroom = BoothPairing.generate(boothID: UUID(uuidString: "0B5E1C2A-6A43-4C9E-9D1B-3F8E2A7C5D01")!, name: "Ballroom booth")
        let patio = BoothPairing.generate(boothID: UUID(uuidString: "0B5E1C2A-6A43-4C9E-9D1B-3F8E2A7C5D02")!, name: "Patio booth")
        pairings.add(ballroom)
        pairings.add(patio)
        discovery.publish(ballroom.boothID, at: .hostPort(host: "127.0.0.1", port: 9))
        switch screen {
        case .remoteDashboard:
            open(ballroom.boothID)
            link?.showPreview(.sample(boothName: ballroom.name), phase: .connected, lastMessageAt: Date())
        case .remoteLost:
            open(ballroom.boothID)
            link?.showPreview(.sample(boothName: ballroom.name), phase: .waiting(.notOnBoothWiFi),
                              lastMessageAt: Date().addingTimeInterval(-25))
        case .remoteEventSetup, .remoteLive:
            previewGallery = RemoteGalleryPreviewSource(locked: false)
            previewOpensSetup = screen == .remoteEventSetup
            previewOpensLive = screen == .remoteLive
            open(ballroom.boothID)
            link?.showPreview(.sample(boothName: ballroom.name), phase: .connected, lastMessageAt: Date())
        case .remoteGallery, .remoteGalleryLocked, .remoteGalleryViewer:
            previewGallery = RemoteGalleryPreviewSource(locked: screen == .remoteGalleryLocked)
            previewOpensViewer = screen == .remoteGalleryViewer
            open(ballroom.boothID)
            link?.showPreview(.sample(boothName: ballroom.name), phase: .connected, lastMessageAt: Date())
        default:
            break
        }
    }
}

extension BoothSnapshot {
    /// A busy booth for previews: paper running low, one Print failed and holding the line.
    static func sample(boothName: String) -> BoothSnapshot {
        let health = DeviceHealth(
            cameraBatteryPercent: 64, cameraCardShotsRemaining: 412, mainCameraConnection: .connected, cameraModel: "ILCE-7M4",
            paperRemaining: 3, inkRemaining: 0.2, printQueueFailing: true, printQueuePending: 2,
            deviceStorageFreeBytes: 48_000_000_000, deviceStorageTotalBytes: 256_000_000_000,
            deviceBatteryLevel: 0.82, deviceCharging: true)
        let reasons = StatusRules.reasons(for: health, printingEnabled: true)
        let at = Date().addingTimeInterval(-6 * 60)
        func row(_ status: Print.Status, position: Int, wait: Int, minutesAgo: Double, label: String, copies: Int = 1) -> PrintRow {
            PrintRow(id: UUID(), status: status, copies: copies, position: position, estimatedWaitSeconds: wait,
                     sessionAt: at.addingTimeInterval(-minutesAgo * 60), label: label, isTest: false, sentToPrinter: false,
                     canRetry: { if case .failed = status { return true }; return false }(),
                     canCancel: status != .printing)
        }
        return BoothSnapshot(
            boothName: boothName, appVersion: RemoteHost.bundleVersion, eventName: "Jess's Party",
            offeredPresets: [.collage, .boomerang, .message], sessionCount: 47, printingEnabled: true,
            health: health, level: reasons.first?.level ?? .green, reason: reasons.first?.message, mode: .guest,
            now: Now(screen: "countdown", session: .photo, preset: .collage, isTest: false, shot: 2),
            queue: Queue(isPaused: false, prints: [
                row(.failed(reason: "The printer stopped responding"), position: 1, wait: 45, minutesAgo: 4, label: "Photo strip"),
                row(.waiting, position: 2, wait: 135, minutesAgo: 2, label: "Photo strip", copies: 2),
                row(.waiting, position: 3, wait: 180, minutesAgo: 1, label: "Single photo"),
            ]),
            sessionBlocker: .sessionInProgress,
            finishAction: .cancel, scareArmed: true)
    }
}
