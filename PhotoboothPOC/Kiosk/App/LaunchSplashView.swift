import SwiftUI

/// When the launch splash lifts: once the Main Camera has answered or the Fallback Camera has taken
/// over, and never later than `limit` (in "Main Camera" mode, or with no front camera, nothing else ends it).
enum LaunchSplash {
    /// The launch check, plus a moment for the front camera to start so the splash doesn't lift onto a blank preview.
    static let limit: Duration = SwitchingMainCamera.launchCheck + .milliseconds(500)

    @MainActor static func isDone(camera: SwitchingMainCamera?, elapsed: Duration) -> Bool {
        guard let camera else { return true }
        return camera.primary.connection == .connected || camera.isFallbackActive || elapsed >= limit
    }

    /// Ordinary booth launches only: screen previews (bar `-screen splash`) and the unit-test host skip it.
    static var showsAtLaunch: Bool {
        (KioskLaunch.screen == nil || KioskLaunch.screen == .splash) && !KioskLaunch.isHostingUnitTests
    }
}

/// Holds `LaunchSplashView` over the booth until `LaunchSplash.isDone`; `-screen splash` pins it.
private struct LaunchSplashOverlay: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @State private var showing = LaunchSplash.showsAtLaunch

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(showing)
            .overlay {
                if showing { LaunchSplashView().transition(.opacity) }
            }
            .task {
                guard showing, KioskLaunch.screen != .splash else { return }
                let clock = ContinuousClock(), start = clock.now
                while !LaunchSplash.isDone(camera: env.switchingCamera, elapsed: clock.now - start) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                withAnimation(.easeOut(duration: 0.3)) { showing = false }
            }
    }
}

extension View {
    /// The launch splash over the booth's first moments (`LaunchSplash`).
    func launchSplash() -> some View { modifier(LaunchSplashOverlay()) }
}

/// Covers the short Main Camera check on every ordinary launch, including first-time setup.
/// Only the SnapSpot Booth primary stacked dark-mode logo on Studio Obsidian: never device wording.
struct LaunchSplashView: View {
    var body: some View {
        GeometryReader { geometry in
            let compact = min(geometry.size.width, geometry.size.height) < 500
            ZStack {
                SnapSpotBrand.studioObsidian
                SnapSpotLogo(variant: .stackedDark, width: compact ? 168 : 240)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(SnapSpotBrand.appDisplayName)
        .accessibilityIdentifier("launchSplash")
    }
}
