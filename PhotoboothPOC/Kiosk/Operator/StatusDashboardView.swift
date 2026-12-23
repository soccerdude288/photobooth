import SwiftUI

/// Live device health and the Print Queue for the Operator.
struct StatusDashboardView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(KioskRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var today = EventLogSummary()
    /// Deletions whose Photos copies were left behind (read from the journal; never asks for Photos access).
    @State private var leftBehind = 0
    /// The queued Print shown large.
    @State private var previewing: Print?
    @State private var confirmingClear = false
    /// Choosing Prints to cancel together.
    @State private var selecting = false
    @State private var selected: Set<Print.ID> = []
    @State private var confirmingSelected = false
    @State private var manualPrint = ManualPhotoPrintFlow()

    /// The chosen Prints that may still be cancelled; one that started printing or left the queue drops out.
    private var chosenIDs: [Print.ID] {
        env.printQueue.items.filter { selected.contains($0.id) && env.printQueue.canCancel($0.id) }.map(\.id)
    }

    private func endSelecting() {
        selecting = false
        selected = []
    }

    private var clearTitle: String {
        let count = env.printQueue.cancellableCount
        return "Clear \(count) waiting \(count == 1 ? "Print" : "Prints")?"
    }

    var body: some View {
        GeometryReader { geometry in
            // Never on compact: a phone is wide for a moment, before Operator Mode turns it upright.
            if widthClass != .compact, geometry.size.width >= Self.twoColumnWidth {
                HStack(spacing: 0) {
                    List { attention; printQueueSection; todaySection }
                        .statusList("screen.OperatorStatus")
                    List { devicesSection; recordsSection }
                        .statusList("operatorStatus.devices")
                }
                // One top for both: a first section without a header (attention) gets 35 pt more on its own.
                .contentMargins(.top, 8, for: .scrollContent)
                // Below the bar, not under it: pulling the devices down dragged the large title over the left
                // column. (An inline title here would stick to the pages chosen next.)
                .padding(.top, 1)
                .background(Color(.systemGroupedBackground))
            } else {
                List { attention; printQueueSection; devicesSection; todaySection; recordsSection }
                    .statusList("screen.OperatorStatus")
            }
        }
        .sheet(item: $previewing) { PrintQueuePreviewSheet(print: $0) }
        .manualPhotoPrintHost(manualPrint)
        .confirmationDialog(clearTitle, isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear waiting Prints", role: .destructive) { env.printQueue.cancelWaiting() }
                .accessibilityIdentifier("confirmClearPrintQueue")
            Button("Keep", role: .cancel) {}
        } message: {
            Text("Every Print that hasn't started is cancelled. A Print already printing finishes. The photos stay in the Gallery.")
        }
        .confirmationDialog(chosenIDs.count == 1 ? "Cancel the chosen Print?" : "Cancel the \(chosenIDs.count) chosen Prints?",
                            isPresented: $confirmingSelected, titleVisibility: .visible) {
            Button(chosenIDs.count == 1 ? "Cancel 1 Print" : "Cancel \(chosenIDs.count) Prints", role: .destructive) {
                env.printQueue.cancel(chosenIDs)
                endSelecting()
            }
            .accessibilityIdentifier("confirmCancelSelectedPrints")
            Button("Keep", role: .cancel) {}
        } message: {
            Text("They won't print. The photos stay in the Gallery.")
        }
        .navigationTitle("Status")
        .task(id: env.store.contentRevision) {
            leftBehind = PhotosLeftBehind(journal: DeletionJournal(rootURL: env.store.rootURL)).entries().count
        }
        .task {
            while !Task.isCancelled {
                today = env.store.eventLog.summary(since: EventLog.startOfBoothDay())
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Wide enough for the Print Queue and the devices side by side (a booth iPad beside its sidebar).
    private static let twoColumnWidth: CGFloat = 700

    private var attributedReasons: [AttributedReason] {
        StatusRules.attributed(for: env.deviceHealth, printingEnabled: env.store.event.printingEnabled,
                               keepsOriginalShots: env.store.event.keepOriginals,
                               offersMessage: env.store.event.sessionKinds.offers(.guestbook))
    }

    // MARK: Attention

    @ViewBuilder
    private var attention: some View {
        let health = env.deviceHealth
        let reasons = attributedReasons.map(\.reason)
        let canResume = health.printQueuePaused && health.printQueuePending > 0
        if !reasons.isEmpty || canResume {
            Section {
                if let first = reasons.first {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(first.message).font(.headline)
                            if reasons.count > 1 { Text(reasons.dropFirst().map(\.message).joined(separator: " · ")).font(.subheadline) }
                        }
                    } icon: {
                        Image(systemName: first.level == .red ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(first.level == .red ? .red : .yellow)
                    .accessibilityIdentifier("statusAttention")
                }
                if let switching = env.switchingCamera, let target = quickSwitchTarget(switching, health: health) {
                    Button {
                        Task { await switching.setMode(target) }
                    } label: {
                        Label(target == .ipadCamera ? "Switch to front camera" : "Switch to Main Camera",
                              systemImage: target == .ipadCamera ? "camera.rotate" : "camera")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .accessibilityIdentifier("quickSwitchCamera")
                }
                if canResume {
                    Button { env.printQueue.resume() } label: {
                        Label("Resume printing", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .accessibilityIdentifier("quickResumePrinting")
                }
            }
        }
        if env.store.lastError != nil || env.photosIndex.persistenceError != nil {
            Section("Save errors") {
                if let error = env.store.lastError {
                    Text(error).foregroundStyle(.red)
                        .accessibilityIdentifier("storageError")
                    Button("Acknowledge save error") { env.store.clearError() }
                }
                if let error = env.photosIndex.persistenceError {
                    Text(error).foregroundStyle(.red)
                        .accessibilityIdentifier("photosIndexPersistenceError")
                    Button("Retry saving Photos index") {
                        env.photosIndex.retryPersistence()
                        env.refreshPersistenceErrors()
                    }
                    .accessibilityIdentifier("retryPhotosIndex")
                }
            }
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        let health = env.deviceHealth
        let reasons = attributedReasons
        return Section {
            if let switching = env.switchingCamera { CameraModePicker(switching: switching) }
            deviceRow("Main Camera", .mainCamera, DeviceSummary.mainCamera(health), in: reasons, opens: .camera)
            if health.supportsCaptureCard {
                deviceRow("Capture Card", .captureCard, DeviceSummary.captureCard(health), in: reasons, opens: .camera)
            }
            deviceRow("Printer", .printer, DeviceSummary.printer(health, printing: env.store.event.printingEnabled), in: reasons, opens: .printer)
            if let booth = env.printer as? BoothPrinter, booth.backend == .ipp, let problem = booth.ipp.printProblem {
                Text(problem).font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Text("Paper")
                Spacer()
                Text(health.paperRemaining.map { "\($0) of \(health.paperCapacity)" } ?? "—").foregroundStyle(.secondary)
                Button("Paper reloaded") { env.printer.paperReloaded() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("paperReloaded")
            }
            // Temporary: the DS-RX1HS's damaged head (`PrintDeadZone`). Shown only while the workaround is on.
            if PrintDeadZoneStore.shared.zone.isEnabled {
                DetailRow("Dead zone workaround", value: PrintDeadZoneStore.shared.zone.summary)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("deadZoneStatus")
            }
            deviceRow("This device", .thisDevice, DeviceSummary.thisDevice(health), in: reasons, opens: .device)
        } header: {
            Text("Devices").textCase(nil)
        }
    }

    private func deviceRow(_ title: String, _ device: StatusDevice, _ summary: String, in reasons: [AttributedReason],
                           opens section: OperatorSection) -> some View {
        let level = StatusRules.level(of: device, in: reasons)
        return Button {
            router.noteActivity()
            router.operatorSection = section
        } label: {
            HStack(spacing: 10) {
                Circle().fill(level.operatorColor).frame(width: 10, height: 10)
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text(summary).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(title), \(level.operatorName)")
        .accessibilityValue(summary)
        .accessibilityIdentifier("deviceRow.\(device)")
    }

    // MARK: Records

    private var recordsSection: some View {
        Section {
            if leftBehind > 0 {
                NavigationLink(value: OperatorRoute.photosLeftBehind) {
                    Label("Photos items left behind: \(leftBehind)", systemImage: "photo.badge.exclamationmark")
                        .foregroundStyle(.orange)
                }
                .accessibilityIdentifier("photosLeftBehindLink")
            }
            NavigationLink("Recovery", value: OperatorRoute.recovery)
                .accessibilityIdentifier("recoveryLink")
            NavigationLink("Save error history", value: OperatorRoute.saveErrorHistory)
                .accessibilityIdentifier("saveErrorHistoryLink")
        } header: {
            Text("Records").textCase(nil)
        }
    }

    // MARK: Today

    private var todaySection: some View {
            Section("Today") {
                Text(today.line()).accessibilityIdentifier("todaySummary")
                if today.abandoned > 0 || today.cameraRecoveries > 0 {
                    Text("\(today.abandoned) started over or walked away · \(today.cameraRecoveries) camera recoveries")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
    }

    // MARK: Print Queue

    private var printQueueSection: some View {
            Section {
                if let error = env.printQueue.persistenceError {
                    Text(error).foregroundStyle(.red)
                        .accessibilityIdentifier("printQueuePersistenceError")
                }
                pauseRow
                let active = env.printQueue.items.filter { $0.status != .done }
                if active.isEmpty { Text("No Prints waiting").foregroundStyle(.secondary) }
                ForEach(active) { item in
                    HStack(spacing: 12) {
                        if !selecting {
                    ManualPhotoPrintMenu(flow: manualPrint, identifier: "statusPrintManualPhoto")
                }
                if selecting {
                            let isChosen = selected.contains(item.id)
                            let cancellable = env.printQueue.canCancel(item.id)
                            Button {
                                if isChosen { selected.remove(item.id) } else { selected.insert(item.id) }
                            } label: {
                                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(cancellable ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!cancellable)
                            .accessibilityLabel(isChosen ? "Chosen" : "Not chosen")
                            .accessibilityValue(isChosen ? "selected" : "unselected")
                            .accessibilityIdentifier("selectPrint")
                        }
                        Button { previewing = item } label: { PrintQueueThumbnail(composite: item.composite) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("previewPrint")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(item.composite.layoutName) · \(item.copies) \(item.copies == 1 ? "copy" : "copies")\(item.composite.isTest ? " · Test" : "")")
                            Text(item.status.operatorText(sentToPrinter: env.printQueue.hasAcceptedJob(item.id)))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !selecting {
                            if case .failed = item.status {
                                Button("Retry") { env.printQueue.retry(item.id) }.buttonStyle(.borderless)
                                    .disabled(!env.printQueue.canRetry(item.id))
                            }
                            if item.status != .printing {
                                Button("Cancel", role: .destructive) { env.printQueue.cancel(item.id) }.buttonStyle(.borderless)
                                    .disabled(!env.printQueue.canCancel(item.id))
                            }
                        }
                    }
                }
                if !selecting {
                    ManualPhotoPrintMenu(flow: manualPrint, identifier: "statusPrintManualPhoto")
                }
                if selecting {
                    let count = chosenIDs.count
                    Button(count == 1 ? "Cancel 1 Print" : "Cancel \(count) Prints", role: .destructive) { confirmingSelected = true }
                        .disabled(count == 0)
                        .accessibilityIdentifier("cancelSelectedPrints")
                } else if env.printQueue.cancellableCount > 0 {
                    Button("Clear waiting Prints", role: .destructive) { confirmingClear = true }
                        .accessibilityIdentifier("clearPrintQueue")
                }
            } header: {
                HStack {
                    Text("Print Queue")
                    Spacer()
                    if !selecting {
                    ManualPhotoPrintMenu(flow: manualPrint, identifier: "statusPrintManualPhoto")
                }
                if selecting {
                        Button("Done") { endSelecting() }
                            .accessibilityIdentifier("endSelectingPrints")
                    } else if env.printQueue.cancellableCount > 1 {
                        Button("Select") { selecting = true }
                            .accessibilityIdentifier("selectPrints")
                    }
                }
                .textCase(nil)
            }
    }

    /// The one-tap shortcut: to the front camera when the Main Camera is unavailable, back to the Main Camera
    /// when the front camera is in use or forced. Nil when neither applies, or it's already the choice.
    private func quickSwitchTarget(_ switching: SwitchingMainCamera, health: DeviceHealth) -> CameraMode? {
        if health.fallbackCameraInUse { return switching.mode == .mainCamera ? nil : .mainCamera }
        return switching.primary.connection != .connected && switching.mode != .ipadCamera ? .ipadCamera : nil
    }

    /// Pausing lets the sheet at the printer finish, so the Operator can change ink or clear a jam.
    private var pauseRow: some View {
        HStack {
            if env.printQueue.isPaused {
                Label("Printing paused", systemImage: "pause.circle.fill").foregroundStyle(.yellow)
                Spacer()
                Button("Resume") { env.printQueue.resume() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("resumePrintQueue")
            } else {
                Text("Printing")
                Spacer()
                Button("Pause") { env.printQueue.pause() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("pausePrintQueue")
            }
        }
    }
}

private extension View {
    func statusList(_ identifier: String) -> some View {
        listStyle(.insetGrouped)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
    }
}

/// One line per device for its row on Status; the full readings are on the page the row opens.
enum DeviceSummary {
    static func mainCamera(_ health: DeviceHealth) -> String {
        if health.fallbackCameraInUse { return "Front camera in use" }
        switch health.camera {
        case .connected:
            return [health.cameraBatteryPercent.map { "Battery \($0)%" }, health.cameraCardShotsRemaining.map { "\($0) Shots left" }]
                .compactMap { $0 }.joined(separator: " · ").ifEmpty("Connected")
        case .reconnecting: return "Reconnecting"
        case .gone: return "Disconnected"
        }
    }

    static func captureCard(_ health: DeviceHealth) -> String {
        health.captureCardConnected ? "Connected" : "Disconnected"
    }

    /// With printing off a printer problem isn't one, so the row says why its dot is green.
    static func printer(_ health: DeviceHealth, printing: Bool) -> String {
        printing || health.printerStatus == .ready ? health.printerStatus.displayName
            : "\(health.printerStatus.displayName), not needed: this Event doesn't print"
    }

    static func thisDevice(_ health: DeviceHealth) -> String {
        [health.deviceBatteryLevel.map { "\(Int(($0 * 100).rounded()))%\(health.deviceCharging ? ", charging" : "")" },
         health.deviceStorageFreeBytes.map { "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) free" }]
            .compactMap { $0 }.joined(separator: " · ").ifEmpty("—")
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}

extension StatusLevel {
    var operatorColor: Color {
        switch self {
        case .green: return .green
        case .yellow: return .yellow
        case .red: return .red
        }
    }

    /// Said with a device's name, so its dot's colour isn't the only sign.
    var operatorName: String {
        switch self {
        case .green: return "OK"
        case .yellow: return "check soon"
        case .red: return "needs attention"
        }
    }
}

/// Auto, Main Camera or Front camera, and which one is taking the Shots now.
struct CameraModePicker: View {
    let switching: SwitchingMainCamera

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Camera", selection: Binding(get: { switching.mode }, set: { mode in Task { await switching.setMode(mode) } })) {
                ForEach(CameraMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .accessibilityIdentifier("cameraModePicker")
            Text(inUse).font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("cameraInUse")
            if switching.isModePending {
                Text("Waiting for the Session to end").font(.footnote).foregroundStyle(.yellow)
            }
        }
        .padding(.vertical, 4)
    }

    private var inUse: String {
        if switching.isFallbackActive { return switching.isFallbackCamera ? "Using the front camera now" : "The front camera is starting or unavailable" }
        return switching.primary.connection == .connected ? "Using the Main Camera now" : "Main Camera is unavailable"
    }
}
