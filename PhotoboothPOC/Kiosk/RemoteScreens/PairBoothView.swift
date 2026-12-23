import SwiftUI
import VisionKit

/// "Pair a booth": scans the QR on the booth's Operator Mode → Remote page with VisionKit's data
/// scanner, or takes the code pasted as text (the simulator has no scanner; UI tests type it).
struct PairBoothView: View {
    @Environment(RemoteModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var problem: String?
    /// The scanner reports a code many times a second; only the first one counts.
    @State private var handled = false

    private var scannerAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if scannerAvailable {
                        PairingCodeScanner { found in
                            guard !handled else { return }
                            submit(found, fromScanner: true)
                        }
                        .frame(height: 320)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("pairingScanner")
                    } else {
                        Label(DataScannerViewController.isSupported ? "Allow camera access in Settings to scan, or paste the code below."
                                                                    : "This device can't scan codes. Paste the code below.",
                              systemImage: "camera")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("On the booth, open Operator Mode → Remote and point this camera at the code.")
                }

                Section {
                    TextField("pbremote://pair?…", text: $code, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("pairingCodeField")
                    Button("Pair") { submit(code, fromScanner: false) }
                        .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("pairWithCode")
                } header: {
                    Text("Or paste the code")
                }

                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                            .accessibilityIdentifier("pairingProblem")
                    }
                }
            }
            .navigationTitle("Pair a booth")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func submit(_ text: String, fromScanner: Bool) {
        switch model.pair(code: text) {
        case .success:
            handled = true
            dismiss()
        case .failure(.unsupportedVersion):
            problem = BoothLink.Problem.updateApp.title
        case .failure(.notAPairingCode):
            // A scanner sees every QR in view; say nothing until one is the booth's.
            if !fromScanner { problem = "That isn't a booth's pairing code." }
        }
    }
}

/// VisionKit's data scanner, reading QR codes only.
private struct PairingCodeScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        // Scanning starts once the scanner is on screen.
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let text = barcode.payloadStringValue { onCode(text) }
            }
        }
    }
}
