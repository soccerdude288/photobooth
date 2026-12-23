import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Text drawn in a Layout's caption bands when the Event has no Overlay.
struct FooterCaption: Sendable, Equatable {
    let title: String
    let date: String
    /// The date for a narrow lockup: "Oct 3, 2026".
    let shortDate: String

    init(eventName: String, date: Date = Date()) {
        title = eventName
        let locale = Locale(identifier: "en_US")
        self.date = date.formatted(.dateTime.month(.wide).day().year().locale(locale))
        shortDate = date.formatted(.dateTime.month(.abbreviated).day().year().locale(locale))
    }
}

/// Where a Layout's background and sticker images live (`LayoutStore.imagesDirectory`).
struct LayoutImages: Sendable {
    var directory: URL?

    static let none = LayoutImages(directory: nil)

    func image(named name: String) -> UIImage? {
        // Reserved names keep bundled artwork available in editable copies and after relaunch.
        if name == "builtin:olive-paper" { return UIImage(named: "OlivePaper") }
        return directory.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(name).path) }
    }
}

/// Places a Photo Session's unmirrored Shots in a Layout, then draws its Overlay.
/// Rendering owns no shared state and can run away from the main actor.
struct CompositeRenderer: Sendable {
    init() {}

    /// One of the four original presets. A 3-Shot Session in Classic four-up repeats its first
    /// Shot in the fourth slot (Sessions now take as many Shots as the Layout has).
    func render(shots: [UIImage], preset: LayoutPreset, overlay: UIImage?, caption: FooterCaption? = nil,
                focuses: [NormalisedRect?] = []) -> UIImage {
        var shots = shots, focuses = focuses
        if preset == .classicFourUp, shots.count == 3 {
            shots.append(shots[0])
            if let first = focuses.first { focuses.append(first) }
        }
        return render(shots: shots, layout: preset.layout, overlay: overlay, caption: caption, focuses: focuses)
    }

