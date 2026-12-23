import Foundation
import UIKit

/// What this kind of device can do, where runtime discovery can't tell "unplugged" from "impossible".
enum DeviceCapabilities {
    /// A Capture Card (a UVC external camera) can be plugged in. Apple supports UVC on iPadOS only,
    /// so this is the app's one `userInterfaceIdiom` check; layout follows size, never idiom.
    @MainActor static var supportsExternalCameras: Bool { UIDevice.current.userInterfaceIdiom == .pad }
}

/// A plain snapshot of every device's state: the input to `StatusRules.level(for:)` and the
/// Operator's Status dashboard. Built by `AppEnvironment.deviceHealth`.
/// `Codable` so the booth can send it to a Remote in its state snapshot.
struct DeviceHealth: Codable, Hashable, Sendable {
    /// When this snapshot was taken (lets rules compute how long something has been down).
    var takenAt: Date

    // Main Camera
    var camera: CameraConnection
    /// When the Main Camera stopped being `.connected`, nil while connected.
    var cameraUnavailableSince: Date?
    var cameraBatteryPercent: Int?
    /// Exposure mode on the Main Camera's dial, nil when unknown (or a booth on an older app).
    var cameraDialMode: DialMode?
    /// The Main Camera also saves each Shot to its card (Still Img Save Dest at PC+Camera), nil
    /// when unknown (or a booth on an older app).
    var cameraSavesToCard: Bool?
    /// The Main Camera's drive mode is Single, nil when unknown (or a booth on an older app).
    var cameraSingleShotDrive: Bool?
    var cameraCardShotsRemaining: Int?
    var cameraOverheating: Bool
    var fallbackCameraInUse: Bool
    /// The Operator chose the front camera (rather than it taking over because the Main Camera is gone).
    var fallbackCameraForced: Bool
    /// The Main Camera's own connection, even while the front camera is in use; nil when unknown
    /// (a booth on an older app), in which case `camera` stands in.
    var mainCameraConnection: CameraConnection?
    /// The Main Camera's model name ("ILCE-7M4"), nil when unknown.
    var cameraModel: String?
    /// The Main Camera's focus mode ("AF-C", "AF-S", …), nil when unknown (or a booth on an older app).
    var cameraFocusMode: String?

    // Preview / Capture Card
    var previewSource: PreviewSourceKind
    /// False where a Capture Card can't work at all (`DeviceCapabilities.supportsExternalCameras`).
    var supportsCaptureCard: Bool
    var captureCardConnected: Bool
    var guestbookAvailable: Bool
    /// The last Guestbook Message recorded no sound; nil when unknown (or a booth on an older app).
    var guestbookLastMessageSilent: Bool?

    // Printer and Print Queue
    var printerStatus: PrinterStatus
    var paperRemaining: Int?
    var paperCapacity: Int
    /// 0...1
    var inkRemaining: Double?
    var printQueueFailing: Bool
    /// Prints waiting or printing.
    var printQueuePending: Int
    /// The Operator paused the Print Queue.
    var printQueuePaused: Bool
    /// Prints of a Protected Event that wait for it to be unlocked (queued before a restart).
    /// Optional so snapshots from older booths still decode.
    var printQueueLocked: Int?

    /// Failed durable writes require attention even when printing is disabled.
    var storageError: String?
    var printQueuePersistenceError: String?

    // This device
    var deviceStorageFreeBytes: Int64?
    var deviceStorageTotalBytes: Int64?
    /// 0...1, nil when unknown (simulator).
    var deviceBatteryLevel: Double?
    var deviceCharging: Bool

    init(
        takenAt: Date = Date(),
        camera: CameraConnection = .connected,
        cameraUnavailableSince: Date? = nil,
        cameraBatteryPercent: Int? = nil,
        cameraDialMode: DialMode? = nil,
        cameraSavesToCard: Bool? = nil,
        cameraSingleShotDrive: Bool? = nil,
        cameraCardShotsRemaining: Int? = nil,
        cameraOverheating: Bool = false,
        fallbackCameraInUse: Bool = false,
        fallbackCameraForced: Bool = false,
        mainCameraConnection: CameraConnection? = nil,
        cameraModel: String? = nil,
        cameraFocusMode: String? = nil,
        previewSource: PreviewSourceKind = .captureCard,
        supportsCaptureCard: Bool = true,
        captureCardConnected: Bool = true,
        guestbookAvailable: Bool = true,
        guestbookLastMessageSilent: Bool? = nil,
        printerStatus: PrinterStatus = .ready,
        paperRemaining: Int? = 18,
        paperCapacity: Int = 18,
        inkRemaining: Double? = 1,
        printQueueFailing: Bool = false,
        printQueuePending: Int = 0,
        printQueuePaused: Bool = false,
        printQueueLocked: Int? = nil,
        storageError: String? = nil,
        printQueuePersistenceError: String? = nil,
        deviceStorageFreeBytes: Int64? = nil,
        deviceStorageTotalBytes: Int64? = nil,
        deviceBatteryLevel: Double? = nil,
        deviceCharging: Bool = false
    ) {
        self.takenAt = takenAt
        self.camera = camera
        self.cameraUnavailableSince = cameraUnavailableSince
        self.cameraBatteryPercent = cameraBatteryPercent
        self.cameraDialMode = cameraDialMode
        self.cameraSavesToCard = cameraSavesToCard
        self.cameraSingleShotDrive = cameraSingleShotDrive
        self.cameraCardShotsRemaining = cameraCardShotsRemaining
        self.cameraOverheating = cameraOverheating
        self.fallbackCameraInUse = fallbackCameraInUse
        self.fallbackCameraForced = fallbackCameraForced
        self.mainCameraConnection = mainCameraConnection
        self.cameraModel = cameraModel
        self.cameraFocusMode = cameraFocusMode
        self.previewSource = previewSource
        self.supportsCaptureCard = supportsCaptureCard
        self.captureCardConnected = captureCardConnected
        self.guestbookAvailable = guestbookAvailable
        self.guestbookLastMessageSilent = guestbookLastMessageSilent
        self.printerStatus = printerStatus
        self.paperRemaining = paperRemaining
        self.paperCapacity = paperCapacity
        self.inkRemaining = inkRemaining
        self.printQueueFailing = printQueueFailing
        self.printQueuePending = printQueuePending
        self.printQueuePaused = printQueuePaused
        self.printQueueLocked = printQueueLocked
        self.storageError = storageError
        self.printQueuePersistenceError = printQueuePersistenceError
        self.deviceStorageFreeBytes = deviceStorageFreeBytes
        self.deviceStorageTotalBytes = deviceStorageTotalBytes
        self.deviceBatteryLevel = deviceBatteryLevel
        self.deviceCharging = deviceCharging
    }

    /// Seconds the Main Camera has been unavailable, nil while connected.
    var cameraUnavailableFor: TimeInterval? {
        cameraUnavailableSince.map { takenAt.timeIntervalSince($0) }
    }

    /// Free fraction of device storage, nil when unknown.
    var deviceStorageFreeFraction: Double? {
        guard let free = deviceStorageFreeBytes, let total = deviceStorageTotalBytes, total > 0 else { return nil }
        return Double(free) / Double(total)
    }
}
