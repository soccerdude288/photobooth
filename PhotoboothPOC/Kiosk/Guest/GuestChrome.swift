import SwiftUI

// Shared guest-screen chrome. KioskRootView already draws the Status Light (hold it to open
// Operator Mode) over every guest screen; screens draw `LivePreviewLayer` themselves when they need it.

/// The Status Light: an 18 pt dot with a 5 pt halo at ~22% opacity.
/// Green steady, yellow slow pulse, red fast blink.
struct StatusLightView: View {
    let level: StatusLevel
    /// 0…1: a thin ring fills around the dot while the Operator holds it (`OperatorHoldCue` shows it too).
    var holdProgress: Double = 0

    static let diameter: CGFloat = 18
    static let halo: CGFloat = 5
    /// Distance from the top and right edges of the screen to the dot (the view's frame includes
    /// the halo, so inset the view by `edgeInset - halo`).
    static let edgeInset: CGFloat = 24

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: level == .green)) { context in
            let opacity = Self.opacity(for: level, at: context.date.timeIntervalSinceReferenceDate)
            // One ZStack: siblings directly in a TimelineView stack vertically and push the dot up.
            ZStack {
                ZStack {
                    Circle()
                        .fill(level.color.opacity(0.22))
                        .frame(width: Self.diameter + Self.halo * 2, height: Self.diameter + Self.halo * 2)
                    Circle()
                        .fill(level.color)
                        .frame(width: Self.diameter, height: Self.diameter)
                }
                .opacity(opacity)
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: Self.diameter + Self.halo * 2 + 8, height: Self.diameter + Self.halo * 2 + 8)
            }
        }
        .frame(width: Self.diameter + Self.halo * 2, height: Self.diameter + Self.halo * 2)
        .accessibilityElement()
        .accessibilityIdentifier("statusLight")
        .accessibilityValue(level.accessibilityName)
    }

    /// Steady (green), ~2 s sine pulse between 35% and 100% (yellow), 0.5 s on/off blink (red).
    static func opacity(for level: StatusLevel, at time: TimeInterval) -> Double {
        switch level {
        case .green:
            return 1
        case .yellow:
            return 0.675 + 0.325 * sin(time * .pi) // period 2 s
        case .red:
            return time.truncatingRemainder(dividingBy: 0.5) < 0.25 ? 1 : 0.15
        }
    }
}

/// Press and hold the Status Light to open Operator Mode: an invisible zone centred on the dot,
/// much larger than the dot itself so it's easy to hit.
enum OperatorEntryHold {
    static let zoneSize: CGFloat = 100
    static let duration: Duration = .seconds(2)
    static var durationSeconds: Double { Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }
    /// Allow a rolling fingertip to shift without restarting the hold; a deliberate slide away cancels.
    static let maxDrift: CGFloat = 80

    /// The hold zone in a window of `screen`, centred on the Status Light's dot
    /// (`GuestMetrics.operatorHoldZone`, the same position the dot is drawn at).
    static func zone(in screen: CGSize, safeArea: EdgeInsets = EdgeInsets()) -> CGRect {
        GuestMetrics(size: screen, safeArea: safeArea).operatorHoldZone
    }
}

/// Shown beside the hold zone while the Operator holds the Status Light, where the finger can't
/// cover it: what's happening, a bar filling over the hold, and the seconds left.
struct OperatorHoldCue: View {
    /// 0…1 through the hold.
    let progress: Double

    static let width: CGFloat = 250
    static let height: CGFloat = 64

