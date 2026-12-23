import Foundation

/// Layouts that keep 160 px (13.5 mm) clear on every outer edge, for a printer whose head leaves a blank band
/// along one edge (`PrintDeadZone`, 2026-11-22). Whichever edge it is, a band up to about 12.5 mm falls on plain
/// background, so the dead-zone workaround paints it and moves nothing: no shrinking, no cropping. Plain
/// colour backgrounds only, so the band matches the paper around it.
extension BuiltInLayouts {
    static let wideBorder: [Layout] = [wideBorderSingle, wideBorderPortrait, wideBorderThree, wideBorderStrips]

    static let wideBorderSingle = Layout(
        id: "wideBorderSingle", name: "Wide border single", background: LayoutBackground(colorHex: "#FFFFFF"),
        slots: [LayoutSlot(rect: rect(160, 160, 1480, 720), shot: 0)],
        texts: [LayoutText(rect: rect(160, 900, 1480, 140), font: .serif, size: 56)], isBuiltIn: true)

    static let wideBorderPortrait = Layout(
        id: "wideBorderPortrait", name: "Wide border single (portrait)", isPortrait: true,
        background: LayoutBackground(colorHex: "#FFFFFF"),
        slots: [LayoutSlot(rect: rect(160, 160, 880, 1180, portrait: true), shot: 0)],
        texts: [LayoutText(rect: rect(160, 1380, 880, 260, portrait: true), font: .serif, size: 76)], isBuiltIn: true)

    /// One large Shot and two small ones beside it.
    static let wideBorderThree = Layout(
        id: "wideBorderThree", name: "Wide border three", background: LayoutBackground(colorHex: "#FFFFFF"),
        slots: [
            LayoutSlot(rect: rect(160, 160, 960, 720), shot: 0),
            LayoutSlot(rect: rect(1150, 160, 490, 345), shot: 1),
            LayoutSlot(rect: rect(1150, 535, 490, 345), shot: 2),
        ],
        texts: [LayoutText(rect: rect(160, 900, 1480, 140), font: .serif, size: 56)], isBuiltIn: true)

    /// Two identical 2×6 strips, cut down the middle like `stripPair` (`PrintSheetKind.strips`), with the wide
    /// margin on the sheet's outer edges and the usual 20 px either side of the cut.
    static let wideBorderStrips = Layout(
        id: "wideBorderStrips", name: "Wide border strip pair", isPortrait: true,
        background: LayoutBackground(colorHex: "#FFFFFF"),
        slots: (0..<6).map { index in
            let column = Double(index / 3), row = Double(index % 3)
            return LayoutSlot(rect: rect(160 + column * 460, 160 + row * 400, 420, 380, portrait: true), shot: index % 3)
        },
        texts: [LayoutText(rect: rect(160, 1380, 420, 260, portrait: true), font: .serif, size: 48),
                LayoutText(rect: rect(620, 1380, 420, 260, portrait: true), font: .serif, size: 48)],
        isBuiltIn: true)
}
