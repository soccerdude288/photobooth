import SwiftUI
import UIKit

struct PrinterSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(KioskRouter.self) private var router
    @FocusState private var hostFocused: Bool
    @State private var discovery = PrinterDiscovery()
    @State private var host = ""
    @State private var result: String?
    @State private var testing = false
    @State private var capacity = IPPPhotoPrinter.defaultCapacity
    @State private var backend = BoothPrinter.Backend.ipp
    @State private var pickingAirPrint = false
    @State private var pickerAnchor = PickerAnchor()
    @State private var manualPrint = ManualPhotoPrintFlow()

    private var booth: BoothPrinter? { env.printer as? BoothPrinter }
    private var ipp: IPPPhotoPrinter? { booth?.ipp }

    var body: some View {
        Form {
            // First-time setup shares this page before there's a booth to report on.
            if router.mode == .operatorMode {
                healthSection
                manualPrintSection
            }
            if let booth {
                Section {
                    Picker("Print through", selection: $backend) {
                        ForEach(BoothPrinter.Backend.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("printerBackend")
                    .onChange(of: backend) { _, newValue in
                        router.noteActivity()
                        if !booth.setBackend(newValue) {
                            backend = booth.backend
                            result = "The backend can't change during a Print."
                        }
                    }
                } footer: {
                    Text(backend == .ipp
                         ? "IPP talks to the print server directly and shows its paper, ribbon and errors on the Status Light. Use it for the DNP's CUPS queue on the Raspberry Pi, or any IPP printer or queue that takes JPEG photos."
                         : "AirPrint prints to any printer or shared queue iOS can use, with no dialog. iOS reports only whether the printer answers: the booth counts paper itself and can't see ink, jams or a job that never printed.")
                }
            }
            if backend == .airPrint, let booth {
                airPrintSection(booth.airPrint)
            } else {
                ippSections
            }
            Section("Paper") {
                Stepper("Media roll holds \(capacity) sheets", value: $capacity, in: 1...2000, step: capacity >= 100 ? 50 : 1)
                    .onChange(of: capacity) { _, newValue in
                        env.printer.paperCapacity = newValue
                        router.noteActivity()
                    }
                    .accessibilityIdentifier("printerCassetteSize")
                if backend == .ipp, let ipp {
                    Text(ipp.paperCountFromPrinter
                         ? "\(ipp.paperRemaining ?? 0) prints left, as the printer reports."
                         : "The booth counts sheets: the printer hasn't reported its media yet.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("printerMediaCountSource")
                    if let problem = ipp.printProblem { Text(problem).foregroundStyle(.red) }
                    if let note = ipp.ticket.note { Text(note).foregroundStyle(.secondary) }
                    if let note = ipp.stripTicket.note { Text(note).foregroundStyle(.secondary) }
                }
                DetailRow("Paper sizes", value: env.printer.availablePaperSizes.map(\.displayName).joined(separator: ", "))
                    .accessibilityIdentifier("printerAvailableSizes")
            }
            // Temporary: the DS-RX1HS's damaged head (`PrintDeadZone`). Off for the DS40 unless its calibration print shows a band.
            Section {
                NavigationLink(value: OperatorRoute.deadZone) {
                    LabeledContent("Print head dead zone",
                                   value: PrintDeadZoneStore.shared.zone.isEnabled ? PrintDeadZoneStore.shared.zone.summary : "Off")
                }
                .accessibilityIdentifier("deadZoneLink")
            }
            Section("Connection check") {
                Button(testing ? "Checking…" : "Test connection") { Task { await testConnection() } }
                    .disabled(testing)
                    .accessibilityIdentifier("printerTestConnection")
                if let result { Text(result).font(.footnote).textSelection(.enabled) }
            }
        }
        .navigationTitle("Printer")
        .manualPhotoPrintHost(manualPrint)
        .operatorIdleHold(hostFocused || pickingAirPrint)
        .onChange(of: host) { _, _ in router.noteActivity() }
        .onAppear {
            host = ipp?.address?.displayText ?? ""
            capacity = env.printer.paperCapacity
            backend = booth?.backend ?? .ipp
            discovery.start()
            if KioskLaunch.screen == .manualPhotoPrint, manualPrint.editingImage == nil,
               let sample = PartyScene.image(size: CGSize(width: 1600, height: 1000), time: 2.0, lit: true, variant: 1) {
                manualPrint.openEditor(for: sample)
            }
        }
        .onDisappear { discovery.stop() }
        .onChange(of: discovery.resolvedAddress) { _, address in
            if let address { host = address.displayText; saveHost() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.PrinterSettings")
    }

    private var healthSection: some View {
        Section("Printer") {
            PrinterRows(health: env.deviceHealth) {
                Button("Paper reloaded") { env.printer.paperReloaded() }
                    .buttonStyle(.borderless)
                    .padding(.leading, 12)
            }
            if let booth, booth.backend == .airPrint {
                DetailRow("AirPrint", value: booth.airPrint.printerName ?? booth.airPrint.printerURL?.absoluteString ?? "—")
                DetailRow("Reports", value: "Answering or not only; paper is the booth's count")
            } else {
                DetailRow("Host", value: ipp?.address?.displayText ?? (env.usesFakeDevices ? "Simulator printer" : "—"))
                if let problem = ipp?.printProblem { DetailRow("Problem", value: problem) }
            }
        }
    }

    private var manualPrintSection: some View {
        Section {
            ManualPhotoPrintMenu(flow: manualPrint, identifier: "printerPrintManualPhoto")
            if let notice = manualPrint.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("manualPrintNotice")
            }
        } header: {
            Text("Manual print")
        } footer: {
            Text("Pick a photo from Photo Library or Files, crop it to any size this printer offers, and send it to the Print Queue.")
        }
    }

    @ViewBuilder private var ippSections: some View {
        Section("Nearby IPP printers") {
            if discovery.printers.isEmpty { Text("Searching…").foregroundStyle(.secondary) }
            ForEach(discovery.printers) { printer in
                Button {
                    discovery.resolve(printer)
                } label: {
                    HStack {
                        Label(printer.name, systemImage: "printer")
                        Spacer()
                        if printer.isPreferred { Text("SELPHY / Canon").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            if let error = discovery.error { Text(error).foregroundStyle(.red) }
        }
        Section {
            TextField("Hostname.local, IP address or ipp:// URL", text: $host)
                .focused($hostFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityIdentifier("printerHostField")
            HStack {
                Button("Save host") { saveHost() }
                    .disabled(env.usesFakeDevices)
                Spacer()
                Button("Clear host") { host = ""; saveHost() }
                    .disabled(env.usesFakeDevices)
            }
            if env.usesFakeDevices { Text("The simulator uses a fake printer.").foregroundStyle(.secondary) }
            if let ipp, ipp.address?.scheme == .ipps {
                Button("Forget certificate") {
                    ipp.forgetCertificate()
                    result = "Forgot the printer's certificate. The next connection remembers the one it presents."
                }
                .accessibilityIdentifier("printerForgetCertificate")
            }
        } header: {
            Text("Printer host")
        } footer: {
            Text("For the DNP, enter the print server's queue, such as ipp://dnp-pi.local:631/printers/dnp. A bare host prints to ipp://host:631/ipp/print. With ipps:// the booth remembers the certificate the printer first presents and refuses a different one.")
        }
    }

    private func airPrintSection(_ printer: AirPrintPhotoPrinter) -> some View {
        Section {
            DetailRow("Printer", value: printer.printerName ?? printer.printerURL?.absoluteString ?? "None chosen")
            HStack {
                Button("Choose AirPrint printer…") { chooseAirPrint(printer) }
                    .background(PickerAnchorView(anchor: pickerAnchor))
                    .accessibilityIdentifier("airPrintChoose")
                Spacer()
                Button("Forget printer") { printer.setPrinter(url: nil, name: nil) }
                    .disabled(printer.printerURL == nil)
            }
        } header: {
            Text("AirPrint printer")
        } footer: {
            Text("Prints are 4×6 photos on borderless paper when the printer offers it.")
        }
    }

    /// iPad points the picker's popover at the button; iPhone shows it as a sheet.
    private func chooseAirPrint(_ printer: AirPrintPhotoPrinter) {
        router.noteActivity()
        let picker = UIPrinterPickerController(initiallySelectedPrinter: printer.printerURL.map(UIPrinter.init(url:)))
        let done: UIPrinterPickerController.CompletionHandler = { controller, selected, _ in
            pickingAirPrint = false
            router.noteActivity()
            guard selected, let chosen = controller.selectedPrinter else { return }
            result = printer.setPrinter(url: chosen.url, name: chosen.displayName)
                ? "Saved \(chosen.displayName)" : "Changes are unavailable during a Print."
        }
        pickingAirPrint = true
        if UIDevice.current.userInterfaceIdiom == .pad, let view = pickerAnchor.view {
            picker.present(from: view.bounds, in: view, animated: true, completionHandler: done)
        } else {
            picker.present(animated: true, completionHandler: done)
        }
    }

    private func saveHost() {
        guard let printer = ipp else { return }
        result = printer.setAddress(host) ? "Saved \(printer.address?.displayText ?? "no printer")"
            : "Enter a hostname, IP address or ipp:// URL. Changes are unavailable during a Print."
    }

    private func testConnection() async {
        testing = true
        defer { testing = false }
        if backend == .airPrint, let airPrint = booth?.airPrint {
            guard airPrint.isConfigured else { result = "Choose an AirPrint printer first."; return }
            await airPrint.refreshStatus()
            result = "State: \(airPrint.status == .offline ? "Not answering" : "Answering")\nAirPrint can't report paper, ink or errors."
        } else if let printer = ipp {
            do {
                let reply = try await printer.testConnection()
                let reasons = reply.values("printer-state-reasons").compactMap(\.text).joined(separator: ", ")
                let media = printer.mediaReady.joined(separator: ", ")
                let sizes = printer.availablePaperSizes.map(\.displayName).joined(separator: ", ")
                let paper = printer.ticket.mediaSize.map { "\(Double($0.x) / 100)×\(Double($0.y) / 100) mm\(printer.ticket.borderless ? ", borderless" : "")" } ?? "printer default"
                result = "State: \(printer.status.displayName)\nReasons: \(reasons.isEmpty ? "—" : reasons)\nMedia: \(media.isEmpty ? "—" : media)\nSizes: \(sizes)\nPrints on: \(paper)"
                    + "\nPrints left: \(printer.paperRemaining.map(String.init) ?? "—") (\(printer.paperCountFromPrinter ? "from the printer" : "counted by the booth"))"
                    + (printer.printProblem.map { "\nProblem: \($0)" } ?? "")
            } catch { result = "Connection failed: \(error.localizedDescription)" }
        } else {
            let sizes = env.printer.availablePaperSizes.map(\.displayName).joined(separator: ", ")
            result = "State: \(env.printer.status.displayName)\nReasons: simulator printer\nSizes: \(sizes)"
        }
    }
}

/// The UIView the AirPrint picker's iPad popover points at.
@MainActor
final class PickerAnchor {
    weak var view: UIView?
}

private struct PickerAnchorView: UIViewRepresentable {
    let anchor: PickerAnchor
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { anchor.view = uiView }
}
