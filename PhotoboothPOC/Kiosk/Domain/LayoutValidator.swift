import CoreGraphics
import Foundation

/// One thing wrong with a Layout. The message names the item and a concrete numeric fix, written so
/// the AI assistant can act on it as well as the Operator. Items are numbered from 1 in array order
/// ("Slot 2" is `slots[1]`); fractions are of the canvas width (x) or height (y).
struct LayoutProblem: Hashable, Sendable {
    enum Severity: String, Hashable, Sendable {
        /// Blocks saving; fed back to the model to fix.
        case error
        /// Shown to the Operator; saving is allowed.
        case warning
    }

    /// Stable codes, so callers and tests don't match on wording.
    enum Code: String, Hashable, Sendable {
        case emptyRect, outsideCanvas, outsideSafeArea
        case slotsOverlap
        case noSlots, tooManyShots, shotIndexOutOfRange, missingShot
        case slotTooSmall, slotAspectCropped
        case textTooSmall, textShrinksTooFar, lowContrast, invalidColor
        case panelOutsideCanvas, stripPanelCount, stripPanelsDiffer
    }

    enum Item: Hashable, Sendable {
        case layout
        case slot(Int)
        case text(Int)
        case sticker(Int)
        case panel(Int)

        /// "Slot 2", "Text 1", … (1-based) or "The Layout".
        var label: String {
            switch self {
            case .layout: return "The Layout"
            case let .slot(i): return "Slot \(i + 1)"
            case let .text(i): return "Text \(i + 1)"
            case let .sticker(i): return "Sticker \(i + 1)"
            case let .panel(i): return "Panel \(i + 1)"
            }
        }
    }

    var code: Code
    var severity: Severity
    var item: Item
    /// The slot, text or sticker's `id`; nil for the Layout and print panels.
    var itemID: UUID?
    var message: String
}

/// Checks a generated or hand-built Layout against the booth's print constraints before it is
/// previewed or saved. Pure: no rendering, no font measuring, no I/O.
enum LayoutValidator {
    /// Every threshold the rules use, in one place. Lengths are canvas pixels at 300 dpi.
    enum Limits {
        static let safeAreaInset = Double(LayoutPreset.safeAreaInset)
        static let dpi = 300.0
        /// A photo's long edge (inside its border) must be at least 0.8 in.
        static let minSlotLongEdge = 0.8 * dpi
        /// The Sony's frames are 3:2; a photo slot further off than this (relative) is cropped.
        static let sonyAspect = 3.0 / 2.0
        static let aspectTolerance = 0.06
        /// Two rects overlapping by less than this many square pixels are treated as touching.
        static let overlapAreaEpsilon = 1.0
        /// Text below 6 pt at print size is an error; below 8 pt a warning.
        static let minTextSize = points(6)
        static let legibleTextSize = points(8)
        /// WCAG large-text contrast: below 3:1 an error, below 4.5:1 a warning.
        static let minContrast = 3.0
        static let goodContrast = 4.5
        /// Strip-pair panels may differ in size by this many pixels (rounding).
        static let panelSizeTolerance = 1.0

        static func points(_ pt: Double) -> Double { pt / 72 * dpi }
    }

