import SwiftUI
import Testing
@testable import PhotoboothPOC

@MainActor
struct GuestMetricsTests {
    private let iPadPro11 = CGSize(width: 1194, height: 834)
    private let iPadMini = CGSize(width: 1133, height: 744)
    /// iPhone 17e in landscape, with the Dynamic Island's inset on both long sides.
    private let iPhone = CGSize(width: 844, height: 390)
    private let iPhoneSafe = EdgeInsets(top: 0, leading: 47, bottom: 21, trailing: 47)

    @Test func boothWindowsKeepTodaysNumbers() {
        for size in [iPadPro11, iPadMini, CGSize(width: 1376, height: 1032)] {
            let m = GuestMetrics(size: size, safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0))
            #expect(!m.isCompact)
            #expect(m.scaled(570) == 570)
            #expect(m.type(96) == 96 && m.type(28) == 28)
            #expect(m.buttonHeight == 120 && m.buttonPadding == 44)
            #expect(m.insets.leading == 46 && m.insets.bottom == 46)
            #expect(m.pick(1, compact: 2) == 1)
        }
    }

    /// The hold cue sits beside the hold zone, never under the finger, and inside the safe area.
    @Test func operatorHoldCueStaysClearOfTheFingerAndOnScreen() {
        for m in [GuestMetrics(size: iPadPro11, safeArea: EdgeInsets()), GuestMetrics(size: iPhone, safeArea: iPhoneSafe)] {
            let c = OperatorHoldCue.center(light: m.statusLightCenter, metrics: m)
            let cue = CGRect(x: c.x - OperatorHoldCue.width / 2, y: c.y - OperatorHoldCue.height / 2,
                             width: OperatorHoldCue.width, height: OperatorHoldCue.height)
            #expect(!cue.intersects(m.operatorHoldZone))
            #expect(cue.minX >= m.safeArea.leading && cue.minY >= m.safeArea.top)
            #expect(cue.maxX <= m.size.width - m.safeArea.trailing && cue.maxY <= m.size.height - m.safeArea.bottom)
        }
    }

    @Test func smallerBoothWindowsShrinkToFit() {
        #expect(GuestMetrics.fit(iPadPro11) == 1)
        #expect(GuestMetrics.fit(CGSize(width: 1210, height: 834)) == 1)
        #expect(GuestMetrics.fit(CGSize(width: 1376, height: 1032)) == 1)
        #expect(abs(GuestMetrics.fit(iPadMini) - 744.0 / 834) < 0.0001)
        // Narrower than the booth: the width decides.
        #expect(abs(GuestMetrics.fit(CGSize(width: 1080, height: 810)) - 1080.0 / 1194) < 0.0001)
        #expect(GuestMetrics.fit(iPhone) == 1)
    }

    @Test func boothStatusLightIsWhereItAlwaysWas() {
        let m = GuestMetrics(size: iPadPro11, safeArea: EdgeInsets())
        #expect(m.statusLightCenter == CGPoint(x: 1194 - 33, y: 33))
        #expect(m.operatorHoldZone == OperatorEntryHold.zone(in: iPadPro11))
    }

    @Test func phoneLandscapeIsCompactAndScalesWithHeight() {
        let m = GuestMetrics(size: iPhone, safeArea: iPhoneSafe)
        #expect(m.isCompact)
        #expect(abs(m.scale - 390.0 / 834) < 0.0001)
        #expect(abs(m.scaled(834) - 390) < 0.001)
        #expect(m.pick(1, compact: 2) == 2)
        #expect(m.buttonHeight >= 64)
    }

    @Test func phoneTypeShrinksLessThanLengthsAndHasAFloor() {
        let m = GuestMetrics(size: iPhone, safeArea: iPhoneSafe)
        #expect(m.type(96) > m.scaled(96) * 0.8)
        #expect(m.type(96) < 96)
        #expect(m.type(28) >= GuestMetrics.minimumType)
        #expect(m.type(10) == GuestMetrics.minimumType)
        #expect(m.type(56) > m.type(36))
    }

    @Test func phoneContentClearsTheSafeArea() {
        let m = GuestMetrics(size: iPhone, safeArea: iPhoneSafe)
        #expect(m.insets.leading == 47 + 16 && m.insets.trailing == 47 + 16)
        #expect(abs(m.content.width - (844 - 2 * 63)) < 0.001)
        #expect(m.content.maxY <= 390 - 21)
    }

    @Test func phoneStatusLightAndHoldZoneShareOnePosition() {
        let m = GuestMetrics(size: iPhone, safeArea: iPhoneSafe)
        #expect(m.statusLightCenter == CGPoint(x: 844 - 64, y: 33))
        #expect(m.operatorHoldZone.midX == m.statusLightCenter.x && m.operatorHoldZone.midY == m.statusLightCenter.y)
        #expect(OperatorEntryHold.zone(in: iPhone, safeArea: iPhoneSafe) == m.operatorHoldZone)
    }

    @Test func sizedLookScalesTypeOnlyForCompactWindows() {
        let look = BoothLook.resolve(id: .weddingEditorial)
        #expect(look.metrics == .booth)
        let phone = look.sized(for: GuestMetrics(size: iPhone, safeArea: iPhoneSafe))
        #expect(phone.metrics.isCompact)
        #expect(look.sized(for: GuestMetrics(size: iPadPro11, safeArea: EdgeInsets())).metrics.type(56) == 56)
    }
}
