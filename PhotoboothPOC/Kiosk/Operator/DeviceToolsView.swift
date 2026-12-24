import SwiftUI

/// This booth → Device & tools: this device's health, the Operator PIN, and the tools used rarely
/// (AI assistant, the setup guide, Diagnostics).
struct DeviceToolsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @AppStorage(BoothOrientation.defaultsKey) private var storedOrientation = ""

    /// The booth's choice; a booth that was never set shows its device's standard one.
    private var orientation: Binding<BoothOrientation> {
        Binding(get: { BoothOrientation.resolve(stored: storedOrientation, screenShortSide: Self.screenShortSide) },
                set: { storedOrientation = $0.rawValue; router.noteActivity() })
    }

    private static var screenShortSide: CGFloat {
        let bounds = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds
        return bounds.map { min($0.width, $0.height) } ?? OrientationPolicy.phoneShortSide
    }

    var body: some View {
        Form {
            Section("This device") { BoothDeviceRows(health: env.deviceHealth) }

            Section {
                Picker("Booth orientation", selection: orientation) {
                    ForEach(BoothOrientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("boothOrientationPicker")
            } header: {
                Text("Booth orientation")
            } footer: {
                Text(orientation.wrappedValue.explanation)
                    .accessibilityIdentifier("boothOrientationExplanation")
            }

            Section {
                NavigationLink(value: OperatorRoute.operatorPIN) {
                    LabeledContent("Operator PIN", value: store.operatorPIN == EventStore.defaultPIN ? "Still 1234" : "Set")
                }
                .accessibilityIdentifier("operatorPINLink")
            } header: {
                Text("Security")
            }

            Section {
                NavigationLink("AI assistant", value: OperatorRoute.aiAssistant)
                    .accessibilityIdentifier("aiAssistantLink")
                NavigationLink(value: OperatorRoute.qrSharing) {
                    LabeledContent("QR code sharing", value: QRShareServices.isSetUp ? "Set up" : "Not set up")
                }
                .accessibilityIdentifier("qrSharingLink")
                Button { router.startOnboarding() } label: { Text("Replay the setup guide") }
                    .accessibilityIdentifier("replayOnboarding")
                NavigationLink("Diagnostics", value: OperatorRoute.diagnostics)
                    .accessibilityIdentifier("diagnosticsLink")
            } header: {
                Text("Tools")
            } footer: {
                Text("The AI assistant helps design Layouts at home. QR code sharing holds the site and token for QR codes on Review. Diagnostics has the camera log and Send logs.")
            }

            // Last, so the pages' links above it stay on the booth iPad's first screen.
            Section { DetailRow("App version", value: RemoteHost.bundleVersion) }
        }
        .navigationTitle("Device & tools")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.DeviceTools")
    }
}

/// Device & tools → Operator PIN: the setup guide's PIN form on its own, saved by a button.
struct OperatorPINSettingsView: View {
    @Environment(EventStore.self) private var store
    @Environment(KioskRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var pin = OnboardingPIN()

    var body: some View {
        OperatorPINForm(pin: $pin)
            .navigationTitle("Operator PIN")
            .operatorIdleHold(!pin.isEmpty)
            .onChange(of: pin) { _, _ in router.noteActivity() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        pin.save(to: store)
                        dismiss()
                    }
                    .disabled(!pin.matches)
                    .accessibilityIdentifier("saveOperatorPIN")
                }
            }
            .accessibilityIdentifier("screen.OperatorPINSettings")
    }
}
