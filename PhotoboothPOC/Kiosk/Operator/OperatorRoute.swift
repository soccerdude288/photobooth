import SwiftUI

/// A page pushed over one of Operator Mode's pages. Pushes are values in `OperatorModeView`'s path, not
/// destination links, so choosing another page in the sidebar can clear them.
enum OperatorRoute: Hashable {
    case layoutPicker(LayoutRole), layoutCycle, guestLayouts
    case recovery, photosLeftBehind, saveErrorHistory
    case deadZone
    case operatorPIN, aiAssistant, qrSharing, diagnostics, shutterSpike, cameraTest
    /// Name & Look → Logo → Logo lab.
    case logoLab

    /// What `-screen` previews open already pushed.
    static var previewPath: [OperatorRoute] {
        switch KioskLaunch.screen {
        case .eventLayoutPicker: return [.layoutPicker(.collage)]
        case .photosLeftBehind: return [.photosLeftBehind]
        case .deadZoneSettings: return [.deadZone]
        case .aiAssistant: return [.aiAssistant]
        case .qrSharing: return [.qrSharing]
        case .logoLab: return [.logoLab]
        default: return []
        }
    }
}

extension View {
    /// For the root of a `NavigationStack` that pushes Operator pages (Operator Mode and first-time setup).
    func operatorDestinations() -> some View {
        navigationDestination(for: OperatorRoute.self) { OperatorDestination(route: $0) }
    }
}

private struct OperatorDestination: View {
    @Environment(AppEnvironment.self) private var env
    let route: OperatorRoute

    var body: some View {
        switch route {
        case .layoutPicker(let role): LayoutPickerView(role: role).compactBackToBooth()
        case .layoutCycle: LayoutCycleView().compactBackToBooth()
        case .guestLayouts: GuestLayoutsView().compactBackToBooth()
        case .recovery: RecoveryView()
        case .photosLeftBehind: PhotosLeftBehindView()
        case .saveErrorHistory: SaveErrorHistoryView()
        case .deadZone: DeadZoneSettingsView()
        case .operatorPIN: OperatorPINSettingsView().compactBackToBooth()
        case .aiAssistant: AssistantSettingsView().compactBackToBooth()
        case .qrSharing: QRSharingSettingsView().compactBackToBooth()
        case .logoLab: LogoLabView().compactBackToBooth()
        case .diagnostics: DiagnosticsView().compactBackToBooth()
        case .shutterSpike: ShutterSpikeView()
        case .cameraTest:
            ContentView()
                .environmentObject(env.pocCamera)
                .environmentObject(env.pocHDMI)
                .environmentObject(env.pocGIF)
                .navigationTitle("Camera test screen")
        }
    }
}
