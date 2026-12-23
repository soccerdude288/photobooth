import SwiftUI

/// The pages of first-time setup, in order.
enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome, event, sessions, look, printing, camera, pin, operatorMode

    var id: Self { self }

    var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .event: return "Your Event"
        case .sessions: return "Sessions"
        case .look: return "Look"
        case .printing: return "Printing"
        case .camera: return "Camera position"
        case .pin: return "Operator PIN"
        case .operatorMode: return "Operator Mode"
        }
    }

    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
}

/// First-time setup: walks the Operator through the settings an Event needs (the same ones Operator
/// Mode edits, saved as they change), a PIN of their own, and how to get back
/// into Operator Mode from the booth. Shown once per device; Operator Mode can replay it.
struct OnboardingView: View {
    @Environment(KioskRouter.self) private var router
    @Environment(EventStore.self) private var store
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var step = KioskLaunch.onboardingStep ?? .welcome
    /// Held here, not on its page, so going Back and forward keeps what was typed.
    @State private var pin = OnboardingPIN()

    var body: some View {
        NavigationStack {
            page
                .operatorDestinations()
                .navigationTitle(step == .welcome ? "" : step.title)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) { controls }
        }
        .tint(SnapSpotBrand.flashCoral)
        .background(SnapSpotBrand.studioObsidian.ignoresSafeArea())
        .operatorIdleWarning()
        // Only counts when the guide was replayed from Operator Mode (`KioskRouter.noteActivity`).
        .gesture(TouchActivity { router.noteActivity() })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Onboarding")
    }

    @ViewBuilder
    private var page: some View {
        switch step {
        case .welcome: OnboardingWelcomePage()
        case .event: OnboardingEventPage()
        case .sessions: OnboardingSessionsPage()
        case .look: Form { ThemeSection() }
        case .printing: OnboardingPrintingPage()
        case .camera: OnboardingCameraPage()
        case .pin: OperatorPINForm(pin: $pin)
        case .operatorMode: OnboardingOperatorModePage()
        }
    }

    /// Back (or Set up later), progress and Continue. A phone is too narrow for one row: progress
    /// goes above the buttons there.
    private var controls: some View {
        let compact = widthClass == .compact
        return VStack(spacing: 12) {
            if compact, step != .welcome { OnboardingProgress(step: step) }
            HStack(spacing: 12) {
                if step == .welcome {
                    Button("Set up later") { router.finishOnboarding() }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .accessibilityIdentifier("onboardingSkip")
                } else if let previous = step.previous {
                    Button("Back") { go(to: previous) }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .accessibilityIdentifier("onboardingBack")
                }
                Spacer(minLength: 0)
                if !compact, step != .welcome {
                    OnboardingProgress(step: step)
                    Spacer(minLength: 0)
                }
                Button {
                    advance()
                } label: {
                    Text(continueTitle).frame(minWidth: compact ? nil : 160)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .foregroundStyle(SnapSpotBrand.inkOnCoral)
                .disabled(step == .pin && !pin.canContinue)
                .accessibilityIdentifier("onboardingContinue")
            }
        }
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.vertical, compact ? 12 : 16)
        .background(.bar)
    }

    private var continueTitle: String {
        switch step {
        case .welcome: return "Get started"
        case .pin: return pin.isEmpty ? "Keep current PIN" : "Save PIN"
        case .operatorMode: return "Start the booth"
        default: return "Continue"
        }
    }

    private func advance() {
        if step == .pin { pin.save(to: store) }
        if let next = step.next { go(to: next) } else { router.finishOnboarding() }
    }

    private func go(to next: OnboardingStep) {
        withAnimation(.snappy) { step = next }
    }
}

/// Dots for the pages after Welcome.
private struct OnboardingProgress: View {
    let step: OnboardingStep

