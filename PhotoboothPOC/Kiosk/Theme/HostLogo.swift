import SwiftUI
import UIKit

/// The Event's host logo or monogram, when it has one. Draws nothing otherwise.
struct HostLogoView: View {
    @Environment(EventStore.self) private var store
    @Environment(\.boothLook) private var look
    @Environment(\.guestMetrics) private var metrics
    /// At booth size; a guest screen on a phone shrinks it.
    var maxHeight: CGFloat = 150
    /// Which variant to draw: the start screen's or the thank-you screen's.
    var place: LogoPlace = .start

    var body: some View {
        if let image = store.logoImage(for: place) {
            HostLogoImage(image: image, backing: store.logoBacking(for: place), height: metrics.scaled(maxHeight))
                .accessibilityLabel("Host logo")
                .accessibilityIdentifier("hostLogo")
        }
    }
}

/// One logo variant as the start and thank-you screens draw it: with the screen's own soft shadow when the
/// variant has no backing, else fitted by its content (`BackedLogoImage`). `HostLogoView` draws the Event's;
/// the Logo lab draws candidates through it too.
struct HostLogoImage: View {
    @Environment(\.boothLook) private var look
    let image: UIImage
    let backing: LogoTreatment.Backing
    /// The tallest the mark may be; it may be up to three times as wide.
    let height: CGFloat

    var body: some View {
        if backing == .none {
            // No backing in the variant: the screen's own soft shadow, as before variants.
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: height * 3, maxHeight: height)
                .shadow(color: look.isLightGround ? look.ink.opacity(0.14) : .black.opacity(0.4),
                        radius: look.isLightGround ? 6 : 10, y: look.isLightGround ? 2 : 4)
        } else {
            BackedLogoImage(image: image, padding: LogoPlacement.padding(of: image, backing: backing))
                .frame(maxWidth: height * 3, maxHeight: height)
        }
    }
}

/// A variant that carries its own backing (and so no screen shadow): its content (the image less its
/// baked padding) is fitted the way an unbacked logo is, and the padding hangs outside the frame, so
/// the mark keeps its size and the layout around it does not move (`LogoPlacement`).
private struct BackedLogoImage: View {
    let image: UIImage
    /// In the image's points.
    let padding: CGFloat

    var body: some View {
        let content = CGSize(width: max(image.size.width - 2 * padding, 1), height: max(image.size.height - 2 * padding, 1))
        Color.clear
            .aspectRatio(content, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let fit = proxy.size.width / content.width
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: image.size.width * fit, height: image.size.height * fit)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            }
    }
}

enum HostLogoImport {
    /// Normalises any picked image to a PNG no larger than 1200 pt on its long edge, with any clear
    /// margin trimmed off, so the mark itself fills whatever spot it is drawn in.
    static func pngData(from data: Data) -> Data? {
        guard let picked = UIImage(data: data) else { return nil }
        let image = trimmed(picked)
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, 1200 / longest)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// `image` cropped to the box around its visible pixels (alpha above ~3%). An opaque image, or one
    /// with nothing visible, comes back as it is.
    static func trimmed(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
        guard let cg = upright.cgImage else { return image }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return image }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where pixels[row + x * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0, minX > 0 || minY > 0 || maxX < width - 1 || maxY < height - 1 else { return image }
        // Bitmap rows run top-down here, matching CGImage cropping coordinates.
        let box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        return cg.cropping(to: box).map { UIImage(cgImage: $0) } ?? image
    }
}

/// A miniature of a Look's start screen, drawn at poster size and scaled down. Used by the Look picker.
struct LookPosterPreview: View {
    let look: BoothLook
    let eventName: String
    var logo: UIImage?
    var width: CGFloat = 300
    /// Set, the logo is drawn as the start screen draws this variant (`HostLogoImage`, with its shadow or
    /// backing); nil keeps the plain miniature the Look picker uses.
    var logoBacking: LogoTreatment.Backing?

    private let designSize = GuestMetrics.designSize

