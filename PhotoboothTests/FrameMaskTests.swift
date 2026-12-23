import CoreGraphics
import Testing
@testable import PhotoboothPOC

struct FrameMaskTests {
    @Test func theMorphRunsFromOneRectToTheNext() {
        let from = CGRect(x: 100, y: 0, width: 200, height: 400)
        let to = CGRect(x: 0, y: 100, width: 400, height: 200)
        #expect(FrameMask.interpolate(from: from, to: to, progress: 0) == from)
        #expect(FrameMask.interpolate(from: from, to: to, progress: 1) == to)
        #expect(FrameMask.interpolate(from: from, to: to, progress: 0.5) == CGRect(x: 50, y: 50, width: 300, height: 300))
    }
}
