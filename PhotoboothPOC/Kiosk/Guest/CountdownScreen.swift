import SwiftUI

/// The live preview stays central; completed Shots settle into a small corner stack.
struct CountdownScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.cameraPlacement) private var cameraPlacement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m
    @Environment(AppEnvironment.self) private var env
    @State private var ringFraction: Double = 1
    @State private var thumbnailsSettled = false

    private var shot: Int {
        if case .countdown(let shot, _) = flow.screen { return shot }
        return max(flow.currentShot, 1)
    }
    private var remaining: Int {
        if case .countdown(_, let remaining) = flow.screen { return remaining }
        return 0
    }

    var body: some View {
        Group {
            if m.isPortrait { portrait } else { landscape }
        }
        // The jump scare covers everything, Start over included, until the flash.
        .overlay { if flow.scareShowing { JumpScareView(pinned: flow.isPinned) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.Countdown")
        .onAppear {
            thumbnailsSettled = flow.isPinned || reduceMotion
            guard !thumbnailsSettled else { return }
            withAnimation(.spring(duration: 0.7, bounce: 0.18).delay(0.35)) { thumbnailsSettled = true }
        }
        .onChange(of: remaining, initial: true) { _, newValue in secondStarted(remaining: newValue) }
    }

    /// Upright: the whole picture on top, the ring below it, so nothing covers a face.
    private var portrait: some View {
        PortraitStage(aspect: env.portraitPreviewAspect) {
            PortraitCameraCue()
        } picture: {
            ZStack {
                LivePreviewLayer()
                FrameMask(shotNumber: shot, previousShotNumber: shot - 1)
            }
        } deck: {
            PortraitCountdownDeck(remaining: remaining, fraction: ringFraction, identifier: "countdownDigits") {
                if let hint = poseHint {
                    PoseHintCard(hint: hint, pinned: flow.isPinned).transition(.opacity)
                }
            } trailing: {
                let taken = Array(flow.shotThumbnails.prefix(max(shot - 1, 0)))
                if !taken.isEmpty { PortraitShotPile(images: taken, total: flow.shotCount).transition(.opacity) }
            } foot: {
                PortraitCaptureFoot { PortraitPhotoNumber(shot: shot, total: flow.shotCount) }
            }
        }
    }

    private var landscape: some View {
        ZStack {
            LivePreviewLayer()
            // Greys what the Composite will crop; it morphs from the last Shot's shape (none before the first).
            FrameMask(shotNumber: shot, previousShotNumber: shot - 1)
            ThemeAtmosphere()
            ZStack {
                PhotoCountdownRing(fraction: ringFraction, lineWidth: theme.ringThickness)
                    .frame(width: ringSize, height: ringSize)
                Text("\(remaining)")
                    .font(theme.countdownNumeral(m.pick(390, compact: ringSize * 390 / 570)))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .shadow(color: theme.glow.opacity(0.8), radius: m.scaled(36))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduceMotion ? nil : theme.countdownMotion, value: remaining)
                    .accessibilityLabel("\(remaining)")
                    .accessibilityIdentifier("countdownDigits")
            }
            .offset(x: cameraPlacement == .left ? -ringShift : cameraPlacement == .right ? ringShift : 0,
                    y: 0)

            VStack {
                if cameraPlacement == .below {
                    photoNumberCapsule.padding(.top, m.pick(38, compact: m.insets.top))
                    Spacer()
                    cameraCue.padding(.bottom, m.pick(30, compact: m.insets.bottom))
                } else {
                    cameraCue.padding(.top, m.pick(38, compact: m.insets.top))
                    Spacer()
                    photoNumberCapsule.padding(.bottom, m.pick(36, compact: m.insets.bottom))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: cameraPlacement == .left ? .leading : cameraPlacement == .right ? .trailing : .center)
            .padding(.leading, m.pick(38, compact: m.insets.leading))
            .padding(.trailing, m.pick(38, compact: cueTrailing))

            if let hint = poseHint {
                PoseHintCard(hint: hint, pinned: flow.isPinned)
                    .poseHintPlacement(cameraPlacement)
                    .transition(.opacity)
            }

            if !flow.shotThumbnails.isEmpty {
                ShotPreviewStack(images: Array(flow.shotThumbnails.prefix(max(shot - 1, 0))), total: flow.shotCount, settled: thumbnailsSettled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: cameraPlacement == .left ? .bottomTrailing : .bottomLeading)
                    .padding(.leading, m.pick(48, compact: m.insets.leading + 8))
                    .padding(.trailing, m.pick(48, compact: m.insets.trailing + 8))
                    .padding(.bottom, m.pick(130, compact: m.insets.bottom + capsuleHeight + 24))
            }
        }
        .startOverControl(cameraPlacement)
    }

    /// The Pose Hint for this Shot, until the countdown's last second.
    private var poseHint: PoseHint? {
        PoseHintRules.isVisible(enabled: flow.event.poseHints, remaining: remaining) ? flow.currentPoseHint : nil
    }

    /// Toward the camera when it's at a side.
    private var ringShift: CGFloat { m.pick(130, compact: m.size.width * 0.15) }
    private var capsuleHeight: CGFloat { m.pick(68, compact: 40) }
    /// On a phone the ring fills the height between the cue and the photo number.
    private var ringSize: CGFloat {
        m.pick(570, compact: m.size.height - 2 * (max(m.insets.top, m.insets.bottom) + capsuleHeight + 6))
    }
    /// On a phone the cue, at the top right, keeps clear of the Status Light.
    private var cueTrailing: CGFloat {
        cameraPlacement == .right ? m.size.width - m.statusLightCenter.x + 36 : m.insets.trailing
    }

    private var cameraCue: some View {
        Label(cameraPlacement.lookCopy, systemImage: cameraPlacement.arrowSymbol)
            .font(theme.body(30, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, m.pick(28, compact: 16))
            .frame(height: m.pick(66, compact: 40))
            .background(.ultraThinMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(theme.accent.opacity(0.6), lineWidth: 1) }
    }

    private var photoNumberCapsule: some View {
        HStack(spacing: m.pick(20, compact: 12)) {
            Text(PhotoScreenText.photoNumber(shot: shot, of: flow.shotCount))
                .textCase(theme.monoFace != nil ? .uppercase : nil)
                .tracking(theme.monoFace != nil ? theme.monoTracking(for: 26) : 0)
            PhotoProgressDots(current: shot, total: flow.shotCount, size: 16)
        }
        .font(theme.monoFace != nil ? theme.mono(26, weight: .bold) : theme.body(30, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, m.pick(30, compact: 18))
        .frame(height: capsuleHeight)
        .background(.ultraThinMaterial, in: .capsule)
    }

    private func secondStarted(remaining: Int) {
        if flow.event.countdownSounds, !flow.isPinned, remaining > 0 { PhotoSounds.tick() }
        let total = flow.countdownTotal
        var snap = Transaction(); snap.disablesAnimations = true
        withTransaction(snap) { ringFraction = PhotoScreenText.ringFraction(remaining: remaining, total: total) }
        guard !reduceMotion, !flow.isPinned else { return }
        withAnimation(.linear(duration: 1)) {
            ringFraction = PhotoScreenText.ringFraction(remaining: remaining - 1, total: total)
        }
    }
}

private struct ShotPreviewStack: View {
    @Environment(\.boothTheme) private var theme
    @Environment(\.guestMetrics) private var m
    let images: [UIImage]
    let total: Int
    let settled: Bool

    var body: some View {
        ZStack {
            ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: m.scaled(settled ? 190 : 330), height: m.scaled(settled ? 128 : 220))
                    .clipShape(RoundedRectangle(cornerRadius: m.scaled(14)))
                    .overlay { RoundedRectangle(cornerRadius: m.scaled(14)).strokeBorder(.white.opacity(0.75), lineWidth: m.pick(5, compact: 3)) }
                    .rotationEffect(.degrees(settled ? Double(index - 1) * 9 : 0))
                    .offset(x: settled ? m.scaled(CGFloat(index * 12)) : 0, y: settled ? m.scaled(CGFloat(index * -7)) : 0)
                    .shadow(color: .black.opacity(0.7), radius: m.scaled(15), y: m.scaled(10))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Text("\(images.count) of \(total)")
                .font(theme.mono(19, weight: .bold))
                .tracking(theme.monoFace != nil ? theme.monoTracking(for: 19) : 0)
                .textCase(theme.monoFace != nil ? .uppercase : nil)
                .foregroundStyle(theme.accentInk)
                .padding(.horizontal, m.pick(14, compact: 9))
                .padding(.vertical, m.pick(7, compact: 4))
                .background(theme.accent, in: .capsule)
                .offset(x: m.scaled(10), y: m.pick(18, compact: 12))
        }
        .accessibilityLabel("\(images.count) Shots taken")
    }
}

extension BoothLook {
    /// The big countdown digit (Countdown, GIF countdown, Get ready) in the Look's display face,
    /// read from a couple of metres away: a variable face counts in bold (heavy stays heavy), and
    /// Black Tie, whose Poiret One is a hairline, counts in its body face as its buttons do.
    /// `size` is already sized for the window (it follows the ring), so it isn't scaled again.
    func countdownNumeral(_ size: CGFloat) -> Font {
        if let monoFace { return monoFace.font(size, weight: .bold) }
        if id == .blackTie { return bodyFace.font(size, weight: .semibold) }
        guard displayFace.variable else { return displayFace.font(size, weight: displayWeight) }
        return displayFace.font(size, weight: displayWeight == .heavy || displayWeight == .black ? displayWeight : .bold)
    }
}
