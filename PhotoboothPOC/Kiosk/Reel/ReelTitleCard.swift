import SwiftUI
import UIKit

/// The reel's opening card: Event name and date on the Event's themed ground, in its bundled
/// display face and accent (with Space Mono date stamp and minimal S mark on `.snapSpot`).
enum ReelTitleCard {
    static func render(eventName: String, date: Date, theme: BoothTheme) -> CGImage? {
        let size = ReelCompositor.canvas
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let ground = UIColor(theme.ground), accent = UIColor(theme.accent), glow = UIColor(theme.glow), ink = UIColor(theme.ink)
        let fallback: PrintFallback = theme.displayDesign == .serif ? .serif : theme.displayDesign == .rounded ? .rounded : .sans
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let cg = renderer.cgContext
            ground.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            // A soft pool of the theme's glow behind the name (restrained on Studio Obsidian).
            let glowAlpha: CGFloat = theme.id == .snapSpot ? 0.18 : 0.55
            let colors = [glow.withAlphaComponent(glowAlpha).cgColor, glow.withAlphaComponent(0).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawRadialGradient(gradient, startCenter: CGPoint(x: size.width / 2, y: size.height / 2), startRadius: 0,
                                      endCenter: CGPoint(x: size.width / 2, y: size.height / 2), endRadius: size.width * 0.5, options: [])
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            let nameFont = PrintFonts.font(theme.displayFace.family, size: 128,
                                           weight: UIFont.Weight(theme.displayWeight), fallback: fallback, heavy: true)
            let nameColor = theme.id == .snapSpot ? ink : accent
            let nameKern: CGFloat = theme.id == .snapSpot ? -128 * 0.02 : 0
            let nameText = NSAttributedString(string: eventName, attributes: [
                .font: nameFont, .foregroundColor: nameColor, .kern: nameKern, .paragraphStyle: paragraph,
            ])
            let maxWidth = size.width - 320
            let nameBox = nameText.boundingRect(with: CGSize(width: maxWidth, height: 520), options: [.usesLineFragmentOrigin], context: nil)

            let dateFont = theme.monoFace != nil
                ? SnapSpotBrand.uiMonoFont(size: 36, bold: false)
                : PrintFonts.font(theme.bodyFace.family, size: 40, weight: .medium, fallback: .sans, heavy: false)
            let dateKern: CGFloat = theme.monoFace != nil ? 36 * 0.12 : 6
            let dateText = NSAttributedString(string: date.formatted(date: .long, time: .omitted).uppercased(), attributes: [
                .font: dateFont, .foregroundColor: ink.withAlphaComponent(0.78),
                .kern: dateKern, .paragraphStyle: paragraph,
            ])

            let markSize: CGFloat = theme.id == .snapSpot ? 120 : 0
            let markGap: CGFloat = markSize > 0 ? 48 : 0
            let blockHeight = markSize + markGap + nameBox.height + 56 + 4 + 56 + 48
            var y = (size.height - blockHeight) / 2

            if markSize > 0, let mark = SnapSpotLogoVariant.markDark.uiImage() {
                let aspect = mark.size.width / max(mark.size.height, 1)
                let w = aspect >= 1 ? markSize : markSize * aspect
                let h = aspect >= 1 ? markSize / aspect : markSize
                mark.draw(in: CGRect(x: (size.width - w) / 2, y: y, width: w, height: h))
                y += markSize + markGap
            }

            nameText.draw(with: CGRect(x: 160, y: y, width: maxWidth, height: nameBox.height + 4), options: [.usesLineFragmentOrigin], context: nil)
            y += nameBox.height + 56
            accent.setFill()
            cg.fill(CGRect(x: size.width / 2 - 70, y: y, width: 140, height: 4))
            y += 60
            dateText.draw(with: CGRect(x: 160, y: y, width: maxWidth, height: 56), options: [], context: nil)
        }
        return image.cgImage
    }
}
