import CoreGraphics
import Testing
@testable import PhotoboothPOC

/// Where the frame mask's clear window lands (`KeptRegion`): the slot's photo rect cropped from the
/// 3:2 Shot, the Shot placed in the preview's own aspect-fill picture, the picture placed in the view.
struct KeptRegionTests {
    /// iPad Pro 11 and an iPhone, landscape (the app is landscape only) and portrait.
    private let ipad = CGSize(width: 1194, height: 834)
    private let phone = CGSize(width: 852, height: 393)
    private let phonePortrait = CGSize(width: 393, height: 852)
    private let hd = CGSize(width: 1920, height: 1080)

    private func layout(_ id: String) throws -> Layout { try #require(BuiltInLayouts.layout(id: id)) }

    private func expect(_ rect: CGRect?, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                        sourceLocation: SourceLocation = #_sourceLocation) throws {
        let rect = try #require(rect, sourceLocation: sourceLocation)
        #expect(abs(rect.minX - x) < 0.5 && abs(rect.minY - y) < 0.5 && abs(rect.width - width) < 0.5 && abs(rect.height - height) < 0.5,
                "got \(rect), wanted (\(x), \(y), \(width), \(height))", sourceLocation: sourceLocation)
    }

    // MARK: - iPad, landscape, Capture Card

    @Test func aPortraitSlotOnALandscapeIPadIsACentredTallRect() throws {
        // Editorial / Portrait's slot is 1000×1250 (4:5). The 3:2 Shot fills the iPad's height
        // (834 pt) and is 1251 pt wide, so the slot keeps 834 × 0.8 = 667 pt, centred.
        let rect = KeptRegion.rect(layout: try layout("editorialPortrait"), shotNumber: 1, framing: .captureCard, viewSize: ipad)
        try expect(rect, 263.4, 0, 667.2, 834)
        #expect(abs(try #require(rect).midX - ipad.width / 2) < 0.01)
    }

    @Test func aWideSlotOnA16by9PreviewKeepsAShortBandOfTheShot() throws {
        // A 2:1 slot on a 1920×1080 view: the picture is the view, the 3:2 Shot is pillarboxed to
        // 1620 pt wide, the slot keeps its full width and 810 pt of height.
        let rect = KeptRegion.rect(slotAspect: 2, framing: .captureCard, viewSize: hd)
        try expect(rect, 150, 135, 1620, 810)
    }

    @Test func aWideSlotCrossesTheIPadsEdgesAndIsClippedToThem() throws {
        // On the 4:3 iPad the Shot is 1251 pt wide, wider than the screen.
        let rect = KeptRegion.rect(slotAspect: 2, framing: .captureCard, viewSize: ipad)
        try expect(rect, 0, 104.25, 1194, 625.5)
    }

    @Test func aSquareSlotFromBigPlusThree() throws {
        let big = try layout("bigPlusThree")
        #expect(KeptRegion.slotPhotoSize(layout: big, shotNumber: 2) == CGSize(width: 360, height: 360))
        try expect(KeptRegion.rect(layout: big, shotNumber: 2, framing: .captureCard, viewSize: ipad), 180, 0, 834, 834)
        // Its first Shot is the big 1120 × 960 slot.
        try expect(KeptRegion.rect(layout: big, shotNumber: 1, framing: .captureCard, viewSize: ipad), 110.5, 0, 973, 834)
    }

    @Test func aSlotTheShapeOfTheShotLeavesNothingToMask() throws {
        // 3:2 slots on a 3:2-filling iPad view: Hero and two, Strip of three, Polaroid's photo.
        #expect(KeptRegion.rect(layout: try layout("heroAndTwo"), shotNumber: 1, framing: .captureCard, viewSize: ipad) == nil)
        #expect(KeptRegion.rect(layout: try layout("heroAndTwo"), shotNumber: 3, framing: .captureCard, viewSize: ipad) == nil)
        #expect(KeptRegion.rect(layout: try layout("stripOfThree"), shotNumber: 2, framing: .captureCard, viewSize: ipad) == nil)
        #expect(KeptRegion.rect(layout: try layout("single"), shotNumber: 1, framing: .captureCard, viewSize: ipad) == nil)
    }

    @Test func aPolaroidSlotKeepsThePhotoRectNotTheSlotRect() throws {
        let polaroid = try layout("polaroid")
        // The slot is 1460 × 1120 (about 1.30) with a 40 pt border and a 160 pt bottom band; the photo
        // inside is 1380 × 920, which is 3:2.
        #expect(KeptRegion.slotPhotoSize(layout: polaroid, shotNumber: 1) == CGSize(width: 1380, height: 920))
        #expect(KeptRegion.rect(layout: polaroid, shotNumber: 1, framing: .captureCard, viewSize: ipad) == nil)
        // Measured by the slot rect it would have been masked at the sides.
        #expect(KeptRegion.rect(slotAspect: 1460.0 / 1120.0, framing: .captureCard, viewSize: ipad) != nil)
    }

