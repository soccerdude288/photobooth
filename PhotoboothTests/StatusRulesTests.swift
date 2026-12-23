import Foundation
import Testing
@testable import PhotoboothPOC

struct StatusRulesTests {
    @Test func failedWritesNeedAttentionEvenWhenPrintingIsOff() {
        let health = DeviceHealth(storageError: "Couldn't save the photo", printQueuePersistenceError: "Couldn't save the Print Queue")
        #expect(StatusRules.level(for: health, printingEnabled: false) == .red)
        #expect(StatusRules.reasons(for: health, printingEnabled: false).map(\.message) == ["Couldn't save the photo", "Couldn't save the Print Queue"])
    }

    @Test func printerIsIgnoredWhenPrintingIsOff() {
        var health = DeviceHealth()
        health.printerStatus = .offline
        health.paperRemaining = 0
        health.printQueueFailing = true
        #expect(StatusRules.level(for: health, printingEnabled: false) == .green)
        #expect(StatusRules.reasons(for: health, printingEnabled: false).isEmpty)
    }

    @Test func severityRules() {
        let now = Date()
        let gb: Int64 = 1_000_000_000
        let cases: [(String, StatusLevel, (inout DeviceHealth) -> Void)] = [
            ("paper empty", .red, { $0.printerStatus = .outOfPaper }),
            ("ink empty", .red, { $0.printerStatus = .outOfInk }),
            ("offline", .red, { $0.printerStatus = .offline }),
            ("queue failing", .red, { $0.printQueueFailing = true }),
            ("camera gone", .red, { $0.camera = .gone }),
            ("camera at 30 seconds", .red, { $0.camera = .reconnecting; $0.cameraUnavailableSince = now.addingTimeInterval(-30) }),
            ("storage below 3 percent", .red, { $0.deviceStorageFreeBytes = 2 * gb; $0.deviceStorageTotalBytes = 100 * gb }),
            ("storage below 1 GB", .red, { $0.deviceStorageFreeBytes = gb - 1; $0.deviceStorageTotalBytes = 100 * gb }),
            ("three sheets", .yellow, { $0.paperRemaining = 3 }),
            ("20 percent paper", .yellow, { $0.paperRemaining = 4; $0.paperCapacity = 20 }),
            ("fallback", .yellow, { $0.camera = .gone; $0.fallbackCameraInUse = true }),
            ("reconnecting", .yellow, { $0.camera = .reconnecting; $0.cameraUnavailableSince = now.addingTimeInterval(-29) }),
            ("Capture Card", .yellow, { $0.captureCardConnected = false }),
            ("storage below 10 percent", .yellow, { $0.deviceStorageFreeBytes = 9 * gb; $0.deviceStorageTotalBytes = 100 * gb }),
            ("storage below 5 GB", .yellow, { $0.deviceStorageFreeBytes = 4 * gb; $0.deviceStorageTotalBytes = 100 * gb }),
            ("overheating", .yellow, { $0.cameraOverheating = true }),
            ("camera battery", .yellow, { $0.cameraBatteryPercent = 15 }),
            ("device battery", .yellow, { $0.deviceBatteryLevel = 0.20 }),
            ("paper above threshold", .green, { $0.paperRemaining = 4 }),
            ("camera just before 30 seconds", .yellow, { $0.camera = .reconnecting; $0.cameraUnavailableSince = now.addingTimeInterval(-29.9) }),
            ("storage at 10 percent and 5 GB", .green, { $0.deviceStorageFreeBytes = 5 * gb; $0.deviceStorageTotalBytes = 50 * gb }),
            ("storage at 3 percent and 1 GB", .yellow, { $0.deviceStorageFreeBytes = 3 * gb; $0.deviceStorageTotalBytes = 100 * gb }),
            ("camera battery above", .green, { $0.cameraBatteryPercent = 16 }),
            ("device charging", .green, { $0.deviceBatteryLevel = 0.1; $0.deviceCharging = true }),
            ("unknown batteries", .green, { $0.cameraBatteryPercent = nil; $0.deviceBatteryLevel = nil }),
        ]
        for (name, expected, mutate) in cases {
            var health = DeviceHealth(takenAt: now)
            mutate(&health)
            #expect(StatusRules.level(for: health) == expected, "\(name)")
        }
    }

    @Test func aPausedQueueWithPrintsWaitingNeedsAttention() {
        let waiting = DeviceHealth(printQueuePending: 2, printQueuePaused: true)
        #expect(StatusRules.level(for: waiting) == .yellow)
        #expect(StatusRules.reasons(for: waiting).map(\.message) == ["Printing paused"])

        let empty = DeviceHealth(printQueuePending: 0, printQueuePaused: true)
        #expect(StatusRules.level(for: empty) == .green)
        #expect(StatusRules.reasons(for: empty).isEmpty)

        let running = DeviceHealth(printQueuePending: 2, printQueuePaused: false)
        #expect(StatusRules.level(for: running) == .green)
    }

    @Test func aCaptureCardThisDeviceCantUseIsNotAFault() {
        let health = DeviceHealth(supportsCaptureCard: false, captureCardConnected: false)
        #expect(StatusRules.level(for: health) == .green)
        #expect(StatusRules.reasons(for: health).isEmpty)
    }

    @Test func reasonsAreOrderedAndOperatorFacing() {
        var health = DeviceHealth()
        health.paperRemaining = 3
        health.captureCardConnected = false
        health.printerStatus = .offline
        let reasons = StatusRules.reasons(for: health)
        #expect(reasons.map(\.level) == [.red, .yellow, .yellow])
        #expect(reasons.map(\.message) == ["Printer is offline", "Paper is low: 3 of 18 left", "Capture Card is disconnected"])
    }

