import SwiftUI
import Testing
@testable import PhotoboothPOC

/// Upright guest screens: sizes, the Status Light's place, and the camera's shape.
@MainActor
struct PortraitStageTests {
    private static let phone = GuestMetrics(size: CGSize(width: 402, height: 874), safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0))
    private static let smallPhone = GuestMetrics(size: CGSize(width: 375, height: 667), safeArea: EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0))
    private static let iPad = GuestMetrics(size: CGSize(width: 834, height: 1194), safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
    private static let bigIPad = GuestMetrics(size: CGSize(width: 1032, height: 1376), safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
    private static let all = [phone, smallPhone, iPad, bigIPad]

    @Test func uprightWindowsArePortraitAndNeverShort() {
        for m in Self.all { #expect(m.isPortrait && !m.isShort) }
        #expect(Self.phone.isCompact && !Self.iPad.isCompact)
        let landscape = GuestMetrics(size: CGSize(width: 874, height: 402), safeArea: EdgeInsets())
        #expect(!landscape.isPortrait && landscape.isShort)
        #expect(!GuestMetrics.booth.isPortrait && !GuestMetrics.booth.isShort)
    }

    @Test func anUprightMiniShrinksTheBoothToFit() {
        #expect(GuestMetrics.fit(CGSize(width: 834, height: 1194)) == 1)
        #expect(abs(GuestMetrics.fit(CGSize(width: 744, height: 1133)) - 744.0 / 834) < 0.0001)
    }

    @Test func thePictureIsWholeAndTheDeckHasRoom() {
        for m in Self.all {
            for aspect in [1.5, 4.0 / 3, 0.75] as [CGFloat] {
                let layout = PortraitStageLayout(metrics: m, aspect: aspect)
                #expect(abs(layout.picture.width / layout.picture.height - aspect) < 0.001)
                #expect(layout.picture.width <= m.content.width + 0.5)
                #expect(layout.picture.height > 100)
                // A countdown ring and a row of buttons.
                #expect(layout.deckHeight(in: m) >= m.pick(380, compact: 230))
                let used = layout.bar + 2 * layout.gap + layout.picture.height + layout.deckHeight(in: m)
                #expect(abs(used - m.content.height) < 0.5)
            }
        }
    }

    @Test func aLandscapeMainCameraFillsTheWidth() {
        for m in Self.all {
            #expect(abs(PortraitStageLayout(metrics: m, aspect: 1.5).picture.width - m.content.width) < 0.5)
        }
    }

    @Test func theStatusLightStaysClearOfContentAndIsland() {
        // Beside the Dynamic Island (125 pt wide, centred), above the content.
        let m = Self.phone
        #expect(m.statusLightCenter.y + StatusLightView.diameter / 2 + StatusLightView.halo <= m.content.minY)
        #expect(m.statusLightCenter.x - 14 > m.size.width / 2 + 63)
        for m in Self.all {
            #expect(m.operatorHoldZone.midX == m.statusLightCenter.x && m.operatorHoldZone.midY == m.statusLightCenter.y)
            let c = OperatorHoldCue.center(light: m.statusLightCenter, metrics: m)
            let cue = CGRect(x: c.x - OperatorHoldCue.width / 2, y: c.y - OperatorHoldCue.height / 2,
                             width: OperatorHoldCue.width, height: OperatorHoldCue.height)
            #expect(!cue.intersects(m.operatorHoldZone))
            #expect(cue.minX >= 0 && cue.maxX <= m.size.width && cue.minY >= m.safeArea.top)
        }
    }

    @Test func onlyTheFrontCameraTurnsWithTheBooth() {
        #expect(PreviewFraming.frontCamera.turned(portrait: true).shotAspect == 3.0 / 4)
        #expect(PreviewFraming.frontCamera.turned(portrait: true).contentAspect == 3.0 / 4)
        #expect(PreviewFraming.frontCamera.turned(portrait: false) == .frontCamera)
        #expect(PreviewFraming.captureCard.turned(portrait: true) == .captureCard)
        #expect(PreviewFraming.usbLiveView.turned(portrait: true) == .usbLiveView)
        // Turning twice is turning once.
        let once = PreviewFraming.frontCamera.turned(portrait: true)
        #expect(once.turned(portrait: true) == once)
    }

    /// The frame mask still marks what the Composite keeps: a landscape slot of an upright Shot is a band.
    @Test func anUprightShotInALandscapeSlotKeepsABand() throws {
        let framing = PreviewFraming.frontCamera.turned(portrait: true)
        let kept = try #require(KeptRegion.rect(slotAspect: 1.5, framing: framing, viewSize: CGSize(width: 300, height: 400)))
        #expect(abs(kept.width - 300) < 0.5 && abs(kept.height - 200) < 0.5)
        #expect(abs(kept.midY - 200) < 0.5)
    }

    @Test func startTilesNeverLeaveALoneTile() {
        let presets: [SessionPreset] = [.single, .nonstop, .stopMotion, .boomerang, .message, .strip]
        #expect((0...6).map { AttractScreen.tileRows(Array(presets.prefix($0))).map(\.count) } == [[], [1], [2], [3], [2, 2], [3, 2], [3, 3]])
        for count in 0...6 { #expect(AttractScreen.tileRows(Array(presets.prefix(count))).flatMap { $0 } == Array(presets.prefix(count))) }
    }
}
