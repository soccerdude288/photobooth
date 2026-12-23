import SwiftUI

/// Shot moment: a warm edge-glow flash that fades, then a glass capsule
/// "Nice! 2 more" / "Last one!" / "Got it!" with progress dots. Shows for about 1 s.
///
/// Behind the flash is the frozen Shot (never mirrored) when it has already downloaded. Shots are
/// pipelined, so it usually hasn't yet; then the live preview stays behind the flash. That choice
/// is made once, on appear, so the picture never jumps from the mirrored preview to the Shot.
///
/// When the Shot lands during the moment (`flow.arrivedShot`), it is decoded off the main actor to
/// this screen's pixels and cross-faded in over whatever is behind the flash: the live preview is
/// mirrored and the Shot isn't, so this is an opacity fade, not a cut, and it only ever goes from
/// the preview to the Shot. The flow doesn't wait for it: the moment lasts `timings.shotMoment`
/// whether or not the Shot arrives. A Shot that lands later shows in the next countdown's stack.
struct ShotMomentScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(\.cameraPlacement) private var cameraPlacement
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m
    @Environment(\.displayScale) private var displayScale

    @State private var appeared = false
    @State private var frozenShot: UIImage?
    /// The Shot that landed during the moment, at this screen's pixels. Fades in over the backdrop.
    @State private var arrivedImage: UIImage?
    /// Edge glow strength, 1 → 0.
    @State private var glow: Double = 1
    /// Brief warm wash over the whole frame, the "flash".
    @State private var wash: Double = 0
    @State private var showsCapsule = false

    private var shot: Int {
        if case .shotMoment(let shot) = flow.screen { return shot }
        return max(flow.currentShot, 1)
    }

    var body: some View {
        let image = appeared ? frozenShot : flow.currentShotImage
        ZStack {
            if m.isPortrait {
                PortraitStage(aspect: env.portraitPreviewAspect) {
                    PortraitCameraCue()
                } picture: {
                    backdrop(image)
                } deck: {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if showsCapsule {
                            capsule
                                .frame(maxWidth: .infinity)
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                        }
                        Spacer(minLength: 0)
                        PortraitCaptureFoot { PortraitPhotoNumber(shot: shot, total: flow.shotCount) }
                    }
                }
            } else {
                backdrop(image)
                ThemeAtmosphere()
            }

            theme.flash
                .opacity(wash)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            edgeGlow
                .opacity(glow)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if !m.isPortrait { landscapeCueAndCapsule }
        }
        .modifier(LandscapeStartOver(placement: cameraPlacement))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.ShotMoment")
        .onAppear(perform: start)
        .task(id: arrivedShotID) { await showArrivedShot() }
    }

    /// The preview, or the frozen Shot, with the Shot that lands fading in over it.
    private func backdrop(_ image: UIImage?) -> some View {
        ZStack {
            if let image {
                PhotoFillImage(image: image)
            } else {
                LivePreviewLayer()
            }
            if let arrivedImage {
                PhotoFillImage(image: arrivedImage)
                    .transition(.opacity)
            }
            // The same shape the countdown showed; over the frozen or arrived Shot, the Shot's own frame.
            FrameMask(shotNumber: shot, frozenShotAspect: (arrivedImage ?? image).flatMap {
                $0.size.height > 0 ? $0.size.width / $0.size.height : nil
            })
        }
    }

    private var landscapeCueAndCapsule: some View {
        ZStack {
            Label(cameraPlacement.lookCopy, systemImage: cameraPlacement.arrowSymbol)
                .font(theme.body(27, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, m.pick(24, compact: 16))
                .frame(height: m.pick(58, compact: 40))
                .background(.ultraThinMaterial, in: .capsule)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: cameraPlacement == .left ? .topLeading : cameraPlacement == .right ? .topTrailing : cameraPlacement == .below ? .bottom : .top)
                .padding(.top, cameraPlacement == .below ? 0 : m.pick(38, compact: m.insets.top))
                .padding(.bottom, cameraPlacement == .below ? m.pick(205, compact: m.insets.bottom + capsuleHeight + 16) : 0)
                .padding(.horizontal, cameraPlacement == .right ? cueTrailing : m.pick(36, compact: m.insets.leading))

            VStack {
                Spacer()
                if showsCapsule {
                    capsule
                        .padding(.bottom, m.pick(48, compact: m.insets.bottom))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                }
            }
        }
    }

    /// The Shot for this moment once it has downloaded, nil before.
    private var arrivedShotID: UUID? {
        guard let arrived = flow.arrivedShot, arrived.number == shot else { return nil }
        return arrived.shot.id
    }

    private func showArrivedShot() async {
        guard let arrived = flow.arrivedShot, arrived.number == shot else { return }
        let data = arrived.shot.imageData
        let box = m.isPortrait ? PortraitStageLayout(metrics: m, aspect: env.portraitPreviewAspect).picture : m.size
        let scale = displayScale
        let decoded = await Task.detached(priority: .userInitiated) {
            UncheckedBox(DisplayImage.filled(jpeg: data, box: box, scale: scale))
        }.value
        guard !Task.isCancelled, let image = decoded.value else { return }
        if reduceMotion {
            arrivedImage = image
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { arrivedImage = image }
        }
    }

    private var capsuleHeight: CGFloat { m.pick(128, compact: 72) }
    /// With the camera on the right the cue sits top right, clear of the Status Light.
    private var cueTrailing: CGFloat { m.pick(82, compact: m.size.width - m.statusLightCenter.x + 36) }

    /// 20 pt warm border with an 80 pt inner glow (at booth size).
    private var edgeGlow: some View {
        ZStack {
            Rectangle()
                .strokeBorder(theme.flash.opacity(0.45), lineWidth: m.scaled(80))
                .blur(radius: m.scaled(40))
            Rectangle()
                .strokeBorder(theme.flash.opacity(0.9), lineWidth: m.scaled(20))
        }
        .compositingGroup()
        .clipped()
    }

    private var capsule: some View {
        HStack(spacing: m.pick(24, compact: 14)) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: m.type(64)))
                .symbolRenderingMode(.palette)
                .foregroundStyle(theme.accentInk, theme.accent)
            Text(PhotoScreenText.shotMomentTitle(shot: shot, of: flow.shotCount))
                .font(theme.display(68))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            // Upright, the foot has the dots.
            if !m.isPortrait {
                PhotoProgressDots(current: shot, total: flow.shotCount, size: 18)
                    .padding(.leading, m.scaled(8))
            }
        }
        .padding(.horizontal, m.pick(48, compact: 26))
        .frame(height: capsuleHeight)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.35), radius: m.scaled(20), y: m.scaled(12))
    }

    private func start() {
        frozenShot = flow.currentShotImage
        appeared = true
        if flow.event.countdownSounds, !flow.isPinned { PhotoSounds.shutter() }

        // Pinned (screenshots): hold the design's state, glow on with the capsule.
        guard !flow.isPinned else {
            showsCapsule = true
            return
        }
        if reduceMotion {
            // No flashing: a steady, softer glow and the capsule straight away.
            glow = 0.6
            showsCapsule = true
            return
        }
        wash = 0.55
        withAnimation(.easeOut(duration: 0.35)) { wash = 0 }
        withAnimation(.easeOut(duration: 0.9).delay(0.1)) { glow = 0 }
        withAnimation(.spring(duration: 0.4, bounce: 0.35).delay(0.12)) { showsCapsule = true }
    }
}

/// Start over in its landscape place; an upright stage has it in the deck's foot.
private struct LandscapeStartOver: ViewModifier {
    @Environment(\.guestMetrics) private var m
    let placement: CameraPlacement

    func body(content: Content) -> some View {
        if m.isPortrait { content } else { content.startOverControl(placement) }
    }
}
