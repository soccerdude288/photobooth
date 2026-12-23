import Foundation

struct StatusReason: Hashable, Sendable {
    let level: StatusLevel
    let message: String
}

/// Maps a `DeviceHealth` snapshot to the Status Light level.
enum StatusRules {
    static func level(for health: DeviceHealth, printingEnabled: Bool = true, keepsOriginalShots: Bool = true,
                      offersMessage: Bool = false) -> StatusLevel {
        reasons(for: health, printingEnabled: printingEnabled, keepsOriginalShots: keepsOriginalShots,
                offersMessage: offersMessage).first?.level ?? .green
    }

    /// AF-S locks focus when it first finds it, so a Message (a video) drifts as the guest moves.
    /// Only the Main Camera has a focus mode; not raised while the front camera takes the Shots or the
    /// Main Camera is away (its last reading isn't current then).
    static func messageFocusIsLocking(_ health: DeviceHealth, offersMessage: Bool) -> Bool {
        offersMessage && !health.fallbackCameraInUse && health.camera == .connected && health.cameraFocusMode == "AF-S"
    }

    /// The microphone gave nothing for the last Message (`GuestbookAudio`); the next one with sound clears it.
    static let silentMessageWarning = "The last message recorded no sound. Check the iPad's microphone, then record a test message."

    /// What the Operator does when the Main Camera isn't copying Shots to its card: it can't be set
    /// over USB, and the camera menu locks it while connected.
    static let cardCopyOffAdvice = "set Still Img Save Dest to PC+Camera in the camera menu, with the camera disconnected"

    /// The card is the full-size archive of Original Shots, so it only matters while the Event keeps
    /// them (`Event.keepOriginals`). Not raised while the front camera takes the Shots.
    static func cardCopyIsOff(_ health: DeviceHealth, keepsOriginalShots: Bool = true) -> Bool {
        keepsOriginalShots && !health.fallbackCameraInUse && health.cameraSavesToCard == false
    }

    /// One press must make one frame: the camera holds the full-press up to a second, so a continuous
    /// drive mode fires a burst and the leftover frames come back as older photos on later Shots.
    /// Only the Main Camera has a drive mode; not raised while the front camera takes the Shots.
    static func driveIsNotSingle(_ health: DeviceHealth) -> Bool {
        !health.fallbackCameraInUse && health.camera == .connected && health.cameraSingleShotDrive == false
    }

    static let driveNotSingleAdvice = "set Drive Mode to Single Shooting on the camera, then switch it off and on to clear any queued frames"

    /// Red means the Main Camera is gone with no Fallback Camera in use. A reconnecting Main
    /// Camera remains yellow for 30 seconds, then turns red if no Fallback Camera has taken over.
    /// A missing timestamp cannot establish that the reconnecting state has exceeded 30 seconds.
    static func reasons(for health: DeviceHealth, printingEnabled: Bool = true, keepsOriginalShots: Bool = true,
                        offersMessage: Bool = false) -> [StatusReason] {
        attributed(for: health, printingEnabled: printingEnabled, keepsOriginalShots: keepsOriginalShots,
                   offersMessage: offersMessage).map(\.reason)
    }

    /// The worst reason a device raises, green when it raises none. Status's device rows and the venue
    /// checklist read this, so a row is never green while the Status Light complains about its device.
    static func level(of device: StatusDevice, in reasons: [AttributedReason]) -> StatusLevel {
        reasons.first { $0.device == device }?.reason.level ?? .green
    }