    /// - Parameters:
    ///   - scale: renders a smaller (or larger) copy for previews; 1 is the 300 dpi print.
    ///   - style: dresses a designed template in this Look's palette, fonts and motif instead of the
    ///     Look it was drawn for. Nil keeps the template's own.
    ///   - logo: the host's logo for the corner over the photo, and for a designed template's logo slot
    ///     unless `paperLogo` is given; the lockup takes the room when there is none.
    ///   - paperLogo: the logo's variant for a designed template's paper panel (`LogoPlace.paper`); nil
    ///     uses `logo`.
    ///   - logoBacking: the corner variant's backing (`LogoTreatment.backing`). `.none` draws the corner's
    ///     own soft shadow, as before variants; any other backing is baked into `logo`, so the corner adds
    ///     none and fits the mark (not its padding) to the spot.
    ///   - focuses: each Shot's focus by Shot index (`ShotFocus`); its slot's crop pans to keep it
    ///     (`SmartCrop`). A Shot without one, or past the end, is centre-cropped.
    ///   - blackAndWhiteRightStrip: the photos in the sheet's right half (a strip pair's right-hand strip)
    ///     are drawn in black and white. Everything else on the sheet keeps its colour.
    func render(
        shots: [UIImage], layout: Layout, overlay: UIImage?, caption: FooterCaption? = nil,
        images: LayoutImages = .none, scale: CGFloat = 1, style: PrintStyle? = nil, logo: UIImage? = nil,
        paperLogo: UIImage? = nil, logoBacking: LogoTreatment.Backing = .none, focuses: [NormalisedRect?] = [],
        showBrandWatermark: Bool = false, blackAndWhiteRightStrip: Bool = false
    ) -> UIImage {
        let paperLogo = paperLogo ?? logo
        let geometry = LayoutGeometry(layout: layout)
        let printStyle = layout.design.map { style ?? PrintLook.style(id: $0.lookID) ?? PrintLook.weddingEditorial }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: geometry.canvas.width * scale, height: geometry.canvas.height * scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.scaleBy(x: scale, y: scale)

            LayoutColor.ui(layout.background.colorHex, fallback: .white).setFill()
            cg.fill(geometry.canvas)
            if let name = layout.background.imageFileName, let image = images.image(named: name) {
                Self.drawFilled(image, in: geometry.canvas)
            }

            if let printStyle {
                var avoid = geometry.slots
                for rects in geometry.panels { avoid += [rects.lockup, rects.lockupAlone] + [rects.logo].compactMap { $0 } }
                // The cut line between a strip pair stays clear.
                if geometry.panels.count == 2, let left = geometry.panels[0].frame, let right = geometry.panels[1].frame {
                    avoid.append(CGRect(x: left.maxX, y: 0, width: right.minX - left.maxX, height: geometry.canvas.height))
                }
                PrintArtwork.drawGround(style: printStyle, canvas: geometry.canvas, avoid: avoid,
                                        design: layout.design, slots: geometry.slots, in: cg)
            }

            for (index, slot) in layout.slots.enumerated() {
                guard shots.indices.contains(slot.shot) else { continue }
                let focus = focuses.indices.contains(slot.shot) ? focuses[slot.shot] : nil
                let frame = geometry.slots[index]
                Self.draw(shots[slot.shot], focus: focus, frame: frame, photo: geometry.photoRects[index],
                          style: layout.style(for: slot), scale: scale,
                          blackAndWhite: blackAndWhiteRightStrip && frame.midX > geometry.canvas.midX, in: cg)
            }

            if let printStyle {
                for (index, frame) in geometry.slots.enumerated() {
                    let slotStyle = layout.style(for: layout.slots[index])
                    PrintArtwork.drawPhotoTrim(style: printStyle, frame: frame, slotStyle: slotStyle,
                                               design: layout.design, scale: scale, in: cg)
                }
                for rects in geometry.panels {
                    if let frame = rects.frame {
                        PrintArtwork.drawFrame(style: printStyle, rect: frame, design: layout.design, scale: scale, in: cg)
                    }
                }
                PrintArtwork.drawOverPhotos(style: printStyle, canvas: geometry.canvas, slots: geometry.slots,
                                            panels: geometry.panels, design: layout.design, scale: scale, in: cg)
            }

            for (index, sticker) in layout.stickers.enumerated() {
                guard let image = images.image(named: sticker.imageFileName) else { continue }
                Self.draw(sticker: image, in: geometry.stickerRects[index], rotation: sticker.rotation, context: cg)
            }

            for (index, text) in layout.texts.enumerated() {
                // The Overlay stands in for the Event's name and date.
                if text.text == nil, overlay != nil || caption == nil { continue }
                Self.draw(text, caption: caption, in: geometry.textRects[index])
            }

            // The Overlay stands in for the Event's name, date and logo.
            if let printStyle, let design = layout.design, overlay == nil {
                // On SnapSpot prints (or when brand watermark is enabled and no host logo is set),
                // fill the minimal mark slot with the standalone S viewfinder icon (Guidelines Page 6).
                let fallbackMark: UIImage? = {
                    guard paperLogo == nil, showBrandWatermark else { return nil }
                    let isLight = ThemeAccent.usesDarkInk(Color(printStyle.ground))
                    return (isLight ? SnapSpotLogoVariant.markLight : .markDark).uiImage()
                }()
                let effectivePaperLogo = paperLogo ?? fallbackMark
                for (panel, rects) in zip(design.panels, geometry.panels) {
                    let hasLogo = effectivePaperLogo != nil && rects.logo != nil
                    if let effectivePaperLogo, let slot = rects.logo { PrintArtwork.drawLogo(effectivePaperLogo, in: slot, alignment: panel.alignment) }
                    if let caption {
                        PrintArtwork.drawLockup(
                            style: printStyle, caption: caption, in: hasLogo ? rects.lockup : rects.lockupAlone,
                            alignment: hasLogo ? panel.alignment : panel.aloneAlignment ?? panel.alignment,
                            maxNameSize: panel.nameSize, scale: scale, in: cg)
                    }
                }
            }

            // A small corner logo over the photo; the Overlay stands in for it too.
            if overlay == nil, let logo, let rect = geometry.logoRect {
                Self.drawCornerLogo(logo, backing: logoBacking, in: rect, context: cg)
            }

            overlay?.draw(in: geometry.canvas)
        }
    }

    /// The logo aspect-fit into `rect`'s bottom-trailing corner. A variant without a backing gets a soft
    /// shadow so it reads on a photo; one with a backing carries its own, and its padding hangs outside
    /// `rect` so the mark keeps its size (`LogoPlacement`).
    static func drawCornerLogo(_ image: UIImage, backing: LogoTreatment.Backing = .none, in rect: CGRect, context cg: CGContext) {
        guard image.size.width > 0, image.size.height > 0, rect.width > 0, rect.height > 0 else { return }
        let padding = LogoPlacement.padding(of: image, backing: backing)
        let drawn = LogoPlacement.rect(imageSize: image.size, padding: padding, fitting: rect, alignment: .bottomTrailing)
        cg.saveGState()
        if backing == .none {
            cg.setShadow(offset: CGSize(width: 0, height: LogoTreatments.cornerShadowOffset), blur: LogoTreatments.cornerShadowBlur,
                         color: UIColor.black.withAlphaComponent(LogoTreatments.cornerShadowOpacity).cgColor)
        }
        image.draw(in: drawn)
        cg.restoreGState()
    }

    // MARK: Drawing

    private static func drawFilled(_ image: UIImage, in rect: CGRect) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let drawn = CGRect(x: rect.midX - image.size.width * scale / 2, y: rect.midY - image.size.height * scale / 2,
                           width: image.size.width * scale, height: image.size.height * scale)
        UIGraphicsGetCurrentContext()?.saveGState()
        UIGraphicsGetCurrentContext()?.clip(to: rect)
        image.draw(in: drawn)
        UIGraphicsGetCurrentContext()?.restoreGState()
    }

    private static func rotate(_ cg: CGContext, degrees: Double, about rect: CGRect) {
        guard degrees != 0 else { return }
        cg.translateBy(x: rect.midX, y: rect.midY)
        cg.rotate(by: CGFloat(degrees * .pi / 180))
        cg.translateBy(x: -rect.midX, y: -rect.midY)
    }

    private static let monoContext = CIContext(options: [.cacheIntermediates: false])

    private static func draw(_ shot: UIImage, focus: NormalisedRect?, frame: CGRect, photo: CGRect, style: SlotStyle,
                             scale: CGFloat, blackAndWhite: Bool = false, in cg: CGContext) {
        guard shot.size.width > 0, shot.size.height > 0 else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        rotate(cg, degrees: min(max(style.tilt, -SlotStyle.maxTilt), SlotStyle.maxTilt), about: frame)

        let outer = max(style.cornerRadius, 0)
        let outerPath = ToileArt.slotPath(in: frame, mask: style.mask, cornerRadius: outer)
        if style.borderWidth > 0 || (style.bottomBorderWidth ?? 0) > 0 || style.shadow {
            cg.saveGState()
            if style.shadow {
                // Shadow geometry is in device space, not scaled by the CTM.
                cg.setShadow(offset: CGSize(width: 0, height: 10 * scale), blur: 28 * scale,
                             color: UIColor.black.withAlphaComponent(0.32).cgColor)
            }
            UIColor.white.setFill()
            cg.addPath(outerPath)
            cg.fillPath()
            cg.restoreGState()
        }

        let inner = max(outer - CGFloat(style.borderWidth), 0)
        let photoMask: SlotMask? = switch style.mask {
        case .arch(let rise): .arch(rise: max(rise - style.borderWidth, 0))
        case .notched(let radius): .notched(radius: max(radius - style.borderWidth * 0.5, 0))
        default: style.mask
        }
        let photoPath = ToileArt.slotPath(in: photo, mask: photoMask, cornerRadius: style.borderWidth > 0 ? min(inner, 12) : inner)
        cg.saveGState()
        cg.addPath(photoPath)
        cg.clip()
        let fill = max(photo.width / shot.size.width, photo.height / shot.size.height)
        // A Shot without a focus is drawn exactly as before smart crop, centred.
        var origin = CGPoint(x: photo.midX - shot.size.width * fill / 2, y: photo.midY - shot.size.height * fill / 2)
        if let focus {
            // The same scale, panned so the crop `SmartCrop` picks fills the slot.
            let crop = SmartCrop.rect(shotSize: shot.size, photoRect: photo, focus: focus)
            origin = CGPoint(x: photo.minX - crop.minX * fill, y: photo.minY - crop.minY * fill)
        }
        let drawn = CGRect(origin: origin, size: CGSize(width: shot.size.width * fill, height: shot.size.height * fill))
        // UIKit rasterizes into the slot-sized destination. No decoded 24 MP
        // bitmap is retained by the renderer after this draw.
        if blackAndWhite, let mono = Self.monoSlot(shot, drawnIn: drawn, slot: photo, scale: scale) {
            mono.draw(in: photo)
        } else {
            shot.draw(in: drawn)
        }
        cg.restoreGState()
    }

    /// Rasterizes `shot` at the slot's output pixel size and runs Core Image's built-in Mono filter.
    /// Filtering the slot-sized crop avoids holding a 24 MP bitmap in Core Image and avoids the Core Graphics
    /// `.saturation` blend-mode bug that turns white/grey/pink pixels blue-violet in wide-gamut contexts.
    private static func monoSlot(_ shot: UIImage, drawnIn drawn: CGRect, slot: CGRect, scale: CGFloat) -> UIImage? {
        guard slot.width > 0, slot.height > 0, scale > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let pixelSize = CGSize(width: max(1, (slot.width * scale).rounded()),
                               height: max(1, (slot.height * scale).rounded()))
        let cropped = UIGraphicsImageRenderer(size: pixelSize, format: format).image { context in
            context.cgContext.scaleBy(x: scale, y: scale)
            shot.draw(in: drawn.offsetBy(dx: -slot.minX, dy: -slot.minY))
        }
        guard let cg = cropped.cgImage else { return nil }
        let filter = CIFilter.photoEffectMono()
        filter.inputImage = CIImage(cgImage: cg)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let output = filter.outputImage,
              let mono = monoContext.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: colorSpace) else {
            return nil
        }
        return UIImage(cgImage: mono, scale: 1, orientation: .up)
    }

    private static func draw(sticker image: UIImage, in rect: CGRect, rotation: Double, context cg: CGContext) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        rotate(cg, degrees: rotation, about: rect)
        let fit = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height))
    }

    /// Title (and date) centred in `rect`, shrunk to fit its width and height, never drawn outside it.
    /// Also draws a generated Overlay's names (`OverlayComposer`).
    static func draw(_ text: LayoutText, caption: FooterCaption?, in rect: CGRect) {
        let title = text.text ?? caption?.title ?? ""
        let date = text.showDate ? caption?.date : nil
        guard !title.isEmpty || date != nil else { return }
        let ink = LayoutColor.ui(text.colorHex, fallback: .black)
        let maxWidth = rect.width - min(40, rect.width * 0.06)
        let spacing = rect.height * 0.06

        func titleString(_ size: CGFloat) -> NSAttributedString {
            NSAttributedString(string: title, attributes: [.font: text.font.uiFont(size: size), .foregroundColor: ink])
        }
        func dateString(_ titleSize: CGFloat) -> NSAttributedString? {
            date.map { NSAttributedString(string: $0, attributes: [
                .font: UIFont.systemFont(ofSize: max(titleSize * 0.4, 20), weight: .medium),
                .foregroundColor: ink.withAlphaComponent(0.62),
            ]) }
        }
        func totalHeight(_ size: CGFloat) -> CGFloat {
            titleString(size).size().height + (dateString(size).map { spacing + $0.size().height } ?? 0)
        }

        var size = CGFloat(text.size)
        while size > 24, titleString(size).size().width > maxWidth || totalHeight(size) > rect.height {
            size -= 2
        }
        let titleLine = titleString(size)
        let dateLine = dateString(size)
        let titleHeight = titleLine.size().height
        let top = rect.midY - (titleHeight + (dateLine.map { spacing + $0.size().height } ?? 0)) / 2

        // A name too long even at the smallest size is cut off with an ellipsis, never into the margin.
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.lineBreakMode = .byTruncatingTail
        let fitted = NSMutableAttributedString(attributedString: titleLine)
        fitted.addAttribute(.paragraphStyle, value: centred, range: NSRange(location: 0, length: fitted.length))

        let cg = UIGraphicsGetCurrentContext()
        cg?.saveGState()
        cg?.clip(to: rect)
        if !title.isEmpty {
            fitted.draw(in: CGRect(x: rect.midX - maxWidth / 2, y: top, width: maxWidth, height: titleHeight))
        }
        if let dateLine {
            dateLine.draw(at: CGPoint(x: rect.midX - dateLine.size().width / 2, y: top + titleHeight + spacing))
        }
        cg?.restoreGState()
    }
}