    var body: some View {
        let left = max(0, OperatorEntryHold.durationSeconds * (1 - progress))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Opening Operator Mode")
                    .font(SnapSpotBrand.body(14, weight: .medium))
                Spacer(minLength: 8)
                Text(left > 0 ? "\(Int(left.rounded(.up))) s" : "Now")
                    .font(SnapSpotBrand.mono(13, weight: .bold))
                    .foregroundStyle(SnapSpotBrand.inkSecondary)
            }
            GeometryReader { proxy in
                Capsule().fill(SnapSpotBrand.softBackdrop.opacity(0.18))
                    .overlay(alignment: .leading) {
                        Capsule().fill(SnapSpotBrand.flashCoral).frame(width: proxy.size.width * min(1, max(0, progress)))
                    }
            }
            .frame(height: 6)
        }
        .foregroundStyle(SnapSpotBrand.softBackdrop)
        .padding(.horizontal, 16)
        .frame(width: Self.width, height: Self.height)
        .background(SnapSpotBrand.studioObsidian.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(SnapSpotBrand.electricViolet.opacity(0.55), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("operatorHoldCue")
    }

    /// The cue's centre: left of the hold zone around the dot at `light`, level with the dot, so the
    /// hand (which reaches up from below) doesn't hide it. Kept inside the window's safe area.
    static func center(light: CGPoint, metrics: GuestMetrics) -> CGPoint {
        let gap: CGFloat = 12
        let x = light.x - OperatorEntryHold.zoneSize / 2 - gap - width / 2
        let top = max(metrics.safeArea.top, 0) + 12
        return CGPoint(x: max(metrics.safeArea.leading + width / 2 + 12, x), y: max(top + height / 2, light.y))
    }
}

/// Watches the window for a touch that lands in the hold zone and stays nearby for the hold
/// duration. A plain recognizer on the window, so it never takes touches from guest buttons.
struct OperatorEntryHoldView: UIViewRepresentable {
    /// In window coordinates (the guest layer ignores the safe area, so they're the same as its own).
    let zone: CGRect
    let onBegan: () -> Void
    let onEnded: () -> Void
    let onFired: () -> Void

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.isUserInteractionEnabled = false
        view.recognizer.callbacks = self
        return view
    }

    func updateUIView(_ view: HostView, context: Context) { view.recognizer.callbacks = self }

    final class HostView: UIView {
        let recognizer = HoldRecognizer()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    final class HoldRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        var callbacks: OperatorEntryHoldView?
        private var start: CGPoint?
        private var timer: Task<Void, Never>?

        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard start == nil, touches.count == 1, let touch = touches.first, let window = view else { return fail() }
            let point = touch.location(in: window)
            guard let zone = callbacks?.zone, zone.contains(point) else { return fail() }
            start = point
            callbacks?.onBegan()
            timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: OperatorEntryHold.duration) } catch { return }
                guard let self, self.start != nil else { return }
                self.finish()
                self.callbacks?.onFired()
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let start, let touch = touches.first, let window = view else { return }
            let point = touch.location(in: window)
            if hypot(point.x - start.x, point.y - start.y) > OperatorEntryHold.maxDrift { cancelHold() }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { cancelHold() }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancelHold() }

        private func fail() { state = .failed }

        private func finish() {
            timer?.cancel()
            timer = nil
            start = nil
            state = .failed
        }

        private func cancelHold() {
            guard start != nil else { return fail() }
            finish()
            callbacks?.onEnded()
        }

        override func reset() {
            timer?.cancel()
            timer = nil
            start = nil
        }
    }
}

extension StatusLevel {
    /// systemGreen / systemYellow / systemRed.
    var color: Color {
        switch self {
        case .green: return Color(uiColor: .systemGreen)
        case .yellow: return Color(uiColor: .systemYellow)
        case .red: return Color(uiColor: .systemRed)
        }
    }

    var accessibilityName: String {
        switch self {
        case .green: return "green"
        case .yellow: return "yellow"
        case .red: return "red"
        }
    }
}

/// The live preview filling the screen (mirrored by the source; don't mirror it again).
/// Use at most one per screen: the real source is a single AVCaptureSession. For overlays that
/// need a blurred preview, blur the layer you already have.
struct LivePreviewLayer: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        // The preview fills by overflowing its frame (aspect fill). As an overlay it can't grow the
        // layout, which would push edge-pinned chrome (the Status Light) off screen.
        Color.black
            .overlay { env.preview.makeView() }
            .clipped()
            .ignoresSafeArea()
            .accessibilityIdentifier("livePreview")
    }
}

/// Placeholder body for screens not built yet: the screen's name on black.
struct ScreenPlaceholder<Accessory: View>: View {
    let name: String
    var detail: String?
    @ViewBuilder var accessory: () -> Accessory

    init(_ name: String, detail: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.name = name
        self.detail = detail
        self.accessory = accessory
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 24) {
                Text(name)
                    .font(.system(size: 64, weight: .heavy))
                    .foregroundStyle(.white)
                if let detail {
                    Text(detail)
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.6))
                }
                accessory()
            }
            .padding(48)
        }
        .accessibilityIdentifier("screen.\(name)")
    }
}