    static func validate(_ layout: Layout) -> [LayoutProblem] {
        var problems: [LayoutProblem] = []
        let canvas = layout.canvasSize
        let size = (w: Double(canvas.width), h: Double(canvas.height))

        func add(_ code: LayoutProblem.Code, _ severity: LayoutProblem.Severity, _ item: LayoutProblem.Item,
                 _ id: UUID?, _ message: String) {
            problems.append(LayoutProblem(code: code, severity: severity, item: item, itemID: id, message: message))
        }
        func pixels(_ r: LayoutRect) -> CGRect {
            CGRect(x: r.x * size.w, y: r.y * size.h, width: r.width * size.w, height: r.height * size.h)
        }

        /// Empty, off-page or (when `safe`) inside-the-margin checks on one rect. False when the rect
        /// is so broken that later checks on it would only repeat the problem.
        func checkPlacement(_ rect: LayoutRect, rotation: Double, item: LayoutProblem.Item, id: UUID?, safe: Bool) -> Bool {
            guard rect.width > 0, rect.height > 0, rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
                add(.emptyRect, .error, item, id,
                    "\(item.label) has width \(fraction(rect.width)) and height \(fraction(rect.height)); both must be above 0.")
                return false
            }
            let off = edgeOverruns(of: rect, bounds: (0, 0, 1, 1))
            if let worst = off.first {
                add(.outsideCanvas, .error, item, id,
                    "\(item.label) runs \(fraction(worst.amount)) off the \(worst.edge) edge of the page; \(worst.fix(fraction(worst.amount))).")
                return false
            }
            guard safe else { return true }
            let bounds = rotatedBounds(pixels(rect), degrees: rotation)
            let inset = Limits.safeAreaInset
            let safeBox = (minX: inset / size.w, minY: inset / size.h, maxX: 1 - inset / size.w, maxY: 1 - inset / size.h)
            let normalized = LayoutRect(x: Double(bounds.minX) / size.w, y: Double(bounds.minY) / size.h,
                                        width: Double(bounds.width) / size.w, height: Double(bounds.height) / size.h)
            if let worst = edgeOverruns(of: normalized, bounds: safeBox).first {
                let tilted = rotation == 0 ? "" : " once tilted"
                add(.outsideSafeArea, .error, item, id,
                    "\(item.label) reaches \(fraction(worst.amount)) into the \(Int(inset)) px \(worst.edge) margin\(tilted), "
                        + "where the printer may crop it; \(worst.fix(fraction(worst.amount))).")
            }
            return true
        }

        // Slots: placement, size and aspect.
        var placedSlots: [(index: Int, slot: LayoutSlot, bounds: CGRect)] = []
        for (i, slot) in layout.slots.enumerated() {
            let style = layout.style(for: slot)
            let tilt = min(max(style.tilt, -SlotStyle.maxTilt), SlotStyle.maxTilt)
            guard checkPlacement(slot.rect, rotation: tilt, item: .slot(i), id: slot.id, safe: !slot.bleeds) else { continue }
            let frame = pixels(slot.rect)
            placedSlots.append((i, slot, rotatedBounds(frame, degrees: tilt)))

            let photoW = Double(frame.width) - 2 * style.borderWidth
            let photoH = Double(frame.height) - style.borderWidth - (style.bottomBorderWidth ?? style.borderWidth)
            let longEdge = max(photoW, photoH)
            if photoW <= 0 || photoH <= 0 || longEdge < Limits.minSlotLongEdge {
                let grow = (Limits.minSlotLongEdge - max(longEdge, 0)) / (photoW >= photoH ? size.w : size.h)
                add(.slotTooSmall, .error, .slot(i), slot.id,
                    "Slot \(i + 1)'s photo is \(Int(max(longEdge, 0).rounded())) px on its long edge, under the "
                        + "\(Int(Limits.minSlotLongEdge)) px (0.8 in) minimum; make it \(photoW >= photoH ? "wider" : "taller") "
                        + "by at least \(fraction(grow)).")
                continue
            }
            let aspect = photoW / photoH
            let target = aspect >= 1 ? Limits.sonyAspect : 1 / Limits.sonyAspect
            if abs(aspect / target - 1) > Limits.aspectTolerance {
                // The height that would make the photo 3:2 (or 2:3) at its current width.
                let idealH = photoW / target + style.borderWidth + (style.bottomBorderWidth ?? style.borderWidth)
                add(.slotAspectCropped, .warning, .slot(i), slot.id,
                    "Slot \(i + 1)'s photo is \(ratio(aspect)), not the camera's \(aspect >= 1 ? "3:2" : "2:3"), so the Shot will be "
                        + "cropped; set its height to \(fraction(idealH / size.h)) to match.")
            }
        }

