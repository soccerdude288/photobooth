import SwiftUI

/// The Remote's Event setup: the party knobs of the iPad's Event setup. The
/// Operator edits a copy and taps Save, which the booth accepts only while it's idle on its guest
/// screens. Overlay, Layout builder, accent and logo, Original Shots and the camera profile stay at the iPad.
struct RemoteEventSetupView: View {
    @State private var model: RemoteEventSetupModel
    /// Why the booth would refuse Save right now (`BoothSnapshot.setupBlocker`), or that the link is down.
    let blocker: String?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDiscard = false

    init(source: any RemoteGallerySource, blocker: String?) {
        _model = State(initialValue: RemoteEventSetupModel(source: source))
        self.blocker = blocker
    }

    var body: some View {
        content
            .navigationTitle("Event setup")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(model.hasChanges)
            .toolbar {
                if model.hasChanges {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { confirmingDiscard = true }
                            .accessibilityIdentifier("remoteSetupCancel")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await model.save() } }
                            .disabled(!model.hasChanges || blocker != nil)
                            .accessibilityIdentifier("remoteSetupSave")
                    }
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) {
                    model.revert()
                    dismiss()
                }
                .accessibilityIdentifier("remoteSetupDiscard")
            } message: {
                Text("Nothing has been sent to the booth.")
            }
            .task { if model.form == nil { await model.load() } }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading where model.form == nil:
            ProgressView("Loading the booth's setup…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message) where model.form == nil:
            ContentUnavailableView {
                Label("Couldn't load the setup", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.load() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("remoteSetupRetry")
            }
        default:
            if let form = model.form, model.edited != nil {
                RemoteSetupFormView(form: form, setup: Binding(get: { model.edited ?? form.setup }, set: { model.edited = $0 }),
                                     header: header)
                    .accessibilityIdentifier("remoteEventSetup")
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        if let outcome = model.outcome {
            Label(outcome.text, systemImage: outcome.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(outcome.isError ? .orange : .green)
                .accessibilityIdentifier("remoteSetupOutcome")
                .accessibilityValue(outcome.value)
        }
        if let blocker {
            Label("Save works when the booth is on its start screen. \(blocker).", systemImage: "hourglass")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("remoteSetupBlocker")
        } else if model.hasChanges {
            Label("Changes reach the booth when you tap Save.", systemImage: "square.and.arrow.up")
                .foregroundStyle(.secondary)
        }
    }
}

/// The form itself, on a copy of the setup.
private struct RemoteSetupFormView<Header: View>: View {
    let form: RemoteEventSetupForm
    @Binding var setup: RemoteEventSetup
    let header: Header

    var body: some View {
        Form {
            Section { header }

            Section {
                Picker("Start button", selection: Binding(get: { setup.primarySession }, set: { setup.setPrimary($0) })) {
                    ForEach(SessionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .accessibilityIdentifier("remoteSetupPrimary")
                ForEach(SessionPreset.allCases.filter { $0 != setup.primarySession }, id: \.self) { preset in
                    Toggle(isOn: Binding(get: { setup.extraSessions.contains(preset) },
                                         set: { setup.setExtra(preset, offered: $0) })) {
                        Text("Also offer \(preset.displayName)")
                        if let note = preset.setupNote { Text(note) }
                    }
                    .accessibilityIdentifier("remoteSetupAlso-\(preset.rawValue)")
                }
                if !form.isProtected {
                    Toggle("Show recent photos", isOn: $setup.showRecentOnStart)
                    Toggle("Showcase when idle", isOn: $setup.showcaseWhenIdle)
                        .disabled(!setup.showRecentOnStart)
                }
            } header: {
                Text("Start screen")
            }

            Section {
                TextField("Name", text: $setup.name)
                    .accessibilityIdentifier("remoteSetupName")
                Picker("Look", selection: $setup.lookID) {
                    ForEach(BoothLookID.allCases) { Text($0.name).tag($0) }
                }
                .accessibilityIdentifier("remoteSetupLook")
            } header: {
                Text("Name & Look")
            } footer: {
                Text("The accent colour, logo and print templates are set at the iPad.")
            }

            layoutSection

            Section("Session: countdown") {
                Stepper(value: $setup.firstShotCountdown, in: RemoteEventSetup.countdownRange) {
                    LabeledContent("First Shot", value: "\(setup.firstShotCountdown) s")
                }
                .accessibilityIdentifier("remoteSetupFirstShot")
                Stepper(value: $setup.betweenShotsCountdown, in: RemoteEventSetup.countdownRange) {
                    LabeledContent("Between Shots", value: "\(setup.betweenShotsCountdown) s")
                }
                Toggle("Countdown sounds", isOn: $setup.countdownSounds)
                Toggle("Pose hints", isOn: $setup.poseHints)
            }

            Section("Session: Review") {
                Picker("Show for", selection: $setup.reviewSeconds) {
                    ForEach(RemoteEventSetup.reviewSecondsChoices, id: \.self) { Text("\($0) s").tag($0) }
                }
                .accessibilityIdentifier("remoteSetupReviewSeconds")
                Toggle("Allow retake", isOn: $setup.allowRetake)
            }

            if visibility.nonstop {
                Section("Session: Nonstop") {
                    Picker("Photo preview", selection: $setup.nonstopReviewSeconds) {
                        ForEach(RemoteEventSetup.nonstopReviewChoices, id: \.self) { Text($0 == 0 ? "Off" : "\($0) s").tag($0) }
                    }
                    Picker("Ask \"Still going?\"", selection: $setup.nonstopCheckInEvery) {
                        ForEach(RemoteEventSetup.nonstopCheckInChoices, id: \.self) { Text($0 == 0 ? "Never" : "Every \($0) photos").tag($0) }
                    }
                }
            }

            if visibility.message {
                Section {
                    TextField("Prompt", text: Binding(get: { setup.customGuestbookPrompt ?? "" },
                                                      set: { setup.customGuestbookPrompt = $0.isEmpty ? nil : $0 }),
                              prompt: Text(Event.defaultGuestbookPrompt(for: setup.name)))
                        .accessibilityIdentifier("remoteSetupPrompt")
                    Toggle("Sound on playback", isOn: $setup.playbackSound)
                } header: {
                    Text("Session: Message")
                }
            }

            Section("Session: jump scare") {
                Picker("Jump scare", selection: $setup.jumpScare) {
                    ForEach(JumpScare.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .accessibilityIdentifier("remoteSetupJumpScare")
            }

            Section("Printing & saving") {
                Toggle("Print Photo Sessions", isOn: $setup.printingEnabled)
                    .accessibilityIdentifier("remoteSetupPrinting")
                if setup.printingEnabled {
                    Toggle("Print only when a guest taps Print", isOn: $setup.printsOnRequest)
                        .accessibilityIdentifier("remoteSetupPrintsOnRequest")
                    Stepper(value: $setup.copiesPerSession, in: RemoteEventSetup.copiesRange) {
                        LabeledContent("Copies per Session", value: "\(setup.copiesPerSession)")
                    }
                    .accessibilityIdentifier("remoteSetupCopies")
                }
                if !form.isProtected {
                    Toggle("Save to Photos", isOn: $setup.saveToPhotos)
                    // As on the iPad: a Protected Event never uploads.
                    Toggle("Show a QR code on Review", isOn: $setup.qrCodeOnReview)
                        .accessibilityIdentifier("remoteSetupQRCode")
                }
            }
        }
    }

    /// The same rules as the booth's Event pages; the sections follow their order too.
    private var visibility: EventSettingsVisibility { EventSettingsVisibility(offered: setup.offered) }

    private var layoutSection: some View {
        Section {
            if visibility.stripLayout {
                NavigationLink {
                    RemoteLayoutPicker(title: "Photo strip Layout", layouts: form.stripLayouts, warnsOverlay: false,
                                       selection: $setup.stripLayoutID)
                } label: {
                    LabeledContent("Photo strip Layout", value: name(of: setup.stripLayoutID))
                }
                .accessibilityIdentifier("remoteSetupStripLayout")
                // Beside the strip Layout, as the iPad's Photo strip section is with the Layouts.
                Toggle("One strip in black & white", isOn: $setup.oneStripBlackAndWhite)
                    .accessibilityIdentifier("remoteSetupOneStripBlackAndWhite")
            }
            NavigationLink {
                RemoteLayoutPicker(title: "Collage Layout", layouts: form.collageLayouts, warnsOverlay: form.hasOverlay,
                                   selection: $setup.collageLayoutID)
            } label: {
                LabeledContent("Collage Layout", value: name(of: setup.collageLayoutID))
            }
            .accessibilityIdentifier("remoteSetupCollageLayout")
            if visibility.singleLayout {
                NavigationLink {
                    RemoteLayoutPicker(title: "Single Layout", layouts: form.singleLayouts, warnsOverlay: false,
                                       selection: $setup.singleLayoutID)
                } label: {
                    LabeledContent("Single Layout", value: name(of: setup.singleLayoutID))
                }
                .accessibilityIdentifier("remoteSetupSingleLayout")
            }
            if visibility.layoutCycle {
                Toggle("Cycle Layouts", isOn: Binding(get: { !setup.layoutCycleIDs.isEmpty }, set: { setup.setCycling($0) }))
                if !setup.layoutCycleIDs.isEmpty {
                    NavigationLink {
                        RemoteLayoutCycleList(layouts: form.layouts, setup: $setup)
                    } label: {
                        LabeledContent("Layouts in the cycle", value: "\(setup.layoutCycleIDs.count)")
                    }
                }
            }
            Toggle("Smart crop", isOn: $setup.smartCrop)
            Toggle("Guests can change the Layout on Review", isOn: $setup.guestLayoutSwitch)
        } header: {
            Text("Layouts")
        } footer: {
            if form.hasOverlay, form.layouts.first(where: { $0.id == setup.collageLayoutID })?.keepsOverlay == false {
                Text("This Collage Layout doesn't fit the Overlay: saving removes the Overlay.")
                    .foregroundStyle(.orange)
            } else {
                Text("New Layouts and Overlays are made at the iPad. Which Layouts guests may switch to is set there too.")
            }
        }
    }

    private func name(of id: String) -> String {
        form.layouts.first { $0.id == id }?.name ?? "—"
    }
}

/// One Layout list, grouped as the iPad's tabs are.
private struct RemoteLayoutPicker: View {
    let title: String
    let layouts: [RemoteLayoutChoice]
    /// The Event has an Overlay: say which Layouts would remove it.
    let warnsOverlay: Bool
    @Binding var selection: String

    var body: some View {
        List {
            ForEach(groups, id: \.self) { group in
                Section(group) {
                    ForEach(layouts.filter { $0.group == group }) { layout in
                        Button { selection = layout.id } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(layout.name).foregroundStyle(.primary)
                                    Text(layout.detail).font(.subheadline).foregroundStyle(.secondary)
                                    if warnsOverlay, !layout.keepsOverlay {
                                        Text("Removes the Overlay").font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                if layout.id == selection {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(layout.id == selection ? .isSelected : [])
                        .accessibilityIdentifier("remoteLayout.\(layout.id)")
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var groups: [String] {
        var seen: Set<String> = []
        return layouts.map(\.group).filter { seen.insert($0).inserted }
    }
}

/// The Layouts Collage Sessions take turns with.
private struct RemoteLayoutCycleList: View {
    let layouts: [RemoteLayoutChoice]
    @Binding var setup: RemoteEventSetup

    var body: some View {
        List {
            Section {
                ForEach(layouts) { layout in
                    let ticked = setup.layoutCycleIDs.contains(layout.id)
                    Button { setup.setCycle(layout.id, ticked: !ticked) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(layout.name).foregroundStyle(.primary)
                                Text(layout.detail).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(ticked ? SnapSpotBrand.flashCoral : Color.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(ticked ? .isSelected : [])
                }
            } footer: {
                Text(setup.layoutCycleIDs.count < 2 ? "Tick at least two Layouts to start cycling."
                     : "Each photo Session uses the next Layout, shuffled.")
            }
        }
        .navigationTitle("Cycle Layouts")
        .navigationBarTitleDisplayMode(.inline)
    }
}
