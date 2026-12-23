import SwiftUI

/// Minimalist dual-tone viewfinder corner brackets and 4-point flash spark for the flagship
/// `.snapSpot` Look. Leaves the top-right corner completely clear for the Status Light and keeps
/// ≥ 75% of the frame quiet Studio Obsidian.
struct SnapSpotViewfinderMotif: View {
    let look: BoothLook
    var animated: Bool = false

    @State private var sparkPhase = false

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 28
            let leg: CGFloat = 46
            let r: CGFloat = 14
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            let style = StrokeStyle(lineWidth: 3, lineCap: .square, lineJoin: .round)

            // Top-left bracket in Flash Coral (accent)
            var tl = Path()
            tl.move(to: CGPoint(x: rect.minX, y: rect.minY + leg))
            tl.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
            tl.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            tl.addLine(to: CGPoint(x: rect.minX + leg, y: rect.minY))
            context.stroke(tl, with: .color(look.accent.opacity(0.68)), style: style)

            // Bottom-left bracket in Electric Violet (spark)
            var bl = Path()
            bl.move(to: CGPoint(x: rect.minX, y: rect.maxY - leg))
            bl.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
            bl.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
            bl.addLine(to: CGPoint(x: rect.minX + leg, y: rect.maxY))
            context.stroke(bl, with: .color(look.spark.opacity(0.62)), style: style)

            // Bottom-right bracket in Electric Violet (spark)
            var br = Path()
            br.move(to: CGPoint(x: rect.maxX - leg, y: rect.maxY))
            br.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
            br.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - r), control: CGPoint(x: rect.maxX, y: rect.maxY))
            br.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - leg))
            context.stroke(br, with: .color(look.spark.opacity(0.62)), style: style)

            // Crisp 4-point flash spark tucked near top-left (never near top-right Status Light)
            let sparkCenter = CGPoint(x: rect.minX + 34, y: rect.minY + 34)
            let sparkRadius: CGFloat = 11
            var spark = Path()
            let waist = sparkRadius * 0.22
            spark.move(to: CGPoint(x: sparkCenter.x, y: sparkCenter.y - sparkRadius))
            spark.addQuadCurve(to: CGPoint(x: sparkCenter.x + sparkRadius, y: sparkCenter.y),
                               control: CGPoint(x: sparkCenter.x + waist, y: sparkCenter.y - waist))
            spark.addQuadCurve(to: CGPoint(x: sparkCenter.x, y: sparkCenter.y + sparkRadius),
                               control: CGPoint(x: sparkCenter.x + waist, y: sparkCenter.y + waist))
            spark.addQuadCurve(to: CGPoint(x: sparkCenter.x - sparkRadius, y: sparkCenter.y),
                               control: CGPoint(x: sparkCenter.x - waist, y: sparkCenter.y + waist))
            spark.addQuadCurve(to: CGPoint(x: sparkCenter.x, y: sparkCenter.y - sparkRadius),
                               control: CGPoint(x: sparkCenter.x - waist, y: sparkCenter.y - waist))
            context.fill(spark, with: .color(look.ink.opacity(sparkPhase ? 0.92 : 0.55)))
        }
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                sparkPhase = true
            }
        }
    }
}
