import SwiftUI
import UIKit

/// Printer settings → Print head dead zone (Operator Mode only). Sets the temporary workaround for the
/// DS-RX1HS's damaged head (`PrintDeadZone`), previews a print with the band shaded, and prints the
/// calibration test.
struct DeadZoneSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(KioskRouter.self) private var router
    @Bindable private var store = PrintDeadZoneStore.shared
    @State private var previewLayoutID = ""
    @State private var preview: DeadZonePreview.Rendered?
    @State private var calibrationResult: String?

    private struct PreviewKey: Equatable {
        let zone: PrintDeadZone
        let layoutID: String
    }

    var body: some View {
        Form {
            Section {
                Toggle("Work around dead bands", isOn: $store.zone.isEnabled)
                    .accessibilityIdentifier("deadZoneEnabled")
            } footer: {
                Text("For a damaged print head that leaves a blank band along one or more edges. Only the sheet sent to the printer changes: saved photos, shares and the Gallery stay as they are. Turn it off once the printer is repaired.")
            }
            Section {
                ForEach(PrintDeadZone.Edge.allCases) { edge in
                    Stepper(value: $store.zone[edge], in: PrintDeadZone.widthRange, step: PrintDeadZone.widthStep) {
                        LabeledContent(edge.displayName,
                                       value: store.zone[edge] > 0
                                           ? "\(store.zone[edge].formatted(.number.precision(.fractionLength(1)))) mm" : "None")
                    }
                    .accessibilityIdentifier("deadZoneWidth.\(edge.rawValue)")
                }
                Picker("Mode", selection: $store.zone.mode) {
                    ForEach(PrintDeadZone.Mode.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("deadZoneMode")
            } header: {
                Text("Dead bands")
            } footer: {
                Text("Set each edge's blank band in mm (None for an edge that prints). Edges are the 4×6 held upright in portrait, as the calibration print names them. Shrink to fit scales the print into the space between the bands and centres it; Shift moves it away from the bands and crops what passes the far edge. On a strip sheet each 2×6 strip is fitted on its own. A Layout that already keeps clear of the bands (the Wide border Layouts) prints unscaled.")
            }
            Section("Preview") {
                Picker("Layout", selection: $previewLayoutID) {
                    ForEach(previewLayouts) { Text($0.name).tag($0.id) }
                }
                .accessibilityIdentifier("deadZonePreviewLayout")
                if let preview {
                    Image(uiImage: preview.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 420, maxHeight: 560)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("deadZonePreview")
                    Text(DeadZonePreview.explanation(preview.sheet))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("deadZoneExplanation")
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            Section {
                Button("Print calibration test") { printCalibration() }
                    .accessibilityIdentifier("deadZoneCalibrate")
                if let calibrationResult { Text(calibrationResult).font(.footnote) }
            } header: {
                Text("Calibration")
            } footer: {
                Text("Prints one 4×6 with a millimetre ruler in from every edge and each edge named, never fitted. Each edge whose ruler is missing has a dead band; the first number you can read there is about its width.")
            }
        }
        .navigationTitle("Print head dead zone")
        .onAppear { if previewLayoutID.isEmpty { previewLayoutID = env.store.collageLayout.id } }
        .onChange(of: store.zone) { _, _ in router.noteActivity() }
        .task(id: PreviewKey(zone: store.zone, layoutID: previewLayoutID)) { await renderPreview() }
        .compactBackToBooth()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.DeadZoneSettings")
    }

    /// The Event's Layouts, the strip pair and the Wide border Layouts.
    private var previewLayouts: [Layout] {
        var seen = Set<String>()
        return ([env.store.collageLayout, env.store.singleLayout, BuiltInLayouts.stripPair] + BuiltInLayouts.wideBorder)
            .filter { seen.insert($0.id).inserted }
    }

    private func renderPreview() async {
        guard let layout = previewLayouts.first(where: { $0.id == previewLayoutID }) ?? previewLayouts.first else { return }
        let zone = store.zone
        let overlay = UncheckedBox(layout.id == env.store.collageLayout.id ? env.store.overlayImage() : nil)
        let caption = FooterCaption(eventName: env.store.event.name.isEmpty ? "Your party" : env.store.event.name)
        let images = env.store.layouts.images
        let rendered = await Task.detached(priority: .userInitiated) {
            UncheckedBox(DeadZonePreview.render(layout: layout, zone: zone, overlay: overlay.value, caption: caption,
                                                images: images, shots: LayoutThumbnails.sampleShots(width: 900)))
        }.value
        if !Task.isCancelled { preview = rendered.value }
    }

    /// Saves the sheet beside the Print Queue and queues it as a Test Print, so it shows in Status like any other.
    private func printCalibration() {
        router.noteActivity()
        guard let data = DeadZoneCalibration.jpeg(current: store.zone) else {
            calibrationResult = "The calibration sheet couldn't be drawn."
            return
        }
        let folder = env.store.rootURL.appendingPathComponent("PrintCalibration", isDirectory: true)
        let url = folder.appendingPathComponent("dead-zone-calibration-\(UUID().uuidString.prefix(8)).jpg")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            calibrationResult = "Couldn't save the calibration sheet: \(error.localizedDescription)"
            return
        }
        let composite = Composite(layoutID: DeadZoneCalibration.layoutID, layoutName: DeadZoneCalibration.layoutName,
                                  fileURL: url, isTest: true)
        _ = env.printQueue.enqueue(composite, copies: 1)
        calibrationResult = env.printer.isConfigured
            ? "Sent to the Print Queue. Check it in Status if it doesn't come out."
            : "Queued, but no printer is set: it prints once one is."
    }
}
