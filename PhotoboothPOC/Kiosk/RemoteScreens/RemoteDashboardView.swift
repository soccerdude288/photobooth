import AudioToolbox
import SwiftUI

/// One booth from the Remote: the Status Light and reason, what the booth is doing, Finish Session,
/// a start tile per Preset and Test Session, the Print Queue with its controls, and the same device
/// details as Operator Mode's Status dashboard. Driven entirely by a `BoothSnapshot`, so previews pin a fixed one.
///
/// Actions the booth would refuse are disabled with the reason, but the booth still decides; every
/// reply is shown. The screen stays awake while open, and a change to red plays a haptic and a sound.
struct RemoteDashboardView: View {
    let snapshot: BoothSnapshot
    let phase: BoothLink.Phase
    let lastMessageAt: Date?
    /// Sends a command; nil when no reply came.
    let perform: (RemoteCommand) async -> RemoteResult?
    /// Asks the booth for a Composite's thumbnail, for the Print Queue's rows; nil shows no pictures.
    var thumbnail: ((UUID) async -> RemoteMediaResult?)? = nil
    /// Asks the booth for a queued Print's large preview (`RemoteMediaQuery.printPreview`); nil offers none.
    var preview: ((UUID) async -> RemoteMediaResult?)? = nil

    @Environment(\.scenePhase) private var scenePhase
    @State private var busy = false
    @State private var outcome: Outcome?
    @State private var confirming: Confirmation?
    @State private var redAlerts = 0
    /// Choosing Prints to cancel together.
    @State private var selecting = false
    @State private var selected: Set<Print.ID> = []
    @State private var previewing: BoothSnapshot.PrintRow?

    private struct Outcome: Equatable {
        var text: String
        /// "ok", "refused:<code>" or "noAnswer", for UI tests.
        var value: String
        var isOK: Bool
    }

    private enum Confirmation: Identifiable {
        case finish(RemoteDashboard.FinishConfirmation)
        case cancel(BoothSnapshot.PrintRow)
        case cancelSelected([Print.ID])
        case clear

        var id: String {
            switch self {
            case .cancel(let row): return "cancel-\(row.id)"
            case .cancelSelected: return "cancelSelected"
            case .clear: return "clear"
            case .finish: return "finish"
            }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let freshness = RemoteDashboard.freshness(phase: phase, lastMessageAt: lastMessageAt, now: context.date)
            let connected = RemoteDashboard.isConnected(phase: phase, freshness: freshness)
            List {
                statusSection(freshness)
                if let scare = RemoteDashboard.scareRow(snapshot, connected: connected) {
                    RemoteScareSection(row: scare, busy: busy, send: send)
                }
                sessionSection(connected: connected)
                queueSection(connected: connected)
                Section("Main Camera") { MainCameraRows(health: snapshot.health) }
                Section("Capture Card") { CaptureCardRows(health: snapshot.health) }
                Section("Printer") { PrinterRows(health: snapshot.health) }
                Section("Booth device") { BoothDeviceRows(health: snapshot.health) }
                Section {
                    DetailRow("App version", value: snapshot.appVersion)
                }
            }
            .listStyle(.insetGrouped)
        }
        // Pinned, so the booth's reply shows wherever the Operator tapped.
        .safeAreaInset(edge: .bottom) {
            if let outcome { outcomeBanner(outcome) }
        }
        .navigationTitle(snapshot.boothName)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.RemoteDashboard")
        // Here, not on the queue's Section: a sheet attached inside a List doesn't reliably present.
        .sheet(item: $previewing) { row in
            if let preview, let id = row.compositeID {
                RemotePrintPreviewSheet(row: row, compositeID: id, load: preview)
            }
        }
        .confirmationDialog(confirmTitle, isPresented: confirmingBinding, titleVisibility: .visible, presenting: confirming) { confirmation in
            switch confirmation {
            case .finish(let finish):
                Button(finish.button, role: finish.isDestructive ? .destructive : nil) { send(.finishSession) }
                    .accessibilityIdentifier("confirmFinishSession")
            case .cancel(let row):
                Button("Cancel Print", role: .destructive) { send(.cancelPrint(row.id)) }
                    .accessibilityIdentifier("confirmCancelPrint")
            case .cancelSelected(let ids):
                Button(ids.count == 1 ? "Cancel 1 Print" : "Cancel \(ids.count) Prints", role: .destructive) {
                    send(.cancelPrints(ids))
                    endSelecting()
                }
                .accessibilityIdentifier("confirmCancelSelectedPrints")
            case .clear:
                Button("Clear waiting Prints", role: .destructive) { send(.clearQueue) }
                    .accessibilityIdentifier("confirmClearQueue")
            }
            Button("Keep", role: .cancel) {}
        } message: { confirmation in
            switch confirmation {
            case .finish(let finish): Text(finish.message)
            case .cancel, .cancelSelected: Text("They won't print. The photos stay in the Gallery.")
            case .clear: Text("Every Print that hasn't started is cancelled. A Print already printing finishes.")
            }
        }
        .sensoryFeedback(.error, trigger: redAlerts)
        .onChange(of: snapshot.level) { old, new in
            guard RemoteDashboard.turnedRed(from: old, to: new) else { return }
            redAlerts += 1
            AudioServicesPlaySystemSound(1005)
        }
        // A face-up phone on the table is a monitor: keep it awake while this is on screen.
        .onAppear { setScreenAwake(scenePhase == .active) }
        .onDisappear { setScreenAwake(false) }
        .onChange(of: scenePhase) { _, phase in setScreenAwake(phase == .active) }
    }

