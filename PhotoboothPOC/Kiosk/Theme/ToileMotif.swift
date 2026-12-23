import SwiftUI

/// Toile's stationery border: a concave-notched periwinkle hairline keyline framed by hand-etched
/// botanical clusters blooming inward from the top-left and bottom-right corners (with a whisper
/// sprig in the bottom-left), crossing the keyline as on an engraved invitation. The
/// top-right corner stays completely clear for the Status Light and the centre stays clear for faces.
///
/// `animated` lets the botanical sprays breathe almost imperceptibly (Attract only, never under
/// Reduce Motion or a pinned preview); otherwise everything sits still at time zero.
struct ToileMotif: View {
    let look: BoothLook
    var animated = false
    @State private var start = Date()

    /// The Status Light's corner, which no engraving enters.
    static func statusLightZone(in size: CGSize) -> CGRect {
        CGRect(x: size.width - 220, y: 0, width: 220, height: 220)
    }

    /// Keyline frame inset from the design canvas edges.
    static func frameRect(in size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: 24, dy: 24)
    }

    /// Subtle sway angle (degrees) at `time` seconds in. Zero at time zero; capped at ±1.1°.
    static func swayDegrees(at time: Double, phase: Double = 0) -> Double {
        guard time > 0 else { return 0 }
        return sin(time * (2 * .pi / 9.0) + phase) * 0.95
    }

    /// Top-left corner cluster placement in a motif of `size`, clear of the centre and Status Light.
    static func topLeftCluster(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height) * 0.44
        return CGRect(x: -side * 0.05, y: -side * 0.05, width: side, height: side)
    }

    /// Bottom-right corner cluster placement in a motif of `size`.
    static func bottomRightCluster(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height) * 0.44
        return CGRect(x: size.width - side * 0.95, y: size.height - side * 0.95, width: side, height: side)
    }

    var body: some View {
        ZStack {
            Canvas { context, size in
                let outer = Self.frameRect(in: size)
                let keyline = Path(ToileArt.notchedRect(outer, radius: 14))
                context.stroke(keyline, with: .color(look.accent.opacity(0.52)),
                               style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                let inner = Path(ToileArt.notchedRect(outer.insetBy(dx: 7, dy: 7), radius: 10))
                context.stroke(inner, with: .color(look.spark.opacity(0.32)),
                               style: StrokeStyle(lineWidth: 0.9, lineJoin: .round))
            }

            if animated {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { timeline in
                    botanicalLayer(time: timeline.date.timeIntervalSince(start))
                }
            } else {
                botanicalLayer(time: 0)
            }
        }
    }

    private func botanicalLayer(time: Double) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let tl = Self.topLeftCluster(in: size)
            let br = Self.bottomRightCluster(in: size)
            let swayTL = Self.swayDegrees(at: time, phase: 0)
            let swayBR = Self.swayDegrees(at: time, phase: .pi * 0.65)

            ZStack(alignment: .topLeading) {
                // Top-left engraved peony & hellebore cluster, gently crossing the keyline.
                Image(ToileArt.Cutting.cornerTL.rawValue)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(look.spark.opacity(0.84))
                    .frame(width: tl.width, height: tl.height)
                    .rotationEffect(.degrees(swayTL), anchor: .topLeading)
                    .position(x: tl.midX, y: tl.midY)

                // Bottom-right engraved ranunculus & foliage cluster.
                Image(ToileArt.Cutting.cornerBR.rawValue)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(look.spark.opacity(0.84))
                    .frame(width: br.width, height: br.height)
                    .rotationEffect(.degrees(swayBR), anchor: .bottomTrailing)
                    .position(x: br.midX, y: br.midY)

                // Delicate accent sprig rising quietly from the bottom-left margin.
                let sprigH = min(size.width, size.height) * 0.28
                let sprigW = sprigH * (2.0 / 3.0)
                Image(ToileArt.Cutting.sprig.rawValue)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(look.spark.opacity(0.52))
                    .frame(width: sprigW, height: sprigH)
                    .rotationEffect(.degrees(22 + swayTL * 0.7), anchor: .bottom)
                    .position(x: sprigW * 0.42, y: size.height - sprigH * 0.44)
            }
        }
    }
}
