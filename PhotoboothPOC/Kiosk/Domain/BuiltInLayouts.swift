import CoreGraphics
import Foundation

/// The Layouts that ship with the booth. Ids are stable strings: the four oldest match
/// `LayoutPreset` raw values so Events saved before the Layout library still resolve.
enum BuiltInLayouts {
    static let defaultCollageID = "heroAndTwo"
    static let defaultSingleID = "polaroid"
    static let defaultStripID = "stripPair"

    /// The geometry-only Layouts, then the designed print templates of each Look.
    static let all: [Layout] = [
        editorialPortrait, studioDiptych, oliveTriptych, galleryFour,
        single, heroAndTwo, stripOfThree, classicFourUp, polaroid, bigPlusThree, twoUp, stripPair,
        fullBleedLogo, fullBleedLogoPortrait, fullBleed, fullBleedPortrait, plainStripPair,
    ] + wideBorder + PrintTemplates.all

    static func layout(id: String) -> Layout? { all.first { $0.id == id } }

    // MARK: Helpers

    /// A rect given in pixels of the Layout's canvas.
    static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, portrait: Bool = false) -> LayoutRect {
        let canvas = Layout.canvasSize(isPortrait: portrait)
        return LayoutRect(x: x / canvas.width, y: y / canvas.height, width: w / canvas.width, height: h / canvas.height)
    }

    private static func builtIn(
        id: String, name: String, isPortrait: Bool = false, background: LayoutBackground = LayoutBackground(),
        slots: [LayoutSlot], texts: [LayoutText]
    ) -> Layout {
        Layout(id: id, name: name, isPortrait: isPortrait, background: background, slots: slots, texts: texts, isBuiltIn: true)
    }

    private static func slots(_ rects: [LayoutRect], style: SlotStyle? = nil) -> [LayoutSlot] {
        rects.enumerated().map { LayoutSlot(rect: $1, shot: $0, style: style) }
    }

    /// The Event name and date, centred in a band. Sized like the original footer caption.
    private static func caption(_ x: Double, _ y: Double, _ w: Double, _ h: Double, portrait: Bool = false) -> LayoutText {
        LayoutText(rect: rect(x, y, w, h, portrait: portrait), font: .serif, size: min(h * 0.32, 110))
    }

    // MARK: Refined collection

    static let editorialPortrait = builtIn(
        id: "editorialPortrait", name: "Editorial / Portrait", isPortrait: true,
        background: LayoutBackground(colorHex: "#F2EBDD"),
        slots: slots([rect(100, 100, 1000, 1250, portrait: true)]),
        texts: [LayoutText(rect: rect(100, 1420, 1000, 270, portrait: true), font: .serif, size: 76, colorHex: "#292521")])

    static let studioDiptych = builtIn(
        id: "studioDiptych", name: "Studio / Diptych",
        background: LayoutBackground(colorHex: "#F7F7F2"),
        slots: slots([rect(80, 80, 800, 820), rect(920, 80, 800, 820)]),
        texts: [LayoutText(rect: rect(80, 950, 1640, 170), font: .sans, size: 48, colorHex: "#202020")])

    static let oliveTriptych = builtIn(
        id: "oliveTriptych", name: "Olive / Triptych",
        background: LayoutBackground(colorHex: "#E8EADD", imageFileName: "builtin:olive-paper"),
        slots: slots([rect(80, 220, 520, 650), rect(640, 220, 520, 650), rect(1200, 220, 520, 650)]),
        texts: [LayoutText(rect: rect(80, 925, 1640, 195), font: .serif, size: 64, colorHex: "#283C30")])

    static let galleryFour = builtIn(
        id: "galleryFour", name: "Studio / Contact sheet", isPortrait: true,
        background: LayoutBackground(colorHex: "#202020"),
        slots: slots([rect(80, 80, 500, 650, portrait: true), rect(620, 80, 500, 650, portrait: true),
                      rect(80, 770, 500, 650, portrait: true), rect(620, 770, 500, 650, portrait: true)]),
        texts: [LayoutText(rect: rect(80, 1480, 1040, 240, portrait: true), font: .sans, size: 50, colorHex: "#F3F3EF")])

    // MARK: Legacy four

    static let single = builtIn(
        id: "single", name: "Single",
        slots: slots([rect(180, 40, 1440, 960)]),
        texts: [caption(40, 1020, 1720, 140)])

    /// Review's 720×480 card at 2.5×: 16 px margin, 456×304 hero, 216×144 small slots, 16 px gutters.
    static let heroAndTwo = builtIn(
        id: "heroAndTwo", name: "Hero and two",
        slots: slots([rect(40, 40, 1140, 760), rect(1220, 40, 540, 360), rect(1220, 440, 540, 360)]),
        texts: [caption(40, 820, 1720, 340)])

    static let stripOfThree = builtIn(
        id: "stripOfThree", name: "Strip of three", isPortrait: true,
        slots: slots((0..<3).map { rect(210, 40 + Double($0) * 540, 780, 520, portrait: true) }),
        texts: [caption(40, 1660, 1120, 100, portrait: true)])

    static let classicFourUp = builtIn(
        id: "classicFourUp", name: "Classic four-up",
        slots: slots([rect(190, 40, 690, 460), rect(920, 40, 690, 460), rect(190, 520, 690, 460), rect(920, 520, 690, 460)]),
        texts: [caption(40, 1000, 1720, 160)])

    // MARK: New templates

    /// One Shot in a white Polaroid frame with a thick caption band.
    static let polaroid = builtIn(
        id: "polaroid", name: "Polaroid single",
        background: LayoutBackground(colorHex: "#E9E2D3"),
        slots: [LayoutSlot(rect: rect(170, 40, 1460, 1120), shot: 0,
                           style: SlotStyle(cornerRadius: 6, borderWidth: 40, bottomBorderWidth: 160, shadow: true))],
        texts: [caption(210, 1000, 1380, 160)])

    /// Portrait: one large Shot on top, three small ones below.
    static let bigPlusThree = builtIn(
        id: "bigPlusThree", name: "Big + three", isPortrait: true,
        slots: slots([
            rect(40, 40, 1120, 960, portrait: true),
            rect(40, 1020, 360, 360, portrait: true), rect(420, 1020, 360, 360, portrait: true),
            rect(800, 1020, 360, 360, portrait: true),
        ]),
        texts: [caption(40, 1420, 1120, 340, portrait: true)])

    /// Two Shots side by side with a footer.
    static let twoUp = builtIn(
        id: "twoUp", name: "Two-up",
        slots: slots([rect(40, 40, 840, 800), rect(920, 40, 840, 800)]),
        texts: [caption(40, 880, 1720, 280)])

    /// Two identical 2×6 strips on one 4×6 sheet, three Shots each, cut down the middle. Printed on a DNP, the
    /// booth asks for its cut-in-half media (`PrintSheetKind.strips`).
    static let stripPair = builtIn(
        id: "stripPair", name: "Photo strip pair", isPortrait: true,
        slots: (0..<6).map { index in
            let column = Double(index / 3), row = Double(index % 3)
            return LayoutSlot(rect: rect(40 + column * 580, 40 + row * 530, 540, 500, portrait: true), shot: index % 3)
        },
        texts: [caption(40, 1630, 540, 130, portrait: true), caption(620, 1630, 540, 130, portrait: true)])

    /// `stripPair` with nothing but the photos: no name or date, so the three Shots of each strip share
    /// its full height. Cut down the middle like `stripPair` (`PrintSheetKind.strips`).
    static let plainStripPair = builtIn(
        id: "plainStripPair", name: "Plain strip pair", isPortrait: true,
        slots: (0..<6).map { index in
            let column = Double(index / 3), row = Double(index % 3)
            return LayoutSlot(rect: rect(40 + column * 580, 40 + row * 580, 540, 560, portrait: true), shot: index % 3)
        },
        texts: [])

    // MARK: Full bleed

    /// One Shot filling the whole page, edge to edge, with only the host logo in the bottom-right
    /// corner, about 1 in across and 80 px in from the edges. No name or date; without a logo it is just the photo.
    static let fullBleedLogo = Layout(
        id: "fullBleedLogo", name: "Full photo + logo", background: LayoutBackground(colorHex: "#000000"),
        slots: [LayoutSlot(rect: rect(0, 0, 1800, 1200), shot: 0, fullBleed: true)],
        logo: rect(1300, 800, 420, 320), isBuiltIn: true)

    static let fullBleedLogoPortrait = Layout(
        id: "fullBleedLogoPortrait", name: "Full photo + logo (portrait)", isPortrait: true,
        background: LayoutBackground(colorHex: "#000000"),
        slots: [LayoutSlot(rect: rect(0, 0, 1200, 1800, portrait: true), shot: 0, fullBleed: true)],
        logo: rect(760, 1400, 360, 320, portrait: true), isBuiltIn: true)

    /// One Shot filling the whole page, edge to edge, and nothing else: no logo, name or date.
    static let fullBleed = Layout(
        id: "fullBleed", name: "Full photo", background: LayoutBackground(colorHex: "#000000"),
        slots: [LayoutSlot(rect: rect(0, 0, 1800, 1200), shot: 0, fullBleed: true)], isBuiltIn: true)

    static let fullBleedPortrait = Layout(
        id: "fullBleedPortrait", name: "Full photo (portrait)", isPortrait: true,
        background: LayoutBackground(colorHex: "#000000"),
        slots: [LayoutSlot(rect: rect(0, 0, 1200, 1800, portrait: true), shot: 0, fullBleed: true)], isBuiltIn: true)
}
