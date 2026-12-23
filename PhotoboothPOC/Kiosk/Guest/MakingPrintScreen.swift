import SwiftUI

/// Shows the captured Shots while the Composite develops, and a bar that eases toward the end,
/// so it feels busy however long the Composite takes.
///
/// Cards appear as Shots arrive; no empty placeholders are drawn.
struct MakingPrintScreen: View {
    @Environment(SessionFlow.self) private var flow
    @Environment(\.boothTheme) private var theme
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.guestMetrics) private var m

    @State private var progress: Double = 0.06
    @State private var fanned = false

    var body: some View {
        ZStack {
            if theme.isLightGround {
                LookGround()
                LookMotif(animated: false).opacity(0.35)
            } else {
                theme.ground.ignoresSafeArea()
                ThemeAtmosphere()
            }
            VStack(spacing: m.scaled(56)) {
                // A phone has room for the fan a little larger than the rest of the screen's scale.
                let fanScale = m.isPortrait ? min(1.1, m.content.width / 640) : m.pick(1, compact: m.scale * 1.2)
                PhotoFan(images: flow.shotThumbnails, fanned: fanned, accent: theme.accent, scale: fanScale)
                    .frame(width: 640 * fanScale, height: 300 * fanScale)
                VStack(spacing: m.scaled(28)) {
                    Text(headline)
                        .font(theme.display(80))
                        .tracking(-0.8)
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(m.isPortrait ? 2 : 1)
                        .minimumScaleFactor(0.7)
                    PhotoProgressBar(fraction: progress, height: m.pick(10, compact: 6), trackOpacity: 0.36, fill: theme.accent)
                        .frame(width: m.pick(480, compact: 300))
                        .accessibilityElement()
                        .accessibilityLabel(headline.replacingOccurrences(of: "…", with: ""))
                        .accessibilityIdentifier("makingPrintProgress")
                }
            }
            .padding(.leading, m.pick(48, compact: m.insets.leading))
            .padding(.trailing, m.pick(48, compact: m.insets.trailing))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.MakingPrint")
        .onAppear(perform: start)
    }

    /// No print is coming when the Event doesn't print or the printer isn't ready (`SessionFlow.isDigitalOnly`).
    private var headline: String {
        if flow.isDigitalOnly { return "Getting your photo ready…" }
        return flow.event.printingEnabled && !flow.printsOnRequest ? "Making your print…" : "Developing your photo…"
    }

    private func start() {
        if flow.isPinned {
            progress = 0.7
            fanned = true
            return
        }
        if reduceMotion {
            fanned = true
        } else {
            withAnimation(.spring(duration: 0.7, bounce: 0.3)) { fanned = true }
        }
        withAnimation(.easeOut(duration: 4)) { progress = 0.92 }
    }
}

/// A Single is centred; a Collage fans out only the Shots that have arrived.
private struct PhotoFan: View {
    let images: [UIImage]
    var fanned: Bool
    let accent: Color
    /// 1 on the booth: the positions and sizes below are the design's.
    var scale: CGFloat = 1

    private struct Slot {
        let center: CGPoint
        let angle: Double
        let index: Int
    }

    /// Draw order: left, right, then centre on top (positions from the design, in a 640×300 box).
    private let slots = [
        Slot(center: CGPoint(x: 190, y: 150), angle: -9, index: 0),
        Slot(center: CGPoint(x: 450, y: 150), angle: 8, index: 1),
        Slot(center: CGPoint(x: 320, y: 130), angle: 0, index: 2),
    ]
    private let stacked = CGPoint(x: 320, y: 140)

    var body: some View {
        ZStack {
            ForEach(Array(images.prefix(3).enumerated()), id: \.offset) { index, image in
                let slot = slots[index]
                card(image: image, onTop: images.count == 1 || index == 2)
                    .rotationEffect(.degrees(images.count == 1 ? 0 : fanned ? slot.angle : 0))
                    .position(scaled(images.count == 1 ? CGPoint(x: 320, y: 150) : fanned ? slot.center : stacked))
            }
        }
        .animation(.easeOut(duration: 0.3), value: images.count)
        .accessibilityHidden(true)
    }

    private func scaled(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale, y: point.y * scale) }

    private func card(image: UIImage, onTop: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22 * scale, style: .continuous)
        // Landscape Shots from the Main Camera; upright ones from the front camera of an upright booth.
        let upright = image.size.height > image.size.width
        let long: CGFloat = images.count == 1 ? 400 : 300, short: CGFloat = images.count == 1 ? 267 : 200
        let width = upright ? short * 0.95 : long, height = upright ? long * 0.8 : short
        return Color(white: 0.11)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
            .frame(width: width * scale, height: height * scale)
            .clipShape(shape)
            .overlay { shape.strokeBorder(images.count == 1 ? accent.opacity(0.75) : .white.opacity(onTop ? 0.22 : 0.18), lineWidth: images.count == 1 ? 3 : 1) }
            .shadow(color: .black.opacity(onTop ? 0.7 : 0.6), radius: (onTop ? 30 : 25) * scale, y: (onTop ? 24 : 20) * scale)
    }
}