    var body: some View {
        let pages = OnboardingStep.allCases.dropFirst()
        HStack(spacing: 6) {
            ForEach(pages) { page in
                Capsule()
                    .fill(page == step ? SnapSpotBrand.flashCoral
                          : page.rawValue < step.rawValue ? SnapSpotBrand.electricViolet
                          : SnapSpotBrand.softBackdrop.opacity(0.22))
                    .frame(width: page == step ? 22 : 8, height: 8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(step.rawValue) of \(pages.count)")
    }
}

// MARK: - Pages

private struct OnboardingWelcomePage: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                SnapSpotLogo(variant: .stackedDark, width: 170)
                VStack(spacing: 10) {
                    Text("Welcome to SnapSpot Booth")
                        .font(SnapSpotBrand.displayRelative(32, relativeTo: .largeTitle, weight: .bold))
                        .tracking(SnapSpotBrand.displayTracking(for: 32))
                        .foregroundStyle(SnapSpotBrand.softBackdrop)
                        .multilineTextAlignment(.center)
                    Text("Studio light, zero effort — ready for guests in minutes.")
                        .font(SnapSpotBrand.bodyRelative(19, relativeTo: .title3, weight: .regular))
                        .foregroundStyle(SnapSpotBrand.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 18) {
                    row("party.popper", "Name the Event and choose what guests can do")
                    row("paintpalette", "Pick a Look for the screens and prints")
                    row("printer", "Turn printing on and say where the camera sits")
                    row("lock", "Choose your own Operator PIN")
                    row("hand.tap", "Learn how to get back into Operator Mode")
                }
                .padding(20)
                .frame(maxWidth: 480, alignment: .leading)
                .background(SnapSpotBrand.obsidianElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SnapSpotBrand.obsidianBorder, lineWidth: 1))
                Text("Everything here can be changed later in Operator Mode.")
                    .font(SnapSpotBrand.bodyRelative(13, relativeTo: .footnote))
                    .foregroundStyle(SnapSpotBrand.inkSecondary)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(SnapSpotBrand.electricViolet).frame(width: 28)
        }
        .font(SnapSpotBrand.bodyRelative(16, relativeTo: .body, weight: .medium))
        .foregroundStyle(SnapSpotBrand.softBackdrop)
    }
}

private struct OnboardingEventPage: View {
    @Environment(EventStore.self) private var store
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                TextField("Name", text: $store.event.name, prompt: Text("Jess's 30th"))
                    .focused($focused)
                    .submitLabel(.done)
                    .accessibilityIdentifier("onboardingEventName")
            } header: {
                Text("Event name")
            } footer: {
                Text("One party the booth is set up for. It appears on the start screen, the prints and the Guestbook prompt. Start a new Event for each party in Operator Mode → Events.")
            }
        }
        .onAppear { if store.event.name.isEmpty || store.isFreshInstall { focused = true } }
    }
}

private struct OnboardingSessionsPage: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        Form {
            Section {
                Picker("Start button", selection: Binding(get: { store.event.primarySession },
                                                          set: { store.setPrimarySession($0) })) {
                    ForEach(SessionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Start button")
            } footer: {
                Text("The big one-tap button on the start screen. One tap and the countdown begins.")
            }

            Section {
                ForEach(SessionPreset.allCases.filter { $0 != store.event.primarySession }, id: \.self) { preset in
                    Toggle(preset.displayName, isOn: Binding(get: { store.event.extraSessions.contains(preset) },
                                                             set: { store.setExtraSession(preset, enabled: $0) }))
                }
            } header: {
                Text("Also offer")
            } footer: {
                Text("Smaller buttons next to it. Message records a short video for the hosts; it's hidden when this device can't record video.")
            }
        }
    }
}

private struct OnboardingPrintingPage: View {
    @Environment(EventStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Print Photo Sessions", isOn: $store.event.printingEnabled)
                if store.event.printingEnabled {
                    Toggle("Print only when a guest taps Print", isOn: $store.event.printsOnRequest)
                    Stepper(value: $store.event.copiesPerSession, in: 1...4) {
                        LabeledContent("Copies per Session", value: "\(store.event.copiesPerSession)")
                    }
                    NavigationLink {
                        PrinterSettingsView()
                    } label: {
                        Label("Choose printer", systemImage: "printer")
                    }
                }
            } header: {
                Text("Printing")
            } footer: {
                Text("Prints go to the DNP printer's print server (or another IPP printer) on the booth's own Wi-Fi. Join this device and the print server to that network first. GIFs and Guestbook Messages are never printed.")
            }