        // Slots must not overlap, except the same Shot repeated on an identical rect.
        for (a, first) in placedSlots.enumerated() {
            for second in placedSlots.dropFirst(a + 1) {
                if first.slot.shot == second.slot.shot, first.slot.rect == second.slot.rect { continue }
                let overlap = first.bounds.intersection(second.bounds)
                guard !overlap.isNull, Double(overlap.width * overlap.height) > Limits.overlapAreaEpsilon else { continue }
                let smaller = min(first.bounds.width * first.bounds.height, second.bounds.width * second.bounds.height)
                let percent = Int((Double(overlap.width * overlap.height / smaller) * 100).rounded())
                let fix = separation(moving: second.bounds, awayFrom: first.bounds, canvas: size)
                add(.slotsOverlap, .error, .slot(second.index), second.slot.id,
                    "Slot \(second.index + 1) overlaps slot \(first.index + 1) by \(percent)% of its area; "
                        + "move slot \(second.index + 1) \(fix.direction) by at least \(fraction(fix.amount)) or shrink it.")
            }
        }

        // Shots: 1…maxShots, numbered 0…n-1 with none missing.
        let shots = Set(layout.slots.map(\.shot))
        if layout.slots.isEmpty {
            add(.noSlots, .error, .layout, nil, "The Layout has no photo slots; add between 1 and \(Layout.maxShots).")
        }
        for (i, slot) in layout.slots.enumerated() where slot.shot < 0 || slot.shot >= Layout.maxShots {
            add(.shotIndexOutOfRange, .error, .slot(i), slot.id,
                "Slot \(i + 1) shows Shot \(slot.shot); Shot indices run from 0 to \(Layout.maxShots - 1).")
        }
        let validShots = shots.filter { (0..<Layout.maxShots).contains($0) }
        if let highest = validShots.max() {
            let missing = (0...highest).filter { !shots.contains($0) }
            if !missing.isEmpty {
                add(.missingShot, .error, .layout, nil,
                    "No slot shows Shot \(missing.map(String.init).joined(separator: ", ")); number the Shots 0 to "
                        + "\(validShots.count - 1) with none skipped.")
            }
        }
        if shots.count > Layout.maxShots {
            add(.tooManyShots, .error, .layout, nil,
                "The Layout uses \(shots.count) different Shots; use at most \(Layout.maxShots).")
        }

        // Texts: placement, legibility, colour.
        let ground = LayoutColor.components(layout.background.colorHex)
        if ground == nil {
            add(.invalidColor, .error, .layout, nil,
                "The background colour \"\(layout.background.colorHex)\" is not a #RRGGBB hex colour.")
        }
        for (i, text) in layout.texts.enumerated() {
            guard checkPlacement(text.rect, rotation: 0, item: .text(i), id: text.id, safe: true) else { continue }
            let height = Double(pixels(text.rect).height)
            if text.size < Limits.minTextSize {
                add(.textTooSmall, .error, .text(i), text.id,
                    "Text \(i + 1) is \(pt(text.size)) at print size, too small to read; set its size to at least "
                        + "\(Int(Limits.legibleTextSize.rounded(.up))) px (8 pt).")
            } else {
                let fitted = min(text.size, fittedTitleSize(rectHeight: height, showDate: text.showDate))
                if fitted < Limits.minTextSize {
                    let needed = neededHeight(titleSize: Limits.legibleTextSize, showDate: text.showDate)
                    add(.textShrinksTooFar, .error, .text(i), text.id,
                        "Text \(i + 1)'s box is \(Int(height.rounded())) px tall, so its text shrinks to \(pt(fitted)); "
                            + "make the box at least \(fraction(needed / size.h)) tall.")
                } else if fitted < Limits.legibleTextSize {
                    let needed = neededHeight(titleSize: Limits.legibleTextSize, showDate: text.showDate)
                    let fix = text.size < Limits.legibleTextSize
                        ? "set its size to at least \(Int(Limits.legibleTextSize.rounded(.up))) px"
                        : "make the box at least \(fraction(needed / size.h)) tall"
                    add(.textTooSmall, .warning, .text(i), text.id,
                        "Text \(i + 1) prints at \(pt(fitted)), under the 8 pt that reads easily; \(fix).")
                }
            }
            guard let ink = LayoutColor.components(text.colorHex) else {
                add(.invalidColor, .error, .text(i), text.id, "Text \(i + 1)'s colour \"\(text.colorHex)\" is not a #RRGGBB hex colour.")
                continue
            }
            guard let ground else { continue }
            let contrast = contrastRatio(ink, ground)
            // Over a background image the colour is only a guess at what sits behind the text.
            let onImage = layout.background.imageFileName != nil
            if contrast < Limits.goodContrast {
                let severity: LayoutProblem.Severity = contrast < Limits.minContrast && !onImage ? .error : .warning
                let target = severity == .error ? Limits.minContrast : Limits.goodContrast
                add(.lowContrast, severity, .text(i), text.id,
                    "Text \(i + 1) (\(text.colorHex)) on the background (\(layout.background.colorHex)) has a contrast of "
                        + "\(String(format: "%.1f", contrast)):1; use a colour with at least \(String(format: "%.1f", target)):1, "
                        + "such as \(contrastingInk(for: ground)).")
            }
        }