    var body: some View {
        ZStack {
            LookGroundView(look: look)
            LookMotifView(look: look)
            VStack(spacing: 0) {
                VStack(spacing: 14) {
                    if let logo, let logoBacking {
                        HostLogoImage(image: logo, backing: logoBacking, height: 150)
                    } else if let logo {
                        Image(uiImage: logo).resizable().scaledToFit().frame(height: 120)
                    }
                    if look.signatureFace != nil {
                        ToileSignatureView(eventName: eventName, look: look, baseSize: 112)
                        ToileEyeDividerView(color: look.accent, width: 260, height: 16, lineWidth: 1.5)
                    } else {
                        Text(eventName)
                            .font(look.display(GuestTextStep.display))
                            .foregroundStyle(look.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                    }
                }
                .padding(.top, 110)
                .padding(.horizontal, 90)
                Spacer()
                Text(look.buttonShape == .placeCard ? "TAP TO START" : "Tap to start")
                    .font(look.labelsInBodyFace ? look.body(GuestTextStep.title, weight: .semibold) : look.display(GuestTextStep.title))
                    .tracking(look.buttonShape == .placeCard ? 4 : 0)
                    .foregroundStyle(look.accentInk)
                    .padding(.horizontal, 80)
                    .frame(height: 140)
                    .background {
                        ZStack {
                            look.buttonShape.shape(in: look).fill(look.accent)
                            if look.buttonShape == .placeCard {
                                look.buttonShape.shape(in: look)
                                    .stroke(look.accentInk.opacity(0.55), lineWidth: 1.5)
                                    .padding(10)
                            }
                        }
                        .shadow(color: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? .clear
                                    : look.id == .neonParty ? look.accent.opacity(0.8)
                                    : look.buttonShape == .placeCard ? look.ink.opacity(0.18)
                                    : .black.opacity(0.3),
                                radius: look.buttonShape == .plain || look.buttonShape == .snapSpotBlock ? 0 : look.buttonShape == .placeCard ? 16 : 24)
                    }
                    .padding(.bottom, 110)
            }
        }
        .frame(width: designSize.width, height: designSize.height)
        .environment(\.boothLook, look)
        .scaleEffect(width / designSize.width, anchor: .topLeading)
        .frame(width: width, height: width * designSize.height / designSize.width, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
    }
}

/// Typeset marks using custom text or the Event name; stored through the normal logo import.
enum HostLogoExample: String, CaseIterable, Identifiable {
    case wordmark = "Wordmark", monogram = "Monogram", signature = "Signature"
    var id: String { rawValue }

    /// Custom text is literal, including monogram initials such as "AM".
    func text(eventName: String, customText: String? = nil) -> String {
        let custom = (customText ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !custom.isEmpty { return custom }
        let name = eventName.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { !["and", "the"].contains($0.lowercased()) }
        let initials = words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        return self == .monogram ? (initials.isEmpty ? "SS" : initials) : (name.isEmpty ? "Your Event" : name)
    }

    func image(eventName: String, customText: String? = nil, ink: UIColor) -> UIImage {
        let text = text(eventName: eventName, customText: customText)
        let size = CGSize(width: self == .monogram ? 360 : 1200, height: 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let fontName = self == .wordmark ? "Futura-Medium" : self == .signature ? "DMSerifDisplay-Regular" : "BodoniSvtyTwoITCTT-Book"
            var fontSize: CGFloat = self == .monogram ? 150 : 100
            func line() -> NSAttributedString {
                NSAttributedString(string: text, attributes: [
                    .font: UIFont(name: fontName, size: fontSize) ?? UIFont.systemFont(ofSize: fontSize, weight: .regular),
                    .foregroundColor: ink, .kern: self == .wordmark ? 8 : 0,
                ])
            }
            while line().size().width > size.width - 80 && fontSize > 12 { fontSize -= 2 }
            let mark = line()
            mark.draw(at: CGPoint(x: (size.width - mark.size().width) / 2, y: (size.height - mark.size().height) / 2))
            if self == .monogram {
                context.cgContext.setStrokeColor(ink.withAlphaComponent(0.65).cgColor)
                context.cgContext.setLineWidth(1.5)
                context.cgContext.strokeEllipse(in: CGRect(x: 45, y: 15, width: 270, height: 270))
            }
        }
    }
}