            if !store.event.isProtected {
                Section {
                    Toggle("Save to Photos", isOn: $store.event.saveToPhotos)
                } footer: {
                    Text("Photos, GIFs and Guestbook Messages also go to the SnapSpot Booth album in the Photos app.")
                }
            }
        }
    }
}

private struct OnboardingCameraPage: View {
    @AppStorage(CameraPlacement.defaultsKey) private var placement = CameraPlacement.above

    var body: some View {
        Form {
            Section {
                Picker("Camera position", selection: $placement) {
                    ForEach(CameraPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    Image(systemName: placement.arrowSymbol).font(.title2.bold()).foregroundStyle(SnapSpotBrand.flashCoral)
                    Text("Guests will see \u{201C}\(placement.lookCopy)\u{201D} with this arrow.")
                }
            } header: {
                Text("Where is the camera?")
            } footer: {
                Text("Where the Sony sits relative to this device, so the countdown tells guests where to look. It's how the booth is mounted, so it applies to every Event.")
            }

            Section {
                Label("Set exposure on the camera's dial and turn HDMI Info Display off.", systemImage: "camera")
                Label("Set USB Connection to PC Remote, then plug the camera into the hub.", systemImage: "cable.connector")
            } header: {
                Text("On the camera")
            } footer: {
                Text("Fine-tune shutter timing later in Operator Mode → Camera. Without a Sony, the booth switches to this device's front camera after about a minute.")
            }
        }
    }
}

/// The new PIN typed twice; saved when the Operator continues.
struct OnboardingPIN: Equatable {
    var entry = ""
    var confirmation = ""

    var isEmpty: Bool { entry.isEmpty && confirmation.isEmpty }
    var isComplete: Bool { entry.count == 4 && entry.allSatisfy(\.isASCIIDigit) }
    var matches: Bool { isComplete && entry == confirmation }
    /// Either keep the current PIN (nothing typed) or a complete, confirmed new one.
    var canContinue: Bool { isEmpty || matches }

    /// Up to four digits, whatever was pasted or typed.
    static func sanitized(_ text: String) -> String { String(text.filter(\.isASCIIDigit).prefix(4)) }
}

extension OnboardingPIN {
    @MainActor func save(to store: EventStore) {
        guard matches else { return }
        store.operatorPIN = entry
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// The PIN form: the setup guide's page and Device & tools → Operator PIN.
struct OperatorPINForm: View {
    @Environment(EventStore.self) private var store
    @Binding var pin: OnboardingPIN
    private enum Field { case entry, confirmation }
    @FocusState private var focused: Field?

    var body: some View {
        let usingDefault = store.operatorPIN == EventStore.defaultPIN
        Form {
            Section {
                SecureField("New PIN", text: Binding(get: { pin.entry }, set: { pin.entry = OnboardingPIN.sanitized($0) }))
                    .keyboardType(.numberPad)
                    .focused($focused, equals: .entry)
                    .accessibilityIdentifier("onboardingPIN")
                SecureField("Confirm PIN", text: Binding(get: { pin.confirmation }, set: { pin.confirmation = OnboardingPIN.sanitized($0) }))
                    .keyboardType(.numberPad)
                    .focused($focused, equals: .confirmation)
                    .accessibilityIdentifier("onboardingPINConfirm")
                if pin.isComplete && pin.confirmation.count == 4 && !pin.matches {
                    Label("The PINs don't match.", systemImage: "exclamationmark.circle").foregroundStyle(.red)
                } else if pin.matches {
                    Label("Ready to save.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } header: {
                Text("Four digits")
            } footer: {
                Text(usingDefault
                     ? "The booth's PIN is 1234 until you change it, and guests can guess that. Pick four digits only you know."
                     : "Leave both fields empty to keep the PIN you have.")
            }
        }
        .onChange(of: pin.entry) { _, entry in if entry.count == 4, focused == .entry { focused = .confirmation } }
        .onDisappear { focused = nil }
    }
}

private struct OnboardingOperatorModePage: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Getting back in")
                        .font(SnapSpotBrand.displayRelative(32, relativeTo: .largeTitle, weight: .bold))
                        .tracking(SnapSpotBrand.displayTracking(for: 32))
                    Text("Guests never see Operator Mode. This is how you open it from the booth.")
                        .font(SnapSpotBrand.bodyRelative(18, relativeTo: .title3))
                        .foregroundStyle(SnapSpotBrand.inkSecondary)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 32) {
                        steps.frame(maxWidth: 420, alignment: .leading)
                        OperatorEntryPractice().frame(width: 440)
                    }
                    VStack(alignment: .leading, spacing: 28) {
                        steps
                        OperatorEntryPractice()
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("The Status Light").font(.headline)
                    lightRow(.green, "Steady green", "All good.")
                    lightRow(.yellow, "Slow-pulsing yellow", "Check soon: paper low, camera reconnecting, battery low.")
                    lightRow(.red, "Fast-blinking red", "Needs you now: out of paper, printer offline, no camera.")
                    Text("Open Status in Operator Mode to read the reason.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Label("Before guests arrive, run a Test Session from Operator Mode to check the camera, Layout and printer.",
                      systemImage: "checkmark.seal")
                    .font(.callout)
            }
            .padding(32)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 18) {
            step(1, "Press and hold the Status Light", "The small dot at the top-right of the booth screen. Hold for 2 seconds; a card beside your finger counts down.")
            step(2, "Enter your Operator PIN", "The four digits from the previous page. A wrong PIN just asks again.")
            step(3, "Tap Back to booth when you're done", "Operator Mode also goes back to the booth by itself after 2 minutes without a touch.")
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(SnapSpotBrand.monoRelative(15, relativeTo: .headline, weight: .bold))
                .foregroundStyle(SnapSpotBrand.inkOnViolet)
                .frame(width: 30, height: 30)
                .background(Circle().fill(SnapSpotBrand.electricViolet))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func lightRow(_ level: StatusLevel, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            StatusLightView(level: level)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// A small booth screen with a real Status Light to practise the hold on: the same 2 s hold and
/// drift limit as the booth, then a stand-in for the PIN pad.
private struct OperatorEntryPractice: View {
    @State private var holdStart: Date?
    @State private var opened = false
    @State private var holds = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.06)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.15)))