    /// `reasons`, each with the device it's about: red first, in the order they're checked.
    static func attributed(for health: DeviceHealth, printingEnabled: Bool = true, keepsOriginalShots: Bool = true,
                           offersMessage: Bool = false) -> [AttributedReason] {
        var red: [AttributedReason] = []
        var yellow: [AttributedReason] = []
        func add(_ device: StatusDevice, _ level: StatusLevel, _ message: String) {
            let reason = AttributedReason(device: device, reason: StatusReason(level: level, message: message))
            if level == .red { red.append(reason) } else { yellow.append(reason) }
        }

        if let error = health.storageError { add(.thisDevice, .red, error) }
        if let error = health.printQueuePersistenceError { add(.printQueue, .red, error) }

        if printingEnabled {
            switch health.printerStatus {
            case .outOfPaper: add(.printer, .red, "Printer is out of paper")
            case .outOfInk: add(.printer, .red, "Printer is out of ink")
            case .offline: add(.printer, .red, "Printer is offline")
            case .ready: break
            }
            if health.printQueueFailing { add(.printQueue, .red, "Print Queue needs attention") }
        }
        if !health.fallbackCameraInUse {
            switch health.camera {
            case .gone: add(.mainCamera, .red, "No camera is available")
            case .reconnecting where (health.cameraUnavailableFor ?? 0) >= 30:
                add(.mainCamera, .red, "Main Camera has been unavailable for 30 seconds")
            default: break
            }
        }
        let free = health.deviceStorageFreeBytes
        let fraction = health.deviceStorageFreeFraction
        let storageNearlyFull = (free.map { $0 < 1_000_000_000 } ?? false) ||
            (fraction.map { $0 < 0.03 } ?? false)
        if storageNearlyFull { add(.thisDevice, .red, "This device's storage is nearly full") }

        if printingEnabled, let paper = health.paperRemaining,
           PrinterProfile.current.isLow(remaining: paper, capacity: health.paperCapacity) {
            add(.printer, .yellow, "Paper is low: \(paper) of \(health.paperCapacity) left")
        }
        if printingEnabled, health.printQueuePaused, health.printQueuePending > 0 { add(.printQueue, .yellow, "Printing paused") }
        if let locked = health.printQueueLocked, locked > 0 {
            add(.printQueue, .yellow, "\(locked) \(locked == 1 ? "Print waits" : "Prints wait") for the Event to be unlocked")
        }
        if health.fallbackCameraInUse {
            add(.mainCamera, .yellow, health.fallbackCameraForced ? "Front camera is switched on: the Main Camera is not in use" : "Using the front camera")
        }
        if health.camera == .reconnecting, !health.fallbackCameraInUse,
           (health.cameraUnavailableFor ?? 0) < 30 { add(.mainCamera, .yellow, "Main Camera is reconnecting") }
        if health.supportsCaptureCard && !health.captureCardConnected { add(.captureCard, .yellow, "Capture Card is disconnected") }
        if !storageNearlyFull && ((free.map { $0 < 5_000_000_000 } ?? false) ||
                                  (fraction.map { $0 < 0.10 } ?? false)) {
            add(.thisDevice, .yellow, "This device's storage is low")
        }
        if driveIsNotSingle(health) {
            add(.mainCamera, .yellow, "Camera isn't in Single drive mode: a press can fire several frames and show an older photo; \(driveNotSingleAdvice)")
        }
        if cardCopyIsOff(health, keepsOriginalShots: keepsOriginalShots) {
            add(.mainCamera, .yellow, "Card copy is off: \(cardCopyOffAdvice)")
        }
        if messageFocusIsLocking(health, offersMessage: offersMessage) {
            add(.mainCamera, .yellow, "Camera in AF-S: videos may drift out of focus. Set AF-C on the camera.")
        }
        if offersMessage, health.guestbookLastMessageSilent == true { add(.thisDevice, .yellow, silentMessageWarning) }
        if health.cameraOverheating { add(.mainCamera, .yellow, "Main Camera is overheating") }
        if let battery = health.cameraBatteryPercent, battery <= 15 {
            add(.mainCamera, .yellow, "Main Camera battery is low: \(battery)%")
        }
        if let battery = health.deviceBatteryLevel, battery <= 0.20, !health.deviceCharging {
            add(.thisDevice, .yellow, "This device's battery is low: \(Int((battery * 100).rounded()))%")
        }
        return red + yellow
    }
}

/// What a reason is about: a device with its own row on Status, or the Print Queue.
enum StatusDevice: Hashable, Sendable {
    case mainCamera, captureCard, printer, thisDevice, printQueue
}

struct AttributedReason: Hashable, Sendable {
    let device: StatusDevice
    let reason: StatusReason
}
