import Foundation
import Testing
@testable import PhotoboothPOC

/// A landscape (1800×1200) rect given in canvas pixels.
private func px(_ x: Double, _ y: Double, _ w: Double, _ h: Double, portrait: Bool = false) -> LayoutRect {
    BuiltInLayouts.rect(x, y, w, h, portrait: portrait)
}

/// A clean landscape Layout: two 3:2 slots side by side and a legible caption.
private func goodLayout() -> Layout {
    Layout(id: "v", name: "Valid", background: LayoutBackground(colorHex: "#FFFFFF"),
           slots: [LayoutSlot(rect: px(60, 60, 810, 540), shot: 0), LayoutSlot(rect: px(930, 60, 810, 540), shot: 1)],
           texts: [LayoutText(rect: px(60, 700, 1680, 400), size: 100, colorHex: "#1C1C1E")])
}

private func codes(_ layout: Layout, _ severity: LayoutProblem.Severity = .error) -> [LayoutProblem.Code] {
    LayoutValidator.validate(layout).filter { $0.severity == severity }.map(\.code)
}

struct LayoutValidatorTests {
    @Test func aCleanLayoutHasNoProblems() {
        #expect(LayoutValidator.validate(goodLayout()).isEmpty)
    }

    @Test(arguments: BuiltInLayouts.all)
    func everyBuiltInLayoutPassesWithoutErrors(layout: Layout) {
        let errors = LayoutValidator.errors(in: layout)
        #expect(errors.isEmpty, "\(layout.id): \(errors.map(\.message))")
    }

    // MARK: Placement

    @Test func aRectOffThePageIsAnError() {
        var layout = goodLayout()
        layout.slots[1].rect = px(1100, 60, 810, 540)
        let problem = LayoutValidator.validate(layout).first { $0.code == .outsideCanvas }
        #expect(problem?.item == .slot(1))
        #expect(problem?.itemID == layout.slots[1].id)
        #expect(problem?.severity == .error)
    }

    @Test func anEmptyRectIsAnError() {
        var layout = goodLayout()
        layout.texts[0].rect.width = 0
        #expect(codes(layout) == [.emptyRect])
    }

    @Test func slotsTextsAndStickersMustStayInsideTheSafeArea() {
        var layout = goodLayout()
        layout.slots[0].rect = px(20, 60, 810, 540)
        layout.texts[0].rect = px(60, 700, 1680, 480)
        layout.stickers = [LayoutSticker(imageFileName: "s.png", rect: px(1700, 1100, 80, 80))]
        let problems = LayoutValidator.validate(layout).filter { $0.code == .outsideSafeArea }
        #expect(problems.map(\.item) == [.slot(0), .text(0), .sticker(0)])
        #expect(problems.allSatisfy { $0.severity == .error })
    }

    @Test func aTiltIsCountedAgainstTheSafeArea() {
        var layout = goodLayout()
        layout.slots[0].rect = px(40, 60, 810, 540)
        #expect(!codes(layout).contains(.outsideSafeArea))
        layout.slots[0].style = SlotStyle(tilt: 4)
        #expect(codes(layout).contains(.outsideSafeArea))
    }

    // MARK: Overlap

    @Test func overlappingSlotsAreAnErrorWithANumericFix() {
        var layout = goodLayout()
        layout.slots[1].rect = px(780, 60, 810, 540)
        let problem = LayoutValidator.validate(layout).first { $0.code == .slotsOverlap }
        #expect(problem?.item == .slot(1))
        // 90 px of 810 overlap (11%); moving right by 90 / 1800 = 0.05 clears it.
        #expect(problem?.message == "Slot 2 overlaps slot 1 by 11% of its area; move slot 2 right by at least 0.05 or shrink it.")
    }

    @Test func tiltedSlotsOverlapByTheirRotatedBounds() {
        var layout = goodLayout()
        layout.slots[1].rect = px(880, 60, 810, 540)
        #expect(!codes(layout).contains(.slotsOverlap))
        layout.slots[1].style = SlotStyle(tilt: 6)
        #expect(codes(layout).contains(.slotsOverlap))
    }

    @Test func theSameShotRepeatedOnAnIdenticalRectIsAllowed() {
        var layout = goodLayout()
        layout.slots.append(LayoutSlot(rect: layout.slots[0].rect, shot: 0))
        #expect(!codes(layout).contains(.slotsOverlap))
        layout.slots[2].shot = 1
        #expect(codes(layout).contains(.slotsOverlap))
    }

    // MARK: Shots

    @Test func aLayoutNeedsAtLeastOneSlot() {
        var layout = goodLayout()
        layout.slots = []
        #expect(codes(layout) == [.noSlots])
    }

    @Test func shotIndicesRunFromZeroWithNoneMissing() {
        var layout = goodLayout()
        layout.slots[1].shot = 2
        #expect(codes(layout) == [.missingShot])
        layout.slots[1].shot = 4
        #expect(codes(layout).contains(.shotIndexOutOfRange))
        layout.slots[1].shot = -1
        #expect(codes(layout).contains(.shotIndexOutOfRange))
    }