    // MARK: - Status

    private func statusSection(_ freshness: RemoteDashboard.Freshness) -> some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Circle()
                    .fill(color(snapshot.level))
                    .frame(width: 28, height: 28)
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.reason ?? "All good")
                        .font(SnapSpotBrand.displayRelative(17, relativeTo: .headline, weight: .semibold))
                    Text("\(snapshot.eventName) · \(snapshot.sessionCount) \(snapshot.sessionCount == 1 ? "Session" : "Sessions")")
                        .font(SnapSpotBrand.monoRelative(12, relativeTo: .subheadline, weight: .regular))
                        .foregroundStyle(SnapSpotBrand.inkSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("remoteStatusLight")
            .accessibilityValue("\(snapshot.level)")
            FreshnessRow(freshness: freshness)
            LabeledContent("Now") {
                Text(RemoteDashboard.now(snapshot)).multilineTextAlignment(.trailing)
            }
            .accessibilityIdentifier("remoteNow")
        }
    }

    private func outcomeBanner(_ outcome: Outcome) -> some View {
        Label(outcome.text, systemImage: outcome.isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(outcome.isOK ? .green : .yellow)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SnapSpotBrand.obsidianElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SnapSpotBrand.obsidianBorder, lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .onTapGesture { self.outcome = nil }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("remoteActionResult")
            .accessibilityValue(outcome.value)
    }

    // MARK: - Session

    private func sessionSection(connected: Bool) -> some View {
        let blocker = RemoteDashboard.sessionBlocker(snapshot, connected: connected)
        let finishBlocker = RemoteDashboard.finishBlocker(snapshot, connected: connected)
        let startOff = blocker != nil || busy
        // The booth refuses a Guestbook test it can't record.
        let guestbookOff = !snapshot.health.guestbookAvailable
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    guard let finish = RemoteDashboard.finishConfirmation(snapshot) else { return }
                    // One tap: only Cancel (it throws the Session away) asks first.
                    if finish.asksFirst { confirming = .finish(finish) } else { send(.finishSession) }
                } label: {
                    Label(RemoteDashboard.finishButtonTitle(snapshot), systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(RemoteDashboard.finishConfirmation(snapshot)?.isDestructive == true ? .red : SnapSpotBrand.electricViolet)
                .foregroundStyle(SnapSpotBrand.softBackdrop)
                .disabled(finishBlocker != nil || busy)
                .accessibilityIdentifier("remoteFinishSession")
                if let finishBlocker {
                    Text(finishBlocker)
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("remoteFinishBlocker")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                ForEach(snapshot.offered, id: \.self) { preset in
                    Button { send(.startSession(preset)) } label: {
                        StartTile(title: preset.guestTitle, symbol: preset.guestSymbol, prominent: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(startOff)
                    .accessibilityIdentifier("remoteStartTile.\(preset.rawValue)")
                }
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 8) {
                Text("Test Session · kept out of the Gallery").font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(SessionKind.allCases, id: \.self) { kind in
                        Button { send(.startTestSession(kind)) } label: {
                            StartTile(title: kind.remoteTitle, symbol: kind.remoteSymbol, prominent: false)
                        }
                        .buttonStyle(.plain)
                        .disabled(startOff || (kind == .guestbook && guestbookOff))
                        .accessibilityIdentifier("remoteTestTile.\(kind.rawValue)")
                    }
                }
                if guestbookOff {
                    Text("Guestbook: \(RemoteRefusal.guestbookUnavailable.message)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Session")
        } footer: {
            if let blocker {
                Text(blocker).accessibilityIdentifier("remoteSessionBlocker")
            } else {
                Text("A tile starts straight away, as if a guest tapped Start.")
            }
        }
    }

    // MARK: - Print Queue

    private func queueSection(connected: Bool) -> some View {
        let enabled = connected && !busy
        let queue = snapshot.queue
        return Section {
            if !snapshot.printingEnabled {
                Text("Printing is off for this Event").foregroundStyle(.secondary)
            }
            HStack {
                if queue.isPaused {
                    Label("Printing paused", systemImage: "pause.circle.fill").foregroundStyle(.yellow)
                    Spacer()
                    Button("Resume") { send(.resumeQueue) }
                        .accessibilityIdentifier("remoteResumeQueue")
                } else {
                    Text("Printing")
                    Spacer()
                    Button("Pause") { send(.pauseQueue) }
                        .accessibilityIdentifier("remotePauseQueue")
                }
            }
            .buttonStyle(.borderless)
            .disabled(!enabled)
            if queue.prints.isEmpty {
                Text("No Prints waiting").foregroundStyle(.secondary)
            }
            ForEach(queue.prints) { row in
                printRow(row, enabled: enabled)
            }
            if selecting {
                let chosen = chosenIDs
                Button(chosen.count == 1 ? "Cancel 1 Print" : "Cancel \(chosen.count) Prints", role: .destructive) {
                    confirming = .cancelSelected(chosen)
                }
                .disabled(!enabled || chosen.isEmpty)
                .accessibilityIdentifier("remoteCancelSelectedPrints")
            } else if queue.prints.contains(where: \.canCancel) {
                Button("Clear waiting Prints", role: .destructive) { confirming = .clear }
                    .disabled(!enabled)
                    .accessibilityIdentifier("remoteClearQueue")
            }
        } header: {
            HStack {
                Text("Print Queue")
                Spacer()
                if selecting {
                    Button("Done") { endSelecting() }
                        .accessibilityIdentifier("remoteEndSelectingPrints")
                } else if queue.prints.filter(\.canCancel).count > 1 {
                    Button("Select") { selecting = true }
                        .disabled(!enabled)
                        .accessibilityIdentifier("remoteSelectPrints")
                }
            }
            .textCase(nil)
        }
    }

    /// The chosen Prints the booth would still cancel; one that started printing or left the queue drops out.
    private var chosenIDs: [Print.ID] {
        snapshot.queue.prints.filter { $0.canCancel && selected.contains($0.id) }.map(\.id)
    }

    private func tapThumbnail(_ row: BoothSnapshot.PrintRow) {
        if selecting {
            guard row.canCancel else { return }
            if selected.contains(row.id) { selected.remove(row.id) } else { selected.insert(row.id) }
        } else if preview != nil {
            previewing = row
        }
    }

    private func endSelecting() {
        selecting = false
        selected = []
    }

    private func printRow(_ row: BoothSnapshot.PrintRow, enabled: Bool) -> some View {
        let failed: Bool = { if case .failed = row.status { return true }; return false }()
        let isChosen = selected.contains(row.id)
        return HStack(alignment: .center, spacing: 12) {
            if selecting {
                Button {
                    if isChosen { selected.remove(row.id) } else { selected.insert(row.id) }
                } label: {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(row.canCancel ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(!row.canCancel)
                .accessibilityLabel(isChosen ? "Chosen" : "Not chosen")
                .accessibilityValue(isChosen ? "selected" : "unselected")
                .accessibilityIdentifier("remoteSelectPrint")
            }
            if let thumbnail, let id = row.compositeID {
                RemotePrintThumbnail(compositeID: id, load: thumbnail)
                    .overlay(alignment: .topLeading) {
                        if failed {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .red)
                                .offset(x: -6, y: -6)
                        }
                    }
                    // Tap for the large preview; while choosing, a tap chooses the row instead.
                    .contentShape(Rectangle())
                    .onTapGesture { tapThumbnail(row) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { tapThumbnail(row) }
            } else if failed {
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(row.label) · \(row.copies) \(row.copies == 1 ? "copy" : "copies")\(row.isTest ? " · Test" : "")")
                Text(row.status.operatorText(sentToPrinter: row.sentToPrinter))
                    .font(.footnote)
                    .foregroundStyle(failed ? .red : .secondary)
                Text([RemoteDashboard.placeInLine(row), row.sessionAt.formatted(date: .omitted, time: .shortened)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(SnapSpotBrand.monoRelative(11, relativeTo: .footnote, weight: .regular))
                    .foregroundStyle(SnapSpotBrand.inkSecondary)
            }
            Spacer()
            if !selecting {
                if failed {
                    Button("Retry") { send(.retryPrint(row.id)) }
                        .disabled(!enabled || !row.canRetry)
                        .accessibilityIdentifier("remoteRetryPrint")
                }
                if row.status != .printing {
                    Button("Cancel", role: .destructive) { confirming = .cancel(row) }
                        .disabled(!enabled || !row.canCancel)
                        .accessibilityIdentifier("remoteCancelPrint")
                }
            }
        }
        .buttonStyle(.borderless)
        .listRowBackground(failed ? Color.red.opacity(0.15) : nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(failed ? "remoteFailedPrint" : "remotePrint")
    }

    // MARK: - Actions

    private var confirmTitle: String {
        switch confirming {
        case .cancel: return "Cancel this Print?"
        case .cancelSelected(let ids): return ids.count == 1 ? "Cancel the chosen Print?" : "Cancel the \(ids.count) chosen Prints?"
        case .clear: return "Clear every waiting Print?"
        case .finish: return "Cancel the guest Session?"
        case nil: return ""
        }
    }

    private var confirmingBinding: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    private func send(_ command: RemoteCommand) {
        guard !busy else { return }
        busy = true
        Task {
            let result = await perform(command)
            outcome = Outcome(text: RemoteDashboard.outcome(of: command, result), value: RemoteDashboard.outcomeValue(result),
                              isOK: result?.isDone == true)
            busy = false
        }
    }

    private func setScreenAwake(_ awake: Bool) {
        UIApplication.shared.isIdleTimerDisabled = awake
    }

    private func color(_ level: StatusLevel) -> Color {
        switch level {
        case .green: return .green
        case .yellow: return .yellow
        case .red: return .red
        }
    }
}

/// "Live", "Updated n s ago" or "Lost the booth", with why.
private struct FreshnessRow: View {
    let freshness: RemoteDashboard.Freshness

    var body: some View {
        Group {
            switch freshness {
            case .fresh:
                Label("Live", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green)
            case .stale(let seconds):
                Label("Updated \(seconds) s ago", systemImage: "clock").foregroundStyle(.yellow)
            case .lost(let problem):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Lost the booth · \(problem.title)", systemImage: "wifi.exclamationmark").foregroundStyle(.red)
                    Text(problem.isFinal || problem == .noAnswer ? problem.detail : "\(problem.detail) Reconnecting by itself.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("remoteFreshness")
        .accessibilityValue(Self.value(freshness))
    }

    private static func value(_ freshness: RemoteDashboard.Freshness) -> String {
        switch freshness {
        case .fresh: return "fresh"
        case .stale: return "stale"
        case .lost(let problem): return "lost:\(problem)"
        }
    }
}

/// A start tile: big and filled for a Preset, small and quiet for a Test Session.
private struct StartTile: View {
    let title: String
    let symbol: String
    let prominent: Bool

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: prominent ? 10 : 4) {
            Image(systemName: symbol)
                .font(prominent ? .system(size: 34, weight: .semibold) : .body)
            Text(title)
                .font(prominent ? .headline : .footnote.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: prominent ? 112 : 56)
        .padding(.horizontal, 8)
        .foregroundStyle(prominent ? (isEnabled ? SnapSpotBrand.inkOnCoral : SnapSpotBrand.softBackdrop.opacity(0.55))
                                   : SnapSpotBrand.softBackdrop.opacity(isEnabled ? 1 : 0.45))
        .background(prominent ? (isEnabled ? SnapSpotBrand.flashCoral : SnapSpotBrand.flashCoral.opacity(0.22))
                              : SnapSpotBrand.obsidianElevated,
                    in: RoundedRectangle(cornerRadius: prominent ? 16 : 12, style: .continuous))
        .overlay {
            if !prominent {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(SnapSpotBrand.electricViolet.opacity(isEnabled ? 0.6 : 0.28), lineWidth: 1.5)
            } else if !isEnabled {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(SnapSpotBrand.flashCoral.opacity(0.35), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: prominent ? 16 : 12, style: .continuous))
    }
}

/// A queued Print's Composite on the Remote, asked for once while its row is on screen. Nothing is
/// cached: like the Gallery's thumbnails, it lives in memory with the row.
private struct RemotePrintThumbnail: View {
    let compositeID: UUID
    let load: (UUID) async -> RemoteMediaResult?

    private enum Picture {
        case loading, image(UIImage), locked, missing
    }

    @State private var picture: Picture = .loading
    static let side: CGFloat = 56
    static let attempts = 3

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
            switch picture {
            case .loading:
                ProgressView()
            case .image(let image):
                Image(uiImage: image).resizable().scaledToFit()
            case .locked:
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
            case .missing:
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityIdentifier("remotePrintThumbnail")
        .accessibilityValue(value)
        .task(id: compositeID) {
            // No answer (the link is reconnecting): ask again a few times while the row is on screen.
            for attempt in 0..<Self.attempts {
                switch await load(compositeID) {
                case .thumbnail(let jpeg)?: picture = UIImage(data: jpeg).map(Picture.image) ?? .missing; return
                case .locked?: picture = .locked; return
                case nil where attempt < Self.attempts - 1:
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                default: picture = .missing; return
                }
            }
        }
    }

    private var label: String {
        switch picture {
        case .loading: return "Loading the photo"
        case .image: return "The photo it prints"
        case .locked: return "Locked. Unlock the Event to see the photo"
        case .missing: return "No preview"
        }
    }

    /// "loading", "image", "locked" or "missing", for UI tests.
    private var value: String {
        switch picture {
        case .loading: return "loading"
        case .image: return "image"
        case .locked: return "locked"
        case .missing: return "missing"
        }
    }
}

/// A queued Print's photo on the Remote, large: asked of the booth once when the sheet opens
/// (`RemoteMediaQuery.printPreview`) and kept only while it's open, like the Gallery's thumbnails.
private struct RemotePrintPreviewSheet: View {
    let row: BoothSnapshot.PrintRow
    let compositeID: UUID
    let load: (UUID) async -> RemoteMediaResult?
    @Environment(\.dismiss) private var dismiss

    private enum Picture {
        case loading, image(UIImage), locked, missing
    }

    @State private var picture: Picture = .loading

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Group {
                    switch picture {
                    case .loading: ProgressView()
                    case .image(let image):
                        Image(uiImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    case .locked:
                        ContentUnavailableView("Locked", systemImage: "lock.fill",
                                               description: Text("Unlock the Event to see the photo."))
                    case .missing:
                        ContentUnavailableView("No preview", systemImage: "photo",
                                               description: Text("The booth couldn't send this photo. It may have printed or been cancelled."))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityValue(value)
                .accessibilityIdentifier("remotePrintPreviewImage")
                VStack(spacing: 4) {
                    Text("\(row.label) · \(row.copies) \(row.copies == 1 ? "copy" : "copies")\(row.isTest ? " · Test" : "")")
                        .font(.headline)
                    Text("\(row.status.operatorText(sentToPrinter: row.sentToPrinter)) · \(row.sessionAt.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
            }
            .padding(20)
            .navigationTitle("Print preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("closeRemotePrintPreview")
                }
            }
        }
        .accessibilityIdentifier("screen.RemotePrintPreview")
        .task(id: compositeID) {
            // No answer (the link is reconnecting): ask again a couple of times while the sheet is open.
            for attempt in 0..<3 {
                switch await load(compositeID) {
                case .thumbnail(let jpeg)?: picture = UIImage(data: jpeg).map(Picture.image) ?? .missing; return
                case .locked?: picture = .locked; return
                case nil where attempt < 2:
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                default: picture = .missing; return
                }
            }
        }
    }

    /// "loading", "image", "locked" or "missing", for UI tests.
    private var value: String {
        switch picture {
        case .loading: "loading"
        case .image: "image"
        case .locked: "locked"
        case .missing: "missing"
        }
    }
}