    @Test func stripPairsSharedShotIsTheSizeOfItsSlots() throws {
        let strip = try layout("stripPair")
        for shot in 1...3 { #expect(KeptRegion.slotPhotoSize(layout: strip, shotNumber: shot) == CGSize(width: 540, height: 500)) }
        // 540:500 is 1.08.
        try expect(KeptRegion.rect(layout: strip, shotNumber: 1, framing: .captureCard, viewSize: ipad), 146.6, 0, 900.7, 834)
    }

    @Test func aShotShownInSeveralSlotsUsesTheLargestOnes() throws {
        let small = LayoutSlot(rect: LayoutRect(x: 0.05, y: 0.05, width: 0.2, height: 0.2), shot: 0)
        let large = LayoutSlot(rect: LayoutRect(x: 0.4, y: 0.1, width: 0.5, height: 0.7), shot: 0)
        let other = LayoutSlot(rect: LayoutRect(x: 0.05, y: 0.4, width: 0.3, height: 0.3), shot: 1)
        // The largest by area wins whichever order they are in.
        for slots in [[small, large, other], [large, small, other], [other, large, small]] {
            let layout = Layout(id: "t", name: "t", slots: slots)
            #expect(KeptRegion.slotPhotoSize(layout: layout, shotNumber: 1) == CGSize(width: 900, height: 840))
            #expect(KeptRegion.slotPhotoSize(layout: layout, shotNumber: 2) == CGSize(width: 540, height: 360))
        }
    }

    @Test func mirroringDoesNotMoveACentredRect() throws {
        let plain = PreviewFraming(contentAspect: 16.0 / 9.0, shotAspect: 3.0 / 2.0, isMirrored: false)
        for size in [ipad, phone, phonePortrait, hd] {
            for aspect in [0.4, 0.8, 1.0, 2.0] as [CGFloat] {
                let mirrored = KeptRegion.rect(slotAspect: aspect, framing: .captureCard, viewSize: size)
                let unmirrored = KeptRegion.rect(slotAspect: aspect, framing: plain, viewSize: size)
                #expect(abs((mirrored?.minX ?? 0) - (unmirrored?.minX ?? 0)) < 0.001)
                #expect(abs((mirrored?.width ?? 0) - (unmirrored?.width ?? 0)) < 0.001)
                #expect(abs((mirrored?.minY ?? 0) - (unmirrored?.minY ?? 0)) < 0.001)
                #expect((mirrored == nil) == (unmirrored == nil))
            }
        }
    }

    // MARK: - The preview's own picture

    @Test func placingTheShotFillAndFitAreDifferent() throws {
        // Olive / Triptych's slots are 520 × 650 (4:5). If the kit's 16:9 frame showed the 3:2 image
        // cropped to 16:9 (`.fill`), the Shot would overflow the screen and the window would be wider.
        let olive = try layout("oliveTriptych")
        try expect(KeptRegion.rect(layout: olive, shotNumber: 2, framing: .captureCard, viewSize: ipad), 263.4, 0, 667.2, 834)
        var fill = PreviewFraming.captureCard
        fill.shotPlacement = .fill
        try expect(KeptRegion.rect(layout: olive, shotNumber: 2, framing: fill, viewSize: ipad), 201.6, 0, 790.7, 834)
    }

    @Test func theUSBLiveViewIsTheShotItself() throws {
        // The USB live view is 3:2 like the Shot, so a 3:2 slot masks nothing and a 4:5 slot is the
        // same fraction of the picture that it is of the Shot.
        #expect(KeptRegion.rect(slotAspect: 1.5, framing: .usbLiveView, viewSize: ipad) == nil)
        try expect(KeptRegion.rect(slotAspect: 0.8, framing: .usbLiveView, viewSize: ipad), 263.4, 0, 667.2, 834)
        // On a 3:2 view, the window is exactly the slot fraction.
        try expect(KeptRegion.rect(slotAspect: 0.8, framing: .usbLiveView, viewSize: CGSize(width: 1500, height: 1000)), 350, 0, 800, 1000)
    }

    @Test func theFrontCameraIs4by3EverywhereAndAFrozenShotFillsTheView() throws {
        // A 3:2 slot is wider than the front camera's 4:3 Shot, so it keeps a band across its middle.
        try expect(KeptRegion.rect(slotAspect: 1.5, framing: .frontCamera, viewSize: CGSize(width: 1024, height: 768)),
                   0, 42.7, 1024, 682.7)
        // A frozen Shot is its own picture, so a slot of its shape masks nothing and a 4:5 one is
        // 0.8 of its height wide.
        let frozen = PreviewFraming.frozenShot(aspect: 1.5)
        #expect(!frozen.isMirrored)
        #expect(KeptRegion.rect(slotAspect: 1.5, framing: frozen, viewSize: CGSize(width: 1500, height: 1000)) == nil)
        try expect(KeptRegion.rect(slotAspect: 0.8, framing: frozen, viewSize: CGSize(width: 1500, height: 1000)), 350, 0, 800, 1000)
    }

    // MARK: - iPhone

    @Test func anIPhoneInLandscapeShowsSideBandsForA3by2Slot() throws {
        // The 16:9 picture fills the 852 pt width (479 pt tall, 43 pt cropped top and bottom); the Shot
        // is pillarboxed inside it, so even a 3:2 slot has a window narrower than the screen.
        let hero = try layout("heroAndTwo")
        try expect(KeptRegion.rect(layout: hero, shotNumber: 1, framing: .captureCard, viewSize: phone), 66.5, 0, 719, 393)
        // And a portrait slot is narrower still, clipped top and bottom.
        let editorial = try layout("editorialPortrait")
        try expect(KeptRegion.rect(layout: editorial, shotNumber: 1, framing: .captureCard, viewSize: phone), 234.3, 0, 383.4, 393)
    }

    @Test func anIPhoneInPortraitMostlyShowsTheMiddleOfTheShot() throws {
        // In a 393 × 852 view the Shot (1278 pt wide) is far wider than the screen: a 4:5 slot keeps
        // everything the screen shows.
        #expect(KeptRegion.rect(layout: try layout("editorialPortrait"), shotNumber: 1, framing: .captureCard, viewSize: phonePortrait) == nil)
        // A narrow 2:5 slot keeps a tall middle band.
        try expect(KeptRegion.rect(slotAspect: 0.4, framing: .captureCard, viewSize: phonePortrait), 26.1, 0, 340.8, 852)
        // The front camera in the portrait view: its 4:3 Shot is 1136 pt wide, a 3:2 slot keeps a band.
        try expect(KeptRegion.rect(slotAspect: 1.5, framing: .frontCamera, viewSize: phonePortrait), 0, 47.3, 393, 757.3)
    }

    // MARK: - Nothing to show

    @Test func nothingToShowReturnsNil() throws {
        let single = try layout("single")
        #expect(KeptRegion.rect(layout: single, shotNumber: 2, framing: .captureCard, viewSize: ipad) == nil) // no such Shot
        #expect(KeptRegion.rect(layout: single, shotNumber: 0, framing: .captureCard, viewSize: ipad) == nil)
        #expect(KeptRegion.slotPhotoSize(layout: single, shotNumber: 2) == nil)
        #expect(KeptRegion.rect(slotAspect: 0.8, framing: .captureCard, viewSize: .zero) == nil)
        #expect(KeptRegion.rect(slotAspect: 0, framing: .captureCard, viewSize: ipad) == nil)
        #expect(KeptRegion.slotPhotoSize(layout: Layout(id: "e", name: "e"), shotNumber: 1) == nil)
    }

    @Test func everyBuiltInLayoutHasAWindowInsideTheView() throws {
        for layout in BuiltInLayouts.all {
            for shot in 1...layout.shotCount {
                for size in [ipad, phone, phonePortrait] {
                    guard let rect = KeptRegion.rect(layout: layout, shotNumber: shot, framing: .captureCard, viewSize: size) else { continue }
                    #expect(rect.minX >= 0 && rect.minY >= 0 && rect.maxX <= size.width + 0.001 && rect.maxY <= size.height + 0.001,
                            "\(layout.id) shot \(shot) on \(size): \(rect)")
                    #expect(abs(rect.midX - size.width / 2) < 0.01 && abs(rect.midY - size.height / 2) < 0.01)
                }
            }
        }
    }
}

