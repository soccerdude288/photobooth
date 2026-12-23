import SwiftUI

@main
struct PhotoboothPOCApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var shell = AppShell.forLaunch()

    var body: some Scene {
        WindowGroup {
            Group {
                if KioskLaunch.cameraAudit {
                    // Owns the camera on its own; the booth's camera browser is never started.
                    CameraAuditView()
                } else if KioskLaunch.diagnostics, let environment = shell.booth {
                    // The POC screen exactly as before (CameraFlowUITests launch with -diagnostics).
                    ContentView()
                        .environmentObject(environment.pocCamera)
                        .environmentObject(environment.pocHDMI)
                        .environmentObject(environment.pocGIF)
                } else {
                    AppRootView(shell: shell)
                }
            }
            // `@AppStorage` settings live in this launch's suite: `.standard`, or the test sandbox's.
            .defaultAppStorage(KioskLaunch.storage.defaults)
            .overlay(alignment: .topLeading) { SandboxFootprintTag() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationPolicy.allowed(for: window)
    }
}

/// With `-testSandbox -sandboxFootprint`: what the booth kept outside the sandbox when this launch
/// started, as a nearly invisible label the sandbox guard UI test reads and compares across launches.
private struct SandboxFootprintTag: View {
    var body: some View {
        if let footprint = KioskLaunch.launchFootprint {
            Text(footprint.summary)
                .font(.system(size: 2))
                .frame(width: 2, height: 2)
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityIdentifier("testSandboxFootprint")
                .accessibilityLabel(footprint.summary)
        }
    }
}