    @Test func aCameraNotSavingToItsCardNeedsAttention() {
        let off = DeviceHealth(cameraSavesToCard: false)
        #expect(StatusRules.level(for: off) == .yellow)
        #expect(StatusRules.reasons(for: off).map(\.message) ==
            ["Card copy is off: set Still Img Save Dest to PC+Camera in the camera menu, with the camera disconnected"])

        for savesToCard in [true, nil] as [Bool?] {
            let health = DeviceHealth(cameraSavesToCard: savesToCard)
            #expect(StatusRules.level(for: health) == .green)
            #expect(StatusRules.reasons(for: health).isEmpty)
        }
    }

    @Test func aCameraNotInSingleDriveNeedsAttention() {
        let burst = DeviceHealth(cameraSingleShotDrive: false)
        #expect(StatusRules.level(for: burst) == .yellow)
        #expect(StatusRules.reasons(for: burst).map(\.message) ==
            ["Camera isn't in Single drive mode: a press can fire several frames and show an older photo; \(StatusRules.driveNotSingleAdvice)"])

        for single in [true, nil] as [Bool?] {
            #expect(StatusRules.reasons(for: DeviceHealth(cameraSingleShotDrive: single)).isEmpty)
        }
        // Not raised for the front camera, or for a Main Camera that is away (its reading is stale).
        #expect(StatusRules.reasons(for: DeviceHealth(cameraSingleShotDrive: false, fallbackCameraInUse: true)).map(\.message) == ["Using the front camera"])
        #expect(!StatusRules.driveIsNotSingle(DeviceHealth(camera: .reconnecting, cameraSingleShotDrive: false)))
    }

    @Test func cardCopyIsIgnoredWhenTheEventKeepsNoOriginalsOrTheFrontCameraIsInUse() {
        let off = DeviceHealth(cameraSavesToCard: false)
        #expect(StatusRules.reasons(for: off, keepsOriginalShots: false).isEmpty)

        let front = DeviceHealth(cameraSavesToCard: false, fallbackCameraInUse: true)
        #expect(StatusRules.reasons(for: front).map(\.message) == ["Using the front camera"])
    }
    private let afsAdvice = "Camera in AF-S: videos may drift out of focus. Set AF-C on the camera."

    @Test func messageOfferedWithTheCameraInAFSIsYellow() {
        let health = DeviceHealth(cameraFocusMode: "AF-S")
        #expect(StatusRules.reasons(for: health, offersMessage: true) == [StatusReason(level: .yellow, message: afsAdvice)])
        #expect(StatusRules.level(for: health, offersMessage: true) == .yellow)
    }

    @Test func noAFSRowInAFCOrWithoutMessageOrWhenTheFocusModeIsUnknown() {
        #expect(StatusRules.reasons(for: DeviceHealth(cameraFocusMode: "AF-C"), offersMessage: true).isEmpty)
        #expect(StatusRules.reasons(for: DeviceHealth(cameraFocusMode: "AF-S"), offersMessage: false).isEmpty)
        #expect(StatusRules.reasons(for: DeviceHealth(cameraFocusMode: "AF-S")).isEmpty)
        #expect(StatusRules.reasons(for: DeviceHealth(cameraFocusMode: nil), offersMessage: true).isEmpty)
        #expect(StatusRules.level(for: DeviceHealth(cameraFocusMode: "AF-C"), offersMessage: true) == .green)
    }

    @Test func noAFSRowWhileTheFrontCameraOrAMissingMainCameraStandsIn() {
        let front = DeviceHealth(camera: .connected, fallbackCameraInUse: true, cameraFocusMode: "AF-S")
        #expect(!StatusRules.reasons(for: front, offersMessage: true).map(\.message).contains(afsAdvice))
        let away = DeviceHealth(camera: .reconnecting, cameraUnavailableSince: Date(), cameraFocusMode: "AF-S")
        #expect(!StatusRules.reasons(for: away, offersMessage: true).map(\.message).contains(afsAdvice))
    }

    @Test func theFocusModeReachesARemoteAndOlderSnapshotsStillDecode() throws {
        let data = try JSONEncoder().encode(DeviceHealth(cameraFocusMode: "AF-S"))
        #expect(try JSONDecoder().decode(DeviceHealth.self, from: data).cameraFocusMode == "AF-S")
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "cameraFocusMode")
        let older = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(DeviceHealth.self, from: older).cameraFocusMode == nil)
    }

    @Test func aSilentLastMessageIsYellowWhileMessagesAreOffered() throws {
        let silent = DeviceHealth(guestbookLastMessageSilent: true)
        #expect(StatusRules.reasons(for: silent, offersMessage: true)
                == [StatusReason(level: .yellow, message: StatusRules.silentMessageWarning)])
        #expect(StatusRules.reasons(for: silent, offersMessage: false).isEmpty)
        #expect(StatusRules.reasons(for: DeviceHealth(guestbookLastMessageSilent: false), offersMessage: true).isEmpty)
        #expect(StatusRules.reasons(for: DeviceHealth(), offersMessage: true).isEmpty)

        let data = try JSONEncoder().encode(silent)
        #expect(try JSONDecoder().decode(DeviceHealth.self, from: data).guestbookLastMessageSilent == true)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "guestbookLastMessageSilent")
        let older = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(DeviceHealth.self, from: older).guestbookLastMessageSilent == nil)
    }
}