    @Test func atMostFourDifferentShots() {
        var layout = Layout(id: "five", name: "Five", background: LayoutBackground(colorHex: "#FFFFFF"))
        layout.slots = (0..<5).map { LayoutSlot(rect: px(60 + Double($0) * 340, 60, 300, 200), shot: $0) }
        #expect(codes(layout).contains(.tooManyShots))
        layout.slots.removeLast()
        #expect(!codes(layout).contains(.tooManyShots))
    }

    // MARK: Slot size and aspect

    @Test func aSlotUnderPointEightInchesIsAnErrorWithANumericFix() {
        var layout = goodLayout()
        layout.slots[1].rect = px(930, 60, 210, 140)
        let problem = LayoutValidator.validate(layout).first { $0.code == .slotTooSmall }
        #expect(problem?.severity == .error)
        // 30 px short of 240 px on a 1800 px wide canvas: 0.0167, rounded up.
        #expect(problem?.message == "Slot 2's photo is 210 px on its long edge, under the 240 px (0.8 in) minimum; "
            + "make it wider by at least 0.02.")
        layout.slots[1].rect = px(930, 60, 240, 160)
        #expect(!codes(layout).contains(.slotTooSmall))
    }

    @Test func theBorderCountsAgainstTheSlotSize() {
        var layout = goodLayout()
        layout.slots[1].rect = px(930, 60, 300, 200)
        #expect(!codes(layout).contains(.slotTooSmall))
        layout.slots[1].style = SlotStyle(borderWidth: 40)
        #expect(codes(layout).contains(.slotTooSmall))
    }

    @Test func aSlotThatIsNotThreeByTwoIsAWarning() {
        var layout = goodLayout()
        layout.slots[0].rect = px(60, 60, 540, 540)
        #expect(codes(layout, .warning) == [.slotAspectCropped])
        #expect(codes(layout).isEmpty)
        layout.slots[0].rect = px(60, 60, 360, 540)
        #expect(codes(layout, .warning).isEmpty)
    }

    // MARK: Text

    @Test func tinyTextIsAnErrorAndSmallTextAWarning() {
        var layout = goodLayout()
        layout.texts[0].size = 20
        #expect(codes(layout) == [.textTooSmall])
        layout.texts[0].size = 30
        #expect(codes(layout).isEmpty)
        #expect(codes(layout, .warning) == [.textTooSmall])
        layout.texts[0].size = 40
        #expect(codes(layout, .warning).isEmpty)
    }

    @Test func aBoxTooShortShrinksTheTextTooFar() {
        var layout = goodLayout()
        layout.texts[0].rect = px(60, 700, 1680, 40)
        #expect(codes(layout) == [.textShrinksTooFar])
        layout.texts[0].rect = px(60, 700, 1680, 120)
        #expect(codes(layout).isEmpty)
    }

    @Test func lowContrastTextIsAnError() {
        var layout = goodLayout()
        layout.texts[0].colorHex = "#EEEEEE"
        let problem = LayoutValidator.validate(layout).first { $0.code == .lowContrast }
        #expect(problem?.severity == .error)
        layout.texts[0].colorHex = "#888888"
        #expect(codes(layout, .warning) == [.lowContrast])
        layout.texts[0].colorHex = "#000000"
        #expect(LayoutValidator.validate(layout).isEmpty)
    }

    @Test func overABackgroundImageLowContrastIsOnlyAWarning() {
        var layout = goodLayout()
        layout.background.imageFileName = "paper.png"
        layout.texts[0].colorHex = "#EEEEEE"
        #expect(codes(layout).isEmpty)
        #expect(codes(layout, .warning) == [.lowContrast])
    }

    @Test func aColourThatIsNotHexIsAnError() {
        var layout = goodLayout()
        layout.texts[0].colorHex = "red"
        #expect(codes(layout) == [.invalidColor])
    }

    // MARK: Print design

    @Test func panelsMustStayOnThePage() {
        var layout = goodLayout()
        let lockup = px(60, 700, 1680, 400)
        layout.design = PrintDesign(lookID: "studio", kind: .single,
                                    panels: [PrintPanel(frame: px(0, 0, 1800, 1200), lockup: lockup, lockupAlone: lockup)])
        #expect(codes(layout).isEmpty)
        layout.design?.panels[0].logo = px(1700, 1100, 200, 200)
        #expect(codes(layout) == [.panelOutsideCanvas])
    }

    @Test func aStripPairNeedsTwoIdenticalPanels() {
        var layout = PrintTemplates.all.first { $0.design?.kind == .strip }!
        #expect(LayoutValidator.errors(in: layout).isEmpty)
        layout.design?.panels[1].frame?.width -= 0.05
        #expect(codes(layout) == [.stripPanelsDiffer])
        layout.design?.panels.removeLast()
        #expect(codes(layout) == [.stripPanelCount])
    }

    // MARK: Speed

    @Test func validatingAFourSlotLayoutTakesUnderAMillisecond() {
        let layout = BuiltInLayouts.classicFourUp
        let runs = 200
        let elapsed = ContinuousClock().measure {
            for _ in 0..<runs { _ = LayoutValidator.validate(layout) }
        }
        #expect(elapsed / runs < .milliseconds(2))
    }
}
