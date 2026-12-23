import SwiftUI

// The device details of the Operator's Status dashboard, drawn from a `DeviceHealth` value alone so
// a Remote shows the same rows from the booth's snapshot. Booth-only controls (camera mode, focus,
// Paper reloaded, Printer settings, Recovery...) are added around them by the booth's dashboard.

struct MainCameraRows: View {
    let health: DeviceHealth

    var body: some View {
        DetailRow("Camera in use", value: health.fallbackCameraInUse ? "Front camera" : "Main Camera")
        DetailRow("Connection", value: connection)
        DetailRow("Model", value: health.cameraModel ?? "—")
        DetailRow("Battery", value: health.cameraBatteryPercent.map { "\($0)%" } ?? "—")
        DetailRow("Dial mode", value: health.cameraDialMode?.label ?? "—")
        if !health.fallbackCameraInUse {
            DetailRow("Drive mode", value: health.cameraSingleShotDrive.map { $0 ? "Single" : "Not Single" } ?? "Unknown")
            if health.cameraSingleShotDrive == false {
                Text("Not Single: \(StatusRules.driveNotSingleAdvice).")
                    .font(.footnote)
                    .foregroundStyle(.yellow)
            }
            DetailRow("Card copy", value: health.cameraSavesToCard.map { $0 ? "On (PC+Camera)" : "Off" } ?? "Unknown")
            if health.cameraSavesToCard == false {
                Text("Off: \(StatusRules.cardCopyOffAdvice).")
                    .font(.footnote)
                    .foregroundStyle(.yellow)
            }
        }
        DetailRow("Memory card", value: health.cameraCardShotsRemaining.map { "\($0) Shots left" } ?? "—")
        DetailRow("Temperature", value: health.cameraOverheating ? "Overheating" : "Unknown")
    }

    /// The Main Camera's own connection, even while the front camera is in use.
    private var connection: String {
        switch health.mainCameraConnection ?? (health.fallbackCameraInUse ? .gone : health.camera) {
        case .connected: return "Connected"
        case .reconnecting: return "Reconnecting"
        case .gone: return "Disconnected"
        }
    }
}

struct CaptureCardRows: View {
    let health: DeviceHealth

    var body: some View {
        DetailRow("Connection", value: !health.supportsCaptureCard ? "Not supported on this device"
                  : health.captureCardConnected ? "Connected" : "Disconnected")
        if health.supportsCaptureCard { DetailRow("Signal", value: health.captureCardConnected ? "Not measured" : "—") }
    }
}

/// Status, paper and ink. `paperAccessory` sits at the end of the Paper row (the booth's "Paper reloaded").
struct PrinterRows<PaperAccessory: View>: View {
    let health: DeviceHealth
    @ViewBuilder var paperAccessory: () -> PaperAccessory

    var body: some View {
        DetailRow("Status", value: health.printerStatus.displayName)
        HStack {
            Text("Paper")
            Spacer()
            Text(health.paperRemaining.map { "\($0) of \(health.paperCapacity)" } ?? "—").foregroundStyle(.secondary)
            paperAccessory()
        }
        DetailRow("Ink", value: health.inkRemaining.map { "\(Int(($0 * 100).rounded()))%" } ?? "—")
    }
}

extension PrinterRows where PaperAccessory == EmptyView {
    init(health: DeviceHealth) {
        self.init(health: health) { EmptyView() }
    }
}

/// The booth's iPad: which camera it's using, storage and battery.
struct BoothDeviceRows: View {
    let health: DeviceHealth

    var body: some View {
        DetailRow("Camera in use", value: health.fallbackCameraInUse ? "Front camera" : health.camera == .connected ? "Main Camera" : "—")
        DetailRow("Storage free", value: health.deviceStorageFreeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
        DetailRow("Battery", value: health.deviceBatteryLevel.map { "\(Int(($0 * 100).rounded()))%\(health.deviceCharging ? " · Charging" : "")" } ?? "—")
    }
}

struct DetailRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary) }
    }
}
