import SwiftUI

/// Greys the live preview outside the part of the next Shot the Composite keeps (`KeptRegion`), so a
/// guest can see whether they are standing inside a portrait or a landscape frame. It approximates the
/// centre crop the renderer makes. It sits directly above the preview, under everything else.
struct FrameMask: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(AppEnvironment.self) private var env
    @Environment(\.boothTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m

    /// The Shot being framed (1-based).
    let shotNumber: Int
    /// The Shot the screen before this one framed, to morph from; nil starts from this Shot's shape.
    var previousShotNumber: Int?
    /// Set over a frozen Shot (Shot moment), where the picture is the Shot itself, not the preview.
    var frozenShotAspect: CGFloat?

    /// 0 draws the previous shape, 1 this Shot's.
    @State private var morph: Double = 0
    @State private var fade: Double = 0

    private var framing: PreviewFraming? {
        frozenShotAspect.map(PreviewFraming.frozenShot(aspect:)) ?? env.preview.framing?.turned(portrait: m.isPortrait)
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let full = CGRect(origin: .zero, size: size)
            let layout = flow.currentLayout
            let target = region(shotNumber, layout: layout, in: size)
            let source = previousShotNumber.map { region($0, layout: layout, in: size) } ?? target
            let covers = target == nil && source == nil
            let from = source ?? full, to = target ?? full
            ZStack {
                MorphingHole(from: from, to: to, progress: morph, stroked: false)
                    .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                MorphingHole(from: from, to: to, progress: morph, stroked: true)
                    .stroke(theme.accent.opacity(0.85), lineWidth: 2)
                    // A shape that covers the view has no edge to draw.
                    .opacity(target == nil ? 0 : 1)
            }
            .opacity(covers ? 0 : fade)
            .accessibilityElement()
            .accessibilityLabel("Framing guide")
            .accessibilityValue(target.map(Self.describe) ?? "none")
            .accessibilityIdentifier("frameMask")
            .accessibilityHidden(covers)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear(perform: appear)
        .onChange(of: shotNumber) { _, _ in appear() }
    }

    private func region(_ number: Int, layout: Layout, in size: CGSize) -> CGRect? {
        guard let framing else { return nil }
        return KeptRegion.rect(layout: layout, shotNumber: number, framing: framing, viewSize: size)
    }

    private func appear() {
        // Pinned previews hold the finished state.
        if flow.isPinned {
            morph = 1
            fade = 1
            return
        }
        if reduceMotion {
            // No sliding shape: the mask for this Shot fades in.
            morph = 1
            fade = 0
            withAnimation(.easeOut(duration: 0.3)) { fade = 1 }
            return
        }
        fade = 1
        morph = 0
        withAnimation(.easeInOut(duration: 0.55)) { morph = 1 }
    }

    static func interpolate(from: CGRect, to: CGRect, progress: Double) -> CGRect {
        let t = CGFloat(progress)
        return CGRect(x: from.minX + (to.minX - from.minX) * t, y: from.minY + (to.minY - from.minY) * t,
                      width: from.width + (to.width - from.width) * t, height: from.height + (to.height - from.height) * t)
    }

    static func describe(_ rect: CGRect) -> String {
        "x \(Int(rect.minX.rounded())), y \(Int(rect.minY.rounded())), width \(Int(rect.width.rounded())), height \(Int(rect.height.rounded()))"
    }
}

/// The whole view with a rectangular hole that slides from one rect to another as `progress` runs 0 to 1
/// (filled with the even-odd rule), or just the hole's outline.
private struct MorphingHole: Shape {
    var from: CGRect
    var to: CGRect
    var progress: Double
    var stroked: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let hole = FrameMask.interpolate(from: from, to: to, progress: progress)
        var path = Path()
        if !stroked { path.addRect(rect) }
        path.addRect(hole)
        return path
    }
}