        for (i, sticker) in layout.stickers.enumerated() {
            _ = checkPlacement(sticker.rect, rotation: sticker.rotation, item: .sticker(i), id: sticker.id, safe: true)
        }

        // A designed template's panels.
        if let design = layout.design {
            for (i, panel) in design.panels.enumerated() {
                let rects: [(String, LayoutRect)] = [("frame", panel.frame), ("lockup", panel.lockup),
                                                     ("lockupAlone", panel.lockupAlone), ("logo", panel.logo)]
                    .compactMap { name, rect in rect.map { (name, $0) } }
                for (name, rect) in rects {
                    let overruns = edgeOverruns(of: rect, bounds: (0, 0, 1, 1))
                    if rect.width <= 0 || rect.height <= 0 {
                        add(.panelOutsideCanvas, .error, .panel(i), nil, "Panel \(i + 1)'s \(name) rect is empty; give it a size above 0.")
                    } else if let worst = overruns.first {
                        add(.panelOutsideCanvas, .error, .panel(i), nil,
                            "Panel \(i + 1)'s \(name) rect runs \(fraction(worst.amount)) off the \(worst.edge) edge of the page; "
                                + "\(worst.fix(fraction(worst.amount))).")
                    }
                }
            }
            if design.kind == .strip {
                if design.panels.count != 2 {
                    add(.stripPanelCount, .error, .layout, nil,
                        "A strip pair needs exactly 2 panels, one per strip; it has \(design.panels.count).")
                } else {
                    let (a, b) = (design.panels[0], design.panels[1])
                    let pairs: [(String, LayoutRect?, LayoutRect?)] = [("frame", a.frame, b.frame), ("lockup", a.lockup, b.lockup),
                                                                         ("lockupAlone", a.lockupAlone, b.lockupAlone), ("logo", a.logo, b.logo)]
                    for (name, first, second) in pairs {
                        switch (first, second) {
                        case (nil, nil): continue
                        case let (first?, second?):
                            let p = pixels(first), q = pixels(second)
                            let dw = Double(abs(p.width - q.width)), dh = Double(abs(p.height - q.height))
                            guard dw > Limits.panelSizeTolerance || dh > Limits.panelSizeTolerance else { continue }
                            add(.stripPanelsDiffer, .error, .panel(1), nil,
                                "Panel 2's \(name) is \(Int(q.width.rounded()))×\(Int(q.height.rounded())) px but panel 1's is "
                                    + "\(Int(p.width.rounded()))×\(Int(p.height.rounded())) px; set panel 2's width to "
                                    + "\(fraction(first.width)) and height to \(fraction(first.height)) so both strips match.")
                        default:
                            add(.stripPanelsDiffer, .error, .panel(1), nil,
                                "Only one strip has a \(name); give both panels one of the same size, or neither.")
                        }
                    }
                }
            }
        }

