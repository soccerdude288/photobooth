import CoreGraphics
import Foundation

/// The designed print templates: for each Look a single (1 Shot), a strip (3 Shots, a 2×6 strip
/// pair on one 4×6) and a collage (3 or 4 Shots). All are 300 dpi 4×6, keep every Shot and every
/// piece of lockup text 40 px inside the edge, and carry a `PrintDesign` for the renderer.
enum PrintTemplates {
    static func id(_ look: PrintLook, _ kind: PrintKind) -> String { "\(look.id)-\(kind.rawValue)" }

    static let all: [Layout] = PrintLook.all.flatMap { look in
        PrintKind.allCases.map { template(look, $0) } + extraTemplates(for: look)
    }

    /// Extra templates shipped with a Look beyond its default single, strip and collage.
    private static func extraTemplates(for look: PrintLook) -> [Layout] {
        guard look.id == PrintLook.toile.id else { return [] }
        return [toileCathedral(look), toileAlbum(look), toileFullStrip(look)]
    }

    static func templates(forLook lookID: String) -> [Layout] {
        all.filter { $0.design?.lookID == lookID }
    }

    /// The template a Look starts a Collage Session with.
    static func defaultCollageID(forLook lookID: String) -> String { "\(lookID)-collage" }
    /// The template a Look starts a Single Session with.
    static func defaultSingleID(forLook lookID: String) -> String { "\(lookID)-single" }
    /// The template a Look starts a Photo strip Session with.
    static func defaultStripID(forLook lookID: String) -> String { "\(lookID)-strip" }

    // MARK: Switching Looks

    /// The templates to offer when the Event's Look changes. Nil for a role means "leave it": the
    /// Operator's own Layout, or one already in the new Look.
    struct Switch: Equatable {
        var collageID: String?
        var singleID: String?
        var stripID: String? = nil
        var isEmpty: Bool { collageID == nil && singleID == nil && stripID == nil }
    }

    /// What to offer after the Look changes to `lookID`, given the Layouts the Event uses now. Layouts
    /// the Operator built, or already in the new Look, are never touched; a designed template maps to
    /// the same kind in the new Look, and a plain built-in maps to the Look's default.
    static func suggestedSwitch(toLook lookID: String, collage: Layout, single: Layout, strip: Layout? = nil) -> Switch {
        // A Look without designed templates has nothing to switch to.
        guard !templates(forLook: lookID).isEmpty else { return Switch() }
        func target(for layout: Layout, fallback: String) -> String? {
            guard layout.isBuiltIn else { return nil }
            guard let design = layout.design else { return fallback }
            guard design.lookID != lookID else { return nil }
            return "\(lookID)-\(design.kind.rawValue)"
        }
        return Switch(collageID: target(for: collage, fallback: defaultCollageID(forLook: lookID)),
                      singleID: target(for: single, fallback: defaultSingleID(forLook: lookID)),
                      stripID: strip.flatMap { target(for: $0, fallback: defaultStripID(forLook: lookID)) })
    }

    // MARK: Geometry helpers

