import Combine
import Foundation
import Observation

/// The real Main Camera: wraps the POC's `CameraController` (Sony PC Remote over USB) without
/// changing its PTP sequence. Battery, dial mode and save destination come from the controller's
/// latest settings reply, so they refresh whenever it reads the settings (no extra PTP traffic).
/// Card space and temperature aren't reported by the A7 III and stay nil/false.
///
/// Shots are returned without saving originals to Photos. SessionFlow saves the accepted
/// Composite according to the Event setting and Test Session policy.
@Observable
@MainActor
final class SonyMainCamera: MainCamera {
    private(set) var connection: CameraConnection = .gone
    private(set) var displayName: String?
    private(set) var batteryPercent: Int? = nil
    private(set) var cardShotsRemaining: Int? = nil
    private(set) var isOverheating = false
    private(set) var dialMode: DialMode? = nil
    private(set) var savesToCard: Bool? = nil
    private(set) var singleShotDrive: Bool? = nil
    /// Read live from UserDefaults `shutterLeadMs` (Camera Profile → Shutter timing).
    var shutterLead: Duration { ShutterTiming.lead(in: defaults) }
    /// Read live from UserDefaults `shutterReleaseDelayMs` (Camera Profile → Shutter timing).
    var shutterReleaseDelay: Duration { ShutterTiming.releaseDelay(in: defaults) }

    @ObservationIgnored let controller: CameraController
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()

    /// Longest wait for a Shot (the POC itself gives up after ~35 s without an image).
    @ObservationIgnored var shotTimeout: Duration = .seconds(45)
    /// The focus mode set on the body ("AF-C", "AF-S", …), nil until read.
    private(set) var focusModeName: String?

    init(controller: CameraController, defaults: UserDefaults = KioskLaunch.storage.defaults) {
        self.controller = controller
        self.defaults = defaults
        controller.$isReady
            .combineLatest(controller.$cameraName)
            .sink { [weak self] ready, name in
                MainActor.assumeIsolated {
                    self?.displayName = name
                    self?.connection = ready ? .connected : (name != nil ? .reconnecting : .gone)
                }
            }
            .store(in: &cancellables)
        controller.$focusMode
            .sink { [weak self] mode in
                MainActor.assumeIsolated { self?.focusModeName = mode.map(Self.focusModeName) }
            }
            .store(in: &cancellables)
        // Nil while disconnected, so nothing stale is shown (or warned about) for a camera that's gone.
        controller.$lastProps
            .combineLatest(controller.$isReady)
            .sink { [weak self] props, ready in
                MainActor.assumeIsolated { self?.update(ready ? props.map(Self.readings(fromProps:)) : nil) }
            }
            .store(in: &cancellables)
    }

    struct Readings: Equatable {
        var batteryPercent: Int?
        var dialMode: DialMode?
        var savesToCard: Bool?
        var singleShotDrive: Bool?
    }

    /// Battery (`0xD218`), dial (`0x500E`), Still Img Save Dest (`0xD222`) and drive mode (`0x5013`)
    /// from a GetAllDevicePropData reply. Each is nil when the body doesn't report it.
    nonisolated static func readings(fromProps blob: Data) -> Readings {
        let table = SonyPropertyAudit.parse(blob)
        return Readings(
            batteryPercent: table[0xD218].flatMap { batteryPercent($0.current) },
            dialMode: table[0x500E]?.current.raw.map(dialMode),
            savesToCard: table[0xD222]?.current.raw.flatMap(savesToCard),
            singleShotDrive: table[0x5013]?.current.raw.map(singleShotDrive))
    }

    /// PTP ExposureProgramMode. Sony's own codes (auto, scene, movie) read as `.other`.
    nonisolated static func dialMode(_ raw: UInt64) -> DialMode {
        switch raw {
        case 0x1: return .manual
        case 0x2: return .program
        case 0x3: return .aperturePriority
        case 0x4: return .shutterPriority
        default: return .other
        }
    }