        return problems
    }

    static func errors(in layout: Layout) -> [LayoutProblem] { validate(layout).filter { $0.severity == .error } }

    // MARK: Geometry

    private struct Overrun {
        var edge: String
        var amount: Double
        var fix: (String) -> String
    }

    /// How far `rect` passes each edge of `bounds` (all in canvas fractions), worst first.
    private static func edgeOverruns(of r: LayoutRect, bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double)) -> [Overrun] {
        let tooWide = r.width > bounds.maxX - bounds.minX, tooTall = r.height > bounds.maxY - bounds.minY
        var result: [Overrun] = []
        if bounds.minX - r.x > 1e-9 {
            result.append(Overrun(edge: "left", amount: bounds.minX - r.x) { tooWide ? "make it narrower by at least \($0)" : "move it right by at least \($0)" })
        }
        if r.x + r.width - bounds.maxX > 1e-9 {
            result.append(Overrun(edge: "right", amount: r.x + r.width - bounds.maxX) { tooWide ? "make it narrower by at least \($0)" : "move it left by at least \($0)" })
        }
        if bounds.minY - r.y > 1e-9 {
            result.append(Overrun(edge: "top", amount: bounds.minY - r.y) { tooTall ? "make it shorter by at least \($0)" : "move it down by at least \($0)" })
        }
        if r.y + r.height - bounds.maxY > 1e-9 {
            result.append(Overrun(edge: "bottom", amount: r.y + r.height - bounds.maxY) { tooTall ? "make it shorter by at least \($0)" : "move it up by at least \($0)" })
        }
        return result.sorted { $0.amount > $1.amount }
    }

    /// The axis-aligned box a rect covers once rotated `degrees` about its centre.
    static func rotatedBounds(_ rect: CGRect, degrees: Double) -> CGRect {
        guard degrees != 0 else { return rect }
        let radians = degrees * .pi / 180
        let c = abs(cos(radians)), s = abs(sin(radians))
        let w = Double(rect.width) * c + Double(rect.height) * s
        let h = Double(rect.width) * s + Double(rect.height) * c
        return CGRect(x: Double(rect.midX) - w / 2, y: Double(rect.midY) - h / 2, width: w, height: h)
    }

    /// The shortest move (in canvas fractions) that takes `moving` clear of `fixed`.
    private static func separation(moving m: CGRect, awayFrom f: CGRect, canvas: (w: Double, h: Double)) -> (direction: String, amount: Double) {
        let options: [(String, Double)] = [
            ("right", Double(f.maxX - m.minX) / canvas.w), ("left", Double(m.maxX - f.minX) / canvas.w),
            ("down", Double(f.maxY - m.minY) / canvas.h), ("up", Double(m.maxY - f.minY) / canvas.h),
        ]
        let best = options.min { $0.1 < $1.1 }!
        return (best.0, best.1)
    }

    // MARK: Text estimates (match `CompositeRenderer`'s caption: title, 6% spacing, date at 40% min 20 px)

    private static let lineHeight = 1.2

    /// The largest title size whose title and date lines fit `rectHeight`.
    private static func fittedTitleSize(rectHeight h: Double, showDate: Bool) -> Double {
        guard showDate else { return h / lineHeight }
        let room = h * 0.94
        let proportional = room / (lineHeight * 1.4)
        if proportional * 0.4 >= 20 { return proportional }
        return max((room - 20 * lineHeight) / lineHeight, 0)
    }

    private static func neededHeight(titleSize s: Double, showDate: Bool) -> Double {
        guard showDate else { return s * lineHeight }
        return (s * lineHeight + max(s * 0.4, 20) * lineHeight) / 0.94
    }

    // MARK: Colour

    private static func luminance(_ rgb: (r: Double, g: Double, b: Double)) -> Double {
        func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(rgb.r) + 0.7152 * channel(rgb.g) + 0.0722 * channel(rgb.b)
    }

    static func contrastRatio(_ a: (r: Double, g: Double, b: Double), _ b: (r: Double, g: Double, b: Double)) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func contrastingInk(for ground: (r: Double, g: Double, b: Double)) -> String {
        luminance(ground) > 0.18 ? "#1C1C1E" : "#FFFFFF"
    }

    // MARK: Formatting

    /// A canvas fraction rounded up to 2 decimals, so following the advice clears the problem.
    private static func fraction(_ value: Double) -> String {
        String(format: "%.2f", (value * 100 - 1e-9).rounded(.up) / 100)
    }

    private static func ratio(_ aspect: Double) -> String { String(format: "%.2f:1", aspect) }

    private static func pt(_ px: Double) -> String { String(format: "%.1f pt", px / Limits.dpi * 72) }
}

extension LayoutColor {
    /// `#RRGGBB` as 0…1 components, or nil when it isn't one.
    static func components(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}
