import CoreImage.CIFilterBuiltins
import SwiftUI

/// Operator Mode → Remote: the pairing QR a phone scans to become this booth's Remote, the booth's
/// name, the Remotes connected now, and "Reset Remote pairing". The QR is only ever shown here,
/// behind the PIN, and the Operator idle timeout takes it off screen.
struct RemotePageView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(KioskRouter.self) private var router
    @FocusState private var editingName: Bool
    @State private var nameDraft = ""
    @State private var confirmingReset = false
    @State private var confirmingRemote = false

    private var pairing: BoothPairing { env.boothPairing.pairing }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 12) {
                    PairingQRCode(text: RemotePairingLink.url(for: pairing).absoluteString)
                        .frame(maxWidth: 280)
                        .accessibilityIdentifier("remotePairingQR")
                    Text(pairing.name)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } header: {
                Text("Pair a phone")
            } footer: {
                Text("On the Operator's phone, open SnapSpot Booth, choose Use as remote, then Pair a booth and scan this code. Both devices must be on the booth's Wi-Fi.")
            }

            Section {
                TextField("Booth name", text: $nameDraft)
                    .focused($editingName)
                    .submitLabel(.done)
                    .onSubmit(saveName)
                    .accessibilityIdentifier("remoteBoothName")
            } header: {
                Text("Booth name")
            } footer: {
                Text("What a paired phone calls this booth.")
            }

            Section {
                if env.remoteServer.connected.isEmpty {
                    Text("No Remotes connected")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("noRemotesConnected")
                } else {
                    ForEach(env.remoteServer.connected) { remote in
                        LabeledContent {
                            Text("since \(remote.since.formatted(date: .omitted, time: .shortened))")
                        } label: {
                            Label(remote.name, systemImage: "iphone")
                        }
                        .accessibilityIdentifier("connectedRemote")
                    }
                }
            } header: {
                Text("Connected Remotes")
            } footer: {
                Text("A connected Remote can watch the booth, start Sessions when no one is using it, and manage the Print Queue. Operator Mode at the booth always comes first.")
            }

            Section {
                Button("Reset Remote pairing", role: .destructive) { confirmingReset = true }
                    .accessibilityIdentifier("resetRemotePairing")
            } footer: {
                Text("Every paired phone is disconnected and stops working until it scans the new code.")
            }

            Section {
                Button("Use as remote") { confirmingRemote = true }
                    .accessibilityIdentifier("useAsRemote")
            } footer: {
                Text("This device stops being the booth and becomes a Remote for other booths. Switch back with Use as booth.")
            }
        }
        .navigationTitle("Remote")
        .onAppear { nameDraft = pairing.name }
        .onChange(of: editingName) { _, editing in if !editing { saveName() } }
        .onChange(of: nameDraft) { _, _ in router.noteActivity() }
        .operatorIdleHold(editingName)
        .operatorIdleHold(confirmingReset)
        .operatorIdleHold(confirmingRemote)
        .confirmationDialog("Reset Remote pairing?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset pairing", role: .destructive) { env.resetRemotePairing() }
                .accessibilityIdentifier("confirmResetRemotePairing")
        } message: {
            Text("Every paired phone is disconnected now and has to scan the new code to connect again.")
        }
        .confirmationDialog("Use this device as a remote?", isPresented: $confirmingRemote, titleVisibility: .visible) {
            Button("Use as remote") { env.onUseAsRemote() }
                .accessibilityIdentifier("confirmUseAsRemote")
        } message: {
            Text("The booth stops taking guests and its paired phones are disconnected. Relaunch the app after switching to release the camera fully.")
        }
    }

    private func saveName() {
        env.boothPairing.rename(nameDraft)
        nameDraft = pairing.name
    }
}

/// A QR code drawn crisp, dark on white with a quiet zone, in light and dark mode alike.
private struct PairingQRCode: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.image(for: text) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "qrcode").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityLabel("Pairing code")
    }

    private static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