    /// libgphoto2: `0x01` "sdram" (PC only), `0x10` "card", `0x11` "card+sdram" (PC+Camera).
    nonisolated static func savesToCard(_ raw: UInt64) -> Bool? {
        switch raw {
        case 0x10, 0x11: return true
        case 0x01: return false
        default: return nil
        }
    }

    /// StillCaptureMode: `0x0001` is Single. Every other code is a continuous, self-timer or bracket
    /// mode, which fires a burst (or waits) for the 1 s full-press `CameraController` holds.
    nonisolated static func singleShotDrive(_ raw: UInt64) -> Bool { raw == 0x0001 }

    private nonisolated static func batteryPercent(_ value: SonyPropertyAudit.Value) -> Int? {
        guard case .integer(let v, let bytes, let signed) = value else { return nil }
        let shift = UInt64(64 - bytes * 8)
        let percent = signed ? Int(Int64(bitPattern: v << shift) >> Int64(shift)) : Int(clamping: v)
        return (0...100).contains(percent) ? percent : nil
    }

    /// Assigns only what changed: the controller re-reads the settings every 50–100 ms during a Shot.
    private func update(_ readings: Readings?) {
        let r = readings ?? Readings()
        if batteryPercent != r.batteryPercent { batteryPercent = r.batteryPercent }
        if dialMode != r.dialMode { dialMode = r.dialMode }
        if savesToCard != r.savesToCard { savesToCard = r.savesToCard }
        if singleShotDrive != r.singleShotDrive { singleShotDrive = r.singleShotDrive }
    }

    static func focusModeName(_ mode: UInt64) -> String {
        switch mode {
        case 0x0001: return "Manual"
        case 0x0002: return "AF-S"
        case 0x8004: return "AF-C"
        case 0x8005: return "AF-A"
        case 0x8006: return "DMF"
        default: return String(format: "0x%X", mode)
        }
    }

    func takeShot() async throws -> Shot {
        guard connection == .connected else { throw KioskError.cameraUnavailable }
        let countBefore = controller.photoCount
        controller.takePhoto(saveToPhotos: false)
        // takePhoto() is silently ignored when the camera is busy or not ready.
        guard controller.isCapturing else { throw KioskError.shotFailed("camera busy") }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: shotTimeout)
        while controller.isCapturing {
            // A disconnect resets the controller (isCapturing goes false, isReady false).
            guard controller.isReady else { throw KioskError.cameraUnavailable }
            guard clock.now < deadline else { throw KioskError.shotFailed("timed out") }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard controller.isReady else { throw KioskError.cameraUnavailable }
        guard controller.photoCount > countBefore, let data = controller.lastPhotoData else {
            throw KioskError.shotFailed("no image arrived")
        }
        let cardFilename = controller.lastPhotoInfo.flatMap(SonyPropertyAudit.filename(fromObjectInfo:))
        return Shot(imageData: data, cardFilename: cardFilename)
    }

    func prepareShot() { controller.beginFocus() }
    func cancelPreparedShot() { controller.endFocus() }
    func refocus() { controller.refocus() }

    /// From `CameraController.shutterPressedAt`, set just before its full-press PTP command. Follows
    /// the published value (no polling), so it returns within a main-actor hop of the press.
    func shutterPressed(within timeout: Duration) async -> Duration? {
        let since = ContinuousClock.now
        guard controller.isReady else { return nil }
        let controller = self.controller
        return await withTaskGroup(of: Duration?.self) { group in
            group.addTask { @MainActor in
                // @Published sends the current value on subscribing, then each new value (on willSet).
                let pressed = controller.$shutterPressedAt
                    .compactMap { $0 }
                    .filter { $0 >= since }
                    .map { Optional(since.duration(to: $0)) }
                let dropped = controller.$isReady.filter { !$0 }.map { _ in Duration?.none }
                for await moment in pressed.merge(with: dropped).values { return moment }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    func apply(_ profile: CameraProfile) async {
        // TODO(camera-profile-slice): CameraController doesn't expose property writes yet
        // (ISO, shutter, aperture, white balance, focus mode). Needs a wrapper-side PTP path.
    }
}