// MARK: - Which screens have a mask, and what the previews report

struct FrameMaskRulesTests {
    @Test func onlyThePhotoCountdownAndShotMomentFrameAShot() {
        #expect(FrameMaskRules.shotNumber(on: .countdown(shot: 2, remaining: 3)) == 2)
        #expect(FrameMaskRules.shotNumber(on: .shotMoment(shot: 3)) == 3)
        // A GIF countdown frames no Shot, nor does anything else.
        #expect(FrameMaskRules.shotNumber(on: .gifCountdown(remaining: 3)) == nil)
        #expect(FrameMaskRules.shotNumber(on: .gifCapture(frame: 1, total: 5)) == nil)
        #expect(FrameMaskRules.shotNumber(on: .getReady(remaining: 3)) == nil)
        #expect(FrameMaskRules.shotNumber(on: .recording(elapsed: 3)) == nil)
        #expect(FrameMaskRules.shotNumber(on: .attract) == nil)
        #expect(FrameMaskRules.shotNumber(on: .review) == nil)
    }

    @MainActor @Test func theFakePreviewFramesLikeTheKit() {
        let preview = FakePreviewSource()
        #expect(preview.framing == .captureCard)
        preview.isCaptureCardConnected = false
        #expect(preview.framing == .usbLiveView)
        preview.isUSBLiveViewAvailable = false
        #expect(preview.framing == nil)
        preview.framingOverride = .frontCamera
        #expect(preview.framing == .frontCamera)
    }
}
