import SwiftUI

/// The share UI shown over Review: AirDrop, Email me (not on a Protected Event), Done. A dim backdrop with one glass card;
/// never system UI that exposes accounts (the AirDrop sheet is restricted to AirDrop).
///
/// Every touch tells the flow (`noteGuestTouch`), so the booth only moves on after the guest
/// has walked away.
struct ShareOptionsView: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(EventStore.self) private var store
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m

    let item: ShareItem
    var initialStage: ShareStage = .options
    var onClose: () -> Void

    @State private var stage: ShareStage
    @State private var email: String
    @State private var showEmailError = false
    @State private var receiptError: String?
    @State private var showingAirDrop = false
    @State private var sheetHeight: CGFloat = 0
    @FocusState private var emailFocused: Bool

    init(item: ShareItem, initialStage: ShareStage = .options, onClose: @escaping () -> Void) {
        self.item = item
        self.initialStage = initialStage
        self.onClose = onClose
        _stage = State(initialValue: initialStage)
        _email = State(initialValue: initialStage == .email ? "alex@example.com" : "")
    }

    var body: some View {
        Group {
            if m.isPortrait { sheet } else { overlay }
        }
        .simultaneousGesture(TapGesture().onEnded { flow.noteGuestTouch() })
        .sheet(isPresented: $showingAirDrop) {
            AirDropSheet(item: item) {
                showingAirDrop = false
                onClose()
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: showingAirDrop) { _, _ in flow.noteGuestTouch() }
        .onChange(of: email) { _, _ in
            flow.noteGuestTouch()
            showEmailError = false
            receiptError = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shareOverlay")
    }

    @ViewBuilder private var stageContent: some View {
        switch stage {
        case .options: options
        case .email: emailEntry
        case .sent: sent
        }
    }

    /// Upright: a sheet as tall as its content, on the Look's ground.
    private var sheet: some View {
        VStack(spacing: m.pick(28, compact: 18)) { stageContent }
            .padding(.horizontal, m.pick(44, compact: 20))
            .padding(.top, m.pick(48, compact: 32))
            .padding(.bottom, m.pick(32, compact: 12))
            .frame(maxWidth: m.pick(640, compact: .infinity))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
            .presentationDetents([.height(max(sheetHeight, 200))])
            .presentationSizing(.fitted)
            .presentationDragIndicator(.visible)
            .presentationBackground { theme.ground }
            .environment(\.colorScheme, theme.isLightGround ? .light : .dark)
    }

    private var overlay: some View {
        ZStack {
            theme.ground.opacity(0.94)
                .ignoresSafeArea()
                .onTapGesture {}
            if !theme.isLightGround { ThemeAtmosphere() }
            VStack(spacing: m.scaled(32)) {
                stageContent
            }
            .padding(stage == .email ? m.pick(32, compact: 12) : m.pick(42, compact: 20))
            .frame(width: cardWidth)
            .background {
                let shape = RoundedRectangle(cornerRadius: m.scaled(theme.cornerRadius))
                if theme.isLightGround {
                    shape.fill(theme.card)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: m.scaled(theme.cornerRadius)).strokeBorder(theme.accent.opacity(0.6), lineWidth: 2) }
            .shadow(color: theme.glow.opacity(0.3), radius: m.scaled(35), y: m.scaled(20))
            // The keyboard covers the lower half (more on a phone); keep the card in the upper part.
            .frame(maxHeight: .infinity, alignment: stage == .email ? .top : .center)
            .padding(.top, stage == .email ? m.pick(24, compact: m.insets.top) : 0)
        }
        .ignoresSafeArea(.keyboard)
    }

    /// On a phone the email card, at the top, is as wide as it can be while keeping clear of the
    /// Status Light; the other stages keep a narrower card.
    private var cardWidth: CGFloat {
        guard m.isCompact else { return 760 }
        guard stage == .email else { return min(m.content.width, 620) }
        let lightClearance = m.size.width - m.statusLightCenter.x + 30
        return m.size.width - 2 * max(lightClearance, m.insets.trailing)
    }

    // MARK: Options

    private var options: some View {
        VStack(spacing: m.pick(28, compact: 14)) {
            Text("Send it to your phone")
                .font(theme.display(56))
                .tracking(theme.displayTracking(for: 56))
                .foregroundStyle(theme.ink)
            // A phone is too short for two rows: the choices sit side by side.
            // A Protected Event keeps no guest email addresses.
            if m.isShort {
                HStack(spacing: 14) {
                    airDropChoice
                    if !store.event.isProtected { emailChoice }
                }
            } else {
                airDropChoice
                if !store.event.isProtected { emailChoice }
            }
            Button(action: onClose) {
                Text("Done")
                    .font(theme.body(40, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity, minHeight: m.buttonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("shareDone")
        }
    }

    private var airDropChoice: some View {
        ShareChoiceButton(title: "AirDrop", subtitle: "Instant drop to a phone nearby", symbol: "dot.radiowaves.left.and.right",
                          identifier: "shareAirDrop") {
            showingAirDrop = true
        }
    }

    private var emailChoice: some View {
        ShareChoiceButton(title: "Email me", subtitle: "Delivered right after the Event", symbol: "envelope.fill",
                          identifier: "shareEmailMe") {
            stage = .email
            emailFocused = true
        }
    }

    // MARK: Email

    private var normalizedEmail: String? { EmailAddress.normalized(email) }

    private var emailEntry: some View {
        // Compact: the on-screen keyboard covers the lower half of a landscape iPad, so the
        // field, Send and Back all sit above it. On a phone it covers more than half, so Back,
        // the field and Send share one row at the top and the hint carries the title.
        VStack(spacing: m.pick(20, compact: 8)) {
            if m.isShort {
                HStack(spacing: 10) {
                    emailBack
                    emailField
                }
            } else {
                HStack(spacing: 16) {
                    emailBack
                    Text("Email me my \(item.noun)")
                        .font(theme.display(36))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                }
                emailField
                if m.isPortrait { emailSend }
            }
            Text(receiptError ?? (showEmailError ? "That doesn't look like an email address" : emailHint))
                .font(theme.body(28, weight: .medium))
                .foregroundStyle(showEmailError || receiptError != nil ? Color.orange : theme.ink.opacity(0.7))
                .multilineTextAlignment(.center)
                .lineLimit(m.isShort ? 1 : nil)
                .minimumScaleFactor(m.isShort ? 0.8 : 1)
                .frame(minHeight: m.scaled(36))
        }
        .onAppear { emailFocused = true }
    }

    private var emailHint: String {
        m.isShort ? "Email me my \(item.noun): we'll send it after the party" : "We'll email it to you after the party"
    }

    private var emailBack: some View {
        Button {
            flow.noteGuestTouch()
            emailFocused = false
            stage = .options
        } label: {
            Label("Back", systemImage: "chevron.left")
                .font(theme.body(32, weight: .semibold))
                .foregroundStyle(theme.ink)
                .padding(.horizontal, m.pick(28, compact: 12))
                .frame(width: m.pick(170, compact: 104), height: m.pick(80, compact: 56))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityIdentifier("shareEmailBack")
    }

    private var emailField: some View {
        HStack(spacing: m.pick(16, compact: 10)) {
            TextField("", text: $email, prompt: Text("your@email.com").foregroundStyle(theme.ink.opacity(0.45)))
                .font(theme.body(44, weight: .medium))
                .foregroundStyle(theme.ink)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($emailFocused)
                .onSubmit(send)
                .padding(.horizontal, m.pick(24, compact: 14))
                .frame(height: fieldHeight)
                .background(RoundedRectangle(cornerRadius: m.scaled(28)).fill(theme.ink.opacity(theme.isLightGround ? 0.06 : 0.14)))
                .overlay(RoundedRectangle(cornerRadius: m.scaled(28)).stroke(showEmailError ? Color.orange : theme.accent.opacity(0.6), lineWidth: 2))
                .accessibilityIdentifier("shareEmailField")
            if !m.isPortrait { emailSend }
        }
    }

    /// Beside the field, or upright under it, as wide as the sheet.
    private var emailSend: some View {
        Button(action: send) {
            Text("Send")
                .font(theme.body(40, weight: .bold))
                .foregroundStyle(theme.accentInk)
                .frame(width: m.isPortrait ? nil : m.pick(190, compact: 110), height: fieldHeight)
                .frame(maxWidth: m.isPortrait ? .infinity : nil)
                .background(Capsule().fill(theme.accent.opacity(normalizedEmail == nil ? 0.45 : 1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("shareEmailSend")
    }

    private var fieldHeight: CGFloat { m.pick(104, compact: 56) }

    private func send() {
        flow.noteGuestTouch()
        guard let address = normalizedEmail else {
            showEmailError = true
            return
        }
        // Test Sessions leave nothing behind.
        if !flow.isTestSession {
            // Emergency/preview copies can be sent by AirDrop but aren't in the Event export
            // used to fulfil email requests. Do not promise an email for one of those files.
            let expectedFolder = store.eventDirectory.appendingPathComponent(item.kind == .photo ? "Composites" : "Gifs")
            guard StoragePath.components(item.fileURL.deletingLastPathComponent()) == StoragePath.components(expectedFolder) else {
                receiptError = "Please try AirDrop or ask the host for your \(item.noun)."
                return
            }
            let record = ShareRecord(email: address, fileName: item.fileName, kind: item.kind, eventID: store.event.id)
            do { try store.addShareRecord(record) }
            catch {
                receiptError = "We couldn't save your request. Please try again or use AirDrop."
                return
            }
        }
        emailFocused = false
        stage = .sent
    }

    // MARK: Sent

    private var sent: some View {
        VStack(spacing: m.scaled(28)) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: m.type(120)))
                .foregroundStyle(theme.accent)
            Text("Got it!")
                .font(theme.display(64))
                .foregroundStyle(theme.ink)
            Text("We'll email it to you after the party")
                .font(theme.body(36, weight: .medium))
                .foregroundStyle(theme.ink.opacity(0.7))
                .multilineTextAlignment(.center)
            Button(action: onClose) {
                Text("Done")
                    .font(theme.body(40, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity, minHeight: m.buttonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("shareSentDone")
        }
        .task {
            // Advances by itself, like everything else the guest sees.
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { onClose() }
        }
    }
}

/// A big glass row button: symbol, title, one-line hint.
private struct ShareChoiceButton: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    let title: String
    let subtitle: String
    let symbol: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: m.pick(28, compact: 12)) {
                Image(systemName: symbol)
                    .font(.system(size: m.type(52), weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: m.pick(80, compact: 36))
                VStack(alignment: .leading, spacing: m.pick(4, compact: 2)) {
                    Text(title)
                        .font(theme.display(48))
                        .foregroundStyle(theme.ink)
                    Text(subtitle)
                        .font(theme.body(28, weight: .medium))
                        .foregroundStyle(theme.ink.opacity(0.7))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, m.pick(36, compact: 20))
            .frame(maxWidth: .infinity, minHeight: m.pick(130, compact: 84))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .overlay { Capsule().strokeBorder(theme.accent.opacity(0.35), lineWidth: 1.5) }
        .accessibilityIdentifier(identifier)
    }
}