                if opened { pinStandIn } else { idle }

                if !opened {
                    TimelineView(.animation(paused: holdStart == nil)) { context in
                        let progress = holdStart.map { min(1, context.date.timeIntervalSince($0) / OperatorEntryHold.durationSeconds) } ?? 0
                        StatusLightView(level: .green, holdProgress: progress)
                            .frame(width: OperatorEntryHold.zoneSize * 0.7, height: OperatorEntryHold.zoneSize * 0.7)
                            .contentShape(Rectangle())
                            .overlay(alignment: .trailing) {
                                if holdStart != nil {
                                    OperatorHoldCue(progress: progress)
                                        .scaleEffect(0.85, anchor: .trailing)
                                        .offset(x: -OperatorEntryHold.zoneSize * 0.7)
                                        .transition(.opacity)
                                }
                            }
                    }
                    .onLongPressGesture(minimumDuration: OperatorEntryHold.durationSeconds,
                                        maximumDistance: OperatorEntryHold.maxDrift) {
                        holds += 1
                        withAnimation(.snappy) { opened = true }
                    } onPressingChanged: { pressing in
                        withAnimation(.easeOut(duration: 0.15)) { holdStart = pressing ? Date() : nil }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Status Light")
                    .accessibilityHint("Press and hold for 2 seconds to practise opening Operator Mode")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { withAnimation(.snappy) { opened = true } }
                    .accessibilityIdentifier("onboardingPracticeLight")
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            .frame(maxWidth: 440)
            .sensoryFeedback(.success, trigger: holds)

            Text(opened ? "That's it. On the booth, the PIN pad opens here." : "Try it: hold the dot until the card fills.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var idle: some View {
        VStack(spacing: 8) {
            Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.35))
            Text("The booth's start screen").font(.subheadline).foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pinStandIn: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.title2)
            Text("Enter Operator PIN").font(.headline)
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { _ in Circle().strokeBorder(.white, lineWidth: 1.5).frame(width: 12, height: 12) }
            }
            Button("Practise again") { withAnimation(.snappy) { opened = false } }
                .buttonStyle(.glass)
                .padding(.top, 6)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }
}
