import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// The DNP DS40 behind a CUPS queue: the profile, which sheets are strips, and what the booth sends.
struct PrinterProfileTests {
    @Test func theBoothsPrinterIsTheDS40WithA400SheetRoll() {
        #expect(PrinterProfile.current == .dnpDS40)
        #expect(PrinterProfile.current.mediaCapacity == 400)
        #expect(IPPPhotoPrinter.defaultCapacity == 400)
        #expect(PrintQueue.secondsPerSheet == 13)
    }

    /// A booth that never changed the RX1HS's 700-sheet default takes the DS40's 400; any roll size the
    /// Operator chose stays.
    @Test func theRX1HSDefaultRollSizeGivesWayToTheDS40s() {
        #expect(PrinterProfile.savedCapacity(nil) == 400)
        #expect(PrinterProfile.savedCapacity(700) == 400)
        #expect(PrinterProfile.savedCapacity(400) == 400)
        #expect(PrinterProfile.savedCapacity(230) == 230)
        #expect(PrinterProfile.savedCapacity(800) == 800)
    }

    @Test func lowMediaWarnsEarlyEnoughButNotAFifthOfARoll() {
        let profile = PrinterProfile.current
        #expect(profile.isLow(remaining: 35, capacity: 400))
        #expect(!profile.isLow(remaining: 36, capacity: 400))
        #expect(profile.isLow(remaining: 35, capacity: 700))
        #expect(!profile.isLow(remaining: 36, capacity: 700))
        // The old 18-sheet cassette behaves as before: 3 or fewer.
        #expect(profile.isLow(remaining: 3, capacity: 18))
        #expect(!profile.isLow(remaining: 4, capacity: 18))
        #expect(profile.isLow(remaining: 20, capacity: 100))
        #expect(!profile.isLow(remaining: 21, capacity: 100))
        #expect(profile.isLow(remaining: 3, capacity: 5))
    }
}

struct PrintSheetKindTests {
    private func composite(_ layoutID: String) -> Composite {
        Composite(layoutID: layoutID, layoutName: layoutID, fileURL: URL(fileURLWithPath: "/tmp/none.jpg"))
    }

    @Test func onlyThePhotoStripPairIsCut() {
        #expect(PrintSheetKind(composite("stripPair")) == .strips)
        for id in ["single", "heroAndTwo", "stripOfThree", "classicFourUp", "polaroid", "bigPlusThree", "twoUp", "somebody's own"] {
            #expect(PrintSheetKind(composite(id)) == .photo, "\(id)")
        }
    }
}