    private static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, portrait: Bool = false) -> LayoutRect {
        BuiltInLayouts.rect(x, y, w, h, portrait: portrait)
    }

    private static func panel(
        frame: (Double, Double, Double, Double)?, logo: (Double, Double, Double, Double)?,
        lockup: (Double, Double, Double, Double), alone: (Double, Double, Double, Double),
        alignment: LockupAlignment = .centre, aloneAlignment: LockupAlignment? = nil, nameSize: Double, portrait: Bool = false
    ) -> PrintPanel {
        func r(_ t: (Double, Double, Double, Double)) -> LayoutRect { rect(t.0, t.1, t.2, t.3, portrait: portrait) }
        return PrintPanel(frame: frame.map(r), lockup: r(lockup), lockupAlone: r(alone), logo: logo.map(r),
                          alignment: alignment, aloneAlignment: aloneAlignment, nameSize: nameSize)
    }

    private static func slots(_ rects: [LayoutRect], shots: [Int]? = nil, styles: [SlotStyle]) -> [LayoutSlot] {
        rects.enumerated().map { LayoutSlot(rect: $1, shot: shots?[$0] ?? $0, style: styles[$0 % styles.count]) }
    }

    private static func make(_ look: PrintLook, _ kind: PrintKind, id customID: String? = nil, name customName: String? = nil,
                             variant: String? = nil, portrait: Bool = false, paper: String? = nil,
                             slots: [LayoutSlot], panels: [PrintPanel]) -> Layout {
        let title = kind.rawValue.prefix(1).uppercased() + kind.rawValue.dropFirst()
        return Layout(id: customID ?? id(look, kind), name: customName ?? "\(look.name) \(title)", isPortrait: portrait,
                      background: LayoutBackground(colorHex: look.palette.ground, imageFileName: paper), slots: slots, texts: [],
                      design: PrintDesign(lookID: look.id, kind: kind, panels: panels, variant: variant), isBuiltIn: true)
    }

    private static func template(_ look: PrintLook, _ kind: PrintKind) -> Layout {
        switch (look.id, kind) {
        case ("snapSpot", .single): return snapSpotSingle(look)
        case ("snapSpot", .collage): return snapSpotCollage(look)
        case ("snapSpot", .strip): return strip(look)
        case ("neonParty", .single): return neonSingle(look)
        case ("neonParty", .collage): return neonCollage(look)
        case ("blackTie", .single): return blackTieSingle(look)
        case ("blackTie", .collage): return blackTieCollage(look)
        case ("weddingEditorial", .single): return weddingSingle(look)
        case ("weddingEditorial", .collage): return weddingCollage(look)
        case ("kidsPop", .single): return kidsSingle(look)
        case ("kidsPop", .collage): return kidsCollage(look)
        case ("editorial", .single): return editorialSingle(look)
        case ("editorial", .collage): return editorialCollage(look)
        case ("studio", .single): return studioSingle(look)
        case ("studio", .collage): return studioCollage(look)
        case ("olive", .single): return oliveSingle(look)
        case ("olive", .collage): return oliveCollage(look)
        case ("halloween", .single): return halloweenSingle(look)
        case ("halloween", .collage): return halloweenCollage(look)
        case ("halloween", .strip): return strip(look)
        case ("fall", .single): return fallSingle(look)
        case ("fall", .collage): return fallCollage(look)
        case ("fall", .strip): return strip(look)
        case ("vintageHarvestTea", .single): return teaSingle(look)
        case ("vintageHarvestTea", .collage): return teaCollage(look)
        case ("vintageHarvestTea", .strip): return strip(look)
        case ("toile", .single): return toileInvitation(look)
        case ("toile", .collage): return toileFolio(look)
        case ("toile", .strip): return toileStrip(look)
        default: return strip(look)
        }
    }

    // MARK: SnapSpot Booth

    /// Minimalist gallery single on Soft Backdrop (#FAF8F5) with generous negative space,
    /// small S mark (or host logo) on the left and Bricolage Grotesque + Space Mono lockup along the foot.
    private static func snapSpotSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(110, 100, 1580, 860)], styles: [SlotStyle(cornerRadius: 14)]), panels: [
            panel(frame: nil, logo: (110, 995, 110, 110), lockup: (250, 985, 1440, 130),
                  alone: (110, 985, 1580, 130), alignment: .spread, nameSize: 96),
        ])
    }

    /// Clean 3-Shot editorial grid on Soft Backdrop paper with crisp 14 px photo corners and minimal footer.
    private static func snapSpotCollage(_ look: PrintLook) -> Layout {
        let slot = SlotStyle(cornerRadius: 14)
        return make(look, .collage,
                    slots: slots([rect(110, 100, 1050, 740), rect(1196, 100, 494, 352), rect(1196, 488, 494, 352)],
                                 styles: [slot]),
                    panels: [
                        panel(frame: nil, logo: (110, 895, 130, 130), lockup: (272, 880, 1418, 175),
                              alone: (110, 880, 1580, 175), alignment: .spread, nameSize: 108),
                    ])
    }

    // MARK: Neon Party

    private static let neonSlot = SlotStyle(cornerRadius: 22)

    private static func neonSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(110, 110, 1580, 840)], styles: [neonSlot]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (110, 985, 170, 120), lockup: (310, 975, 1380, 130),
                  alone: (110, 975, 1580, 130), alignment: .spread, nameSize: 100),
        ])
    }

    private static func neonCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 110, 1060, 700), rect(1210, 110, 480, 330), rect(1210, 480, 480, 330)],
                                          styles: [neonSlot]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (110, 880, 240, 190), lockup: (380, 865, 1310, 220),
                  alone: (110, 865, 1580, 220), nameSize: 130),
        ])
    }

    // MARK: Black Tie

    private static let deco = SlotStyle()

    private static func blackTieSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(110, 150, 1120, 840)], styles: [deco]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (1310, 170, 340, 190), lockup: (1270, 400, 420, 600),
                  alone: (1270, 230, 420, 740), nameSize: 120),
        ])
    }

    private static func blackTieCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 150, 560, 400), rect(720, 150, 560, 400), rect(110, 600, 560, 400),
                                           rect(720, 600, 560, 400)], styles: [deco]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (1340, 170, 330, 190), lockup: (1320, 390, 380, 600),
                  alone: (1320, 200, 380, 770), nameSize: 120),
        ])
    }

    // MARK: Wedding Editorial

    private static let editorial = SlotStyle()

    private static func weddingSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(210, 115, 1380, 800)], styles: [editorial]), panels: [
            panel(frame: (56, 56, 1688, 1088), logo: (210, 955, 210, 140), lockup: (450, 945, 900, 155),
                  alone: (330, 945, 1140, 155), nameSize: 100),
        ])
    }

    private static func weddingCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(660, 140, 1010, 700), rect(130, 140, 470, 330), rect(130, 510, 470, 330)],
                                          styles: [editorial]), panels: [
            panel(frame: (56, 56, 1688, 1088), logo: (130, 905, 270, 180), lockup: (440, 895, 1230, 200),
                  alone: (130, 895, 1540, 200), nameSize: 110),
        ])
    }

    // MARK: Kids Pop

    private static func kidsSlot(_ tilt: Double) -> SlotStyle {
        SlotStyle(cornerRadius: 26, borderWidth: 14, shadow: true, tilt: tilt)
    }

    private static func kidsSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(440, 150, 1260, 840)], styles: [kidsSlot(1.5)]), panels: [
            panel(frame: (46, 46, 1708, 1108), logo: (110, 170, 270, 170), lockup: (90, 370, 310, 620),
                  alone: (90, 250, 310, 700), nameSize: 130),
        ])
    }

    private static func kidsCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(470, 183, 590, 394), rect(1110, 183, 590, 394), rect(470, 623, 590, 394),
                                           rect(1110, 623, 590, 394)],
                                          styles: [kidsSlot(-1.5), kidsSlot(1.2), kidsSlot(1.2), kidsSlot(-1.5)]), panels: [
            panel(frame: (46, 46, 1708, 1108), logo: (110, 170, 270, 170), lockup: (90, 370, 310, 620),
                  alone: (90, 250, 310, 700), nameSize: 130),
        ])
    }

    // MARK: Editorial

    /// A magazine page: the photo on the left, the name set like a headline in the right column,
    /// bottom-weighted, with the logo at the column's head.
    private static func editorialSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(110, 110, 1140, 980)], styles: [SlotStyle()]), panels: [
            panel(frame: nil, logo: (1310, 130, 300, 200), lockup: (1310, 560, 380, 530),
                  alone: (1310, 450, 380, 640), alignment: .leading, nameSize: 110),
        ])
    }

    /// A hero and two, then the name and date on one line along the foot with a fine rule between.
    private static func editorialCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 110, 1060, 760), rect(1210, 110, 480, 360), rect(1210, 510, 480, 360)],
                                          styles: [SlotStyle()]), panels: [
            panel(frame: nil, logo: (110, 925, 200, 160), lockup: (350, 920, 1340, 170),
                  alone: (110, 920, 1580, 170), alignment: .spread, nameSize: 110),
        ])
    }

    // MARK: Studio

    /// A gallery wall: one 3:2 photo hung on white with the name beside it like a wall label.
    private static func studioSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(110, 200, 1200, 800)], styles: [SlotStyle()]), panels: [
            panel(frame: nil, logo: (1370, 200, 220, 160), lockup: (1370, 600, 320, 400),
                  alone: (1370, 400, 320, 600), alignment: .leading, nameSize: 90),
        ])
    }

    /// A contact sheet: four 3:2 frames in a grid, labelled in the side column.
    private static func studioCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 190, 570, 380), rect(740, 190, 570, 380), rect(110, 630, 570, 380),
                                           rect(740, 630, 570, 380)], styles: [SlotStyle()]), panels: [
            // Gutters wide enough that neighbouring crop marks stay apart.
            panel(frame: nil, logo: (1370, 190, 220, 160), lockup: (1370, 600, 320, 410),
                  alone: (1370, 400, 320, 610), alignment: .leading, nameSize: 90),
        ])
    }

    // MARK: Olive

    /// The olive-branch paper (`builtin:olive-paper`); its leaves enter from the top left, so the
    /// landscape templates keep that corner clear. The strip pair stays on plain paper: the artwork
    /// can't be cropped to the same leaves on both halves.
    private static let olivePaper = "builtin:olive-paper"

    /// One photo to the right of the leaves, the name and date centred beneath it.
    private static func oliveSingle(_ look: PrintLook) -> Layout {
        make(look, .single, paper: olivePaper, slots: slots([rect(580, 110, 1110, 740)], styles: [SlotStyle()]), panels: [
            panel(frame: nil, logo: (580, 905, 200, 165), lockup: (820, 885, 870, 205),
                  alone: (580, 885, 1110, 205), nameSize: 100),
        ])
    }

    /// A triptych beside the leaves, then the logo, name and date centred below like stationery.
    private static func oliveCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, paper: olivePaper,
             slots: slots([rect(480, 110, 376, 500), rect(897, 110, 376, 500), rect(1314, 110, 376, 500)], styles: [SlotStyle()]),
             panels: [
                 panel(frame: nil, logo: (985, 660, 200, 130), lockup: (480, 810, 1210, 280),
                       alone: (480, 660, 1210, 430), nameSize: 120),
             ])
    }

    // MARK: Halloween

    private static let haunted = SlotStyle(cornerRadius: 6)

    /// One big photo, and beside it a moonlit column: the harvest moon at its head (drawn where
    /// the column leaves room), the pumpkin name and green date below, the logo at its foot.
    private static func halloweenSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(110, 110, 1180, 980)], styles: [haunted]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (1360, 905, 310, 165), lockup: (1330, 450, 360, 420),
                  alone: (1330, 450, 360, 620), nameSize: 110),
        ])
    }

    /// A hero and two, then the logo and lockup along the foot, with the moon rising in the
    /// bottom-right corner they leave free.
    private static func halloweenCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 110, 1000, 700), rect(1150, 110, 540, 330), rect(1150, 480, 540, 330)],
                                          styles: [haunted]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (110, 880, 230, 200), lockup: (380, 865, 960, 225),
                  alone: (110, 865, 1230, 225), nameSize: 120),
        ])
    }

    // MARK: Fall

    /// A white snapshot mat with a soft shadow, laid down a little crooked among the leaves.
    private static func snapshot(_ tilt: Double) -> SlotStyle { SlotStyle(borderWidth: 18, shadow: true, tilt: tilt) }

    /// One big snapshot on the right, and on the left the lockup with the logo
    /// below it; leaves fall in the room around them, thickest above the name.
    private static func fallSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(530, 110, 1160, 980)], styles: [snapshot(-1)]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (130, 870, 320, 180), lockup: (90, 400, 400, 410),
                  alone: (90, 300, 400, 600), nameSize: 100),
        ])
    }

    /// Three tall snapshots in a row, then the logo and lockup along the foot, with leaves gathered
    /// in the bottom-right corner they leave free.
    private static func fallCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 110, 500, 680), rect(650, 110, 500, 680), rect(1190, 110, 500, 680)],
                                          styles: [snapshot(-1.8), snapshot(1.2), snapshot(-0.8)]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (110, 860, 230, 210), lockup: (380, 845, 960, 240),
                  alone: (110, 845, 1230, 240), nameSize: 116),
        ])
    }

    // MARK: Vintage Harvest Tea

    /// A white mat like a pressed-flower keepsake card, laid down a little crooked among the blossoms.
    private static func keepsake(_ tilt: Double) -> SlotStyle { SlotStyle(cornerRadius: 4, borderWidth: 20, shadow: true, tilt: tilt) }

    /// One big keepsake on the right, and on the left the lockup with the logo below it; wildflowers
    /// grow in the room around them.
    private static func teaSingle(_ look: PrintLook) -> Layout {
        make(look, .single, slots: slots([rect(530, 110, 1160, 980)], styles: [keepsake(-0.8)]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (130, 870, 320, 180), lockup: (90, 400, 400, 410),
                  alone: (90, 300, 400, 600), nameSize: 100),
        ])
    }

    /// Three tall keepsakes in a row, then the logo and lockup along the foot.
    private static func teaCollage(_ look: PrintLook) -> Layout {
        make(look, .collage, slots: slots([rect(110, 110, 500, 680), rect(650, 110, 500, 680), rect(1190, 110, 500, 680)],
                                          styles: [keepsake(-1.4), keepsake(1.0), keepsake(-0.6)]), panels: [
            panel(frame: (50, 50, 1700, 1100), logo: (110, 860, 230, 210), lockup: (380, 845, 960, 240),
                  alone: (110, 845, 1230, 240), nameSize: 116),
        ])
    }

    // MARK: Toile (6 bespoke stationery layouts)

    /// Single ("Toile Invitation", 1200×1800 portrait): the wedding invitation itself, framed by a
    /// full-perimeter copperplate botanical border, concave-notched inner hairline, segmental-arch
    /// portrait plate, and generous calligraphy signature lockup below.
    private static func toileInvitation(_ look: PrintLook) -> Layout {
        make(look, .single, name: "Toile Invitation", variant: "invitation", portrait: true,
             slots: slots([rect(192, 200, 816, 720, portrait: true)],
                          styles: [SlotStyle(mask: .arch(rise: 132))]),
             panels: [
                 panel(frame: (132, 132, 936, 1536), logo: (420, 1456, 360, 168),
                       lockup: (176, 974, 848, 464), alone: (176, 974, 848, 636),
                       nameSize: 132, portrait: true),
             ])
    }

    /// Default Collage ("Toile Folio", 1800×1200 landscape, 3 Shots): an open folded wedding card.
    /// Left page holds three notched-corner stationery plates (hero + two companions); right page
    /// showcases the couple's circular monogram seal hugged by an engraved botanical half-wreath.
    private static func toileFolio(_ look: PrintLook) -> Layout {
        let notched = SlotStyle(mask: .notched(radius: 22))
        return make(look, .collage, name: "Toile Folio", variant: "folio",
                    slots: slots([rect(76, 86, 780, 520), rect(76, 634, 378, 300), rect(478, 634, 378, 300)],
                                 styles: [notched]),
                    panels: [
                        panel(frame: (54, 54, 1692, 1092), logo: (1184, 896, 300, 178),
                              lockup: (1114, 326, 440, 444), alone: (1114, 326, 440, 444),
                              nameSize: 108),
                    ])
    }

    /// Collage 2 ("Toile Cathedral", 1200×1800 portrait, 3 Shots): an arched portrait hero over two
    /// companion plates, joined at their T-junction by a raised circular seal medallion, with corner
    /// engravings flanking the calligraphy lockup along the foot.
    private static func toileCathedral(_ look: PrintLook) -> Layout {
        make(look, .collage, id: "\(look.id)-collage-cathedral", name: "Toile Cathedral",
             variant: "cathedral", portrait: true,
             slots: slots([rect(100, 108, 1000, 740, portrait: true),
                           rect(100, 888, 482, 390, portrait: true),
                           rect(618, 888, 482, 390, portrait: true)],
                          styles: [SlotStyle(mask: .arch(rise: 168)), SlotStyle(), SlotStyle()]),
             panels: [
                 panel(frame: (54, 54, 1092, 1692), logo: (116, 1348, 224, 210),
                       lockup: (364, 1330, 720, 350), alone: (140, 1330, 920, 350),
                       nameSize: 122, portrait: true),
             ])
    }

    /// Collage 3 ("Toile Album", 1800×1200 landscape, 4 Shots): four tilted 3:2 keepsake prints held
    /// by periwinkle photo-corner mounts, bridged at the centre by a pressed botanical sprig, with a
    /// vertical editorial signature column on the right.
    private static func toileAlbum(_ look: PrintLook) -> Layout {
        func mounted(_ tilt: Double) -> SlotStyle {
            SlotStyle(borderWidth: 10, shadow: true, tilt: tilt)
        }
        return make(look, .collage, id: "\(look.id)-collage-album", name: "Toile Album", variant: "album",
                    slots: slots([rect(108, 128, 564, 376), rect(732, 128, 564, 376),
                                  rect(108, 564, 564, 376), rect(732, 564, 564, 376)],
                                 styles: [mounted(-1.0), mounted(0.8), mounted(0.7), mounted(-0.9)]),
                    panels: [
                        panel(frame: (54, 54, 1692, 1092), logo: (1386, 150, 280, 210),
                              lockup: (1356, 400, 344, 560), alone: (1356, 240, 344, 720),
                              nameSize: 102),
                    ])
    }

    /// Photo Strip ("Toile Strip", 1200×1800 portrait, 2 identical 2×6 cuttable halves): three panes
    /// unified inside one tall arched conservatory window divided by crisp paper mullions, with
    /// engraved spandrel sprigs and the calligraphy signature & date at the foot.
    private static func toileStrip(_ look: PrintLook) -> Layout {
        var rects: [LayoutRect] = []
        var styles: [SlotStyle] = []
        for column in 0..<2 {
            let ox = Double(column) * 600
            rects.append(rect(74 + ox, 80, 452, 444, portrait: true))
            styles.append(SlotStyle(mask: .arch(rise: 132)))
            rects.append(rect(74 + ox, 546, 452, 376, portrait: true))
            styles.append(SlotStyle())
            rects.append(rect(74 + ox, 944, 452, 376, portrait: true))
            styles.append(SlotStyle())
        }
        let panels = (0..<2).map { column -> PrintPanel in
            let ox = Double(column) * 600
            return panel(frame: (58 + ox, 64, 484, 1300), logo: (176 + ox, 1372, 248, 128),
                         lockup: (64 + ox, 1510, 472, 224), alone: (64 + ox, 1372, 472, 362),
                         nameSize: 102, portrait: true)
        }
        return make(look, .strip, name: "Toile Strip", variant: "window", portrait: true,
                    slots: slots(rects, shots: (0..<6).map { $0 % 3 }, styles: styles), panels: panels)
    }

    /// Photo Strip 2 ("Toile Strip (No Logo)", 1200×1800 portrait, 2 identical 2×6 cuttable halves):
    /// the same arched conservatory window and calligraphy signature & date at the foot, without a
    /// logo slot so all three panes expand wider and taller into the freed space.
    private static func toileFullStrip(_ look: PrintLook) -> Layout {
        var rects: [LayoutRect] = []
        var styles: [SlotStyle] = []
        for column in 0..<2 {
            let ox = Double(column) * 600
            rects.append(rect(60 + ox, 70, 480, 500, portrait: true))
            styles.append(SlotStyle(mask: .arch(rise: 138)))
            rects.append(rect(60 + ox, 592, 480, 430, portrait: true))
            styles.append(SlotStyle())
            rects.append(rect(60 + ox, 1044, 480, 430, portrait: true))
            styles.append(SlotStyle())
        }
        let panels = (0..<2).map { column -> PrintPanel in
            let ox = Double(column) * 600
            return panel(frame: (46 + ox, 56, 508, 1432), logo: nil,
                         lockup: (56 + ox, 1518, 488, 224), alone: (56 + ox, 1518, 488, 224),
                         nameSize: 102, portrait: true)
        }
        return make(look, .strip, id: "\(look.id)-strip-full", name: "Toile Strip (No Logo)",
                    variant: "windowFull", portrait: true,
                    slots: slots(rects, shots: (0..<6).map { $0 % 3 }, styles: styles), panels: panels)
    }

    // MARK: Strips

    /// Two identical 2×6 strips on one 4×6 (the booth trick that doubles paper yield): three Shots
    /// each, cut down the middle, so each half is framed, dressed and captioned on its own.
    private static func strip(_ look: PrintLook) -> Layout {
        let motif = look.motif
        // Photos sit further in where the Look trims them.
        let trimmed = motif == .artDeco || motif == .hairline || motif == .cropMarks || motif == .hauntedNight
            || motif == .fallenLeaves || motif == .wildflowerLace
        let inset: Double = trimmed ? 90 : 76
        let width: Double = trimmed ? 420 : 448
        let height: Double = trimmed ? 380 : 400
        let gap: Double = trimmed ? 46 : 30
        let top: Double = trimmed ? 100 : 86
        let footerTop = top + 3 * height + 2 * gap + 38

        var rects: [LayoutRect] = []
        var styles: [SlotStyle] = []
        for column in 0..<2 {
            for row in 0..<3 {
                rects.append(rect(inset + Double(column) * 600, top + Double(row) * (height + gap), width, height, portrait: true))
                switch motif {
                case .snapSpot: styles.append(SlotStyle(cornerRadius: 12))
                case .neonFrame: styles.append(neonSlot)
                case .confetti: styles.append(SlotStyle(cornerRadius: 24, borderWidth: 12, shadow: true, tilt: row == 1 ? 1.4 : -1.4))
                default: styles.append(SlotStyle())
                }
            }
        }
        let panels = (0..<2).map { column -> PrintPanel in
            let x = Double(column) * 600
            return panel(frame: (46 + x, 46, 508, 1708), logo: (170 + x, footerTop, 260, 100),
                         lockup: (76 + x, footerTop + 112, 448, 1722 - footerTop - 112),
                         alone: (76 + x, footerTop, 448, 1722 - footerTop), nameSize: 120, portrait: true)
        }
        return make(look, .strip, portrait: true,
                    slots: slots(rects, shots: (0..<6).map { $0 % 3 }, styles: styles), panels: panels)
    }
}
