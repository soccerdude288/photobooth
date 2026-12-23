import Testing
import UIKit
@testable import PhotoboothPOC

@MainActor
struct OrientationPolicyTests {
    private let phone: CGFloat = 390, mini: CGFloat = 744, iPad: CGFloat = 834
    private let iPadPortrait: UIInterfaceOrientationMask = [.portrait, .portraitUpsideDown]

    @Test func operatorModeIsAlwaysUprightOnAPhone() {
        for booth in BoothOrientation.allCases {
            #expect(OrientationPolicy.mask(operatorMode: true, screenShortSide: phone, booth: booth) == .portrait)
        }
    }

    @Test func operatorModeFacesTheBoothsWayOnAnIPad() {
        #expect(OrientationPolicy.mask(operatorMode: true, screenShortSide: mini, booth: .landscape) == .landscape)
        #expect(OrientationPolicy.mask(operatorMode: true, screenShortSide: iPad, booth: .portrait) == iPadPortrait)
        #expect(OrientationPolicy.mask(operatorMode: true, screenShortSide: iPad, booth: .automatic) == .all)
    }

    @Test func guestScreensFaceTheWayTheBoothStands() {
        #expect(OrientationPolicy.mask(operatorMode: false, screenShortSide: phone, booth: .portrait) == .portrait)
        #expect(OrientationPolicy.mask(operatorMode: false, screenShortSide: phone, booth: .landscape) == .landscape)
        // An iPad stand may need the port at the top; a Face ID phone has no upside down.
        #expect(OrientationPolicy.mask(operatorMode: false, screenShortSide: iPad, booth: .portrait) == iPadPortrait)
        #expect(OrientationPolicy.mask(operatorMode: false, screenShortSide: iPad, booth: .landscape) == .landscape)
    }

    @Test func anAutomaticBoothTurnsOnlyBetweenSessions() {
        func mask(_ inSession: Bool, _ current: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
            OrientationPolicy.mask(operatorMode: false, screenShortSide: phone, booth: .automatic, inSession: inSession, current: current)
        }
        #expect(mask(false, .portrait) == .allButUpsideDown)
        #expect(mask(true, .portrait) == .portrait)
        #expect(mask(true, .landscapeLeft) == .landscape)
        // A fixed booth is the same during a Session.
        #expect(OrientationPolicy.mask(operatorMode: false, screenShortSide: phone, booth: .portrait, inSession: true, current: .landscapeLeft) == .portrait)
    }

    @Test func anUnsetBoothIsUprightOnAPhoneAndLandscapeOnAnIPad() {
        #expect(BoothOrientation.resolve(stored: nil, screenShortSide: phone) == .portrait)
        #expect(BoothOrientation.resolve(stored: nil, screenShortSide: mini) == .landscape)
        #expect(BoothOrientation.resolve(stored: "", screenShortSide: iPad) == .landscape)
        // A value from a newer build counts as unset; a choice wins on either device.
        #expect(BoothOrientation.resolve(stored: "sideways", screenShortSide: phone) == .portrait)
        #expect(BoothOrientation.resolve(stored: "portrait", screenShortSide: iPad) == .portrait)
        #expect(BoothOrientation.resolve(stored: "automatic", screenShortSide: phone) == .automatic)
    }

    /// iPadOS 27 honours only the lock: it holds a fixed or mid-Session booth that faces the right way,
    /// and never holds one facing the wrong way, or an automatic booth between Sessions.
    @Test func theLockHoldsOnlyAScreenAlreadyFacingTheRightWay() {
        #expect(OrientationPolicy.locks(.landscape, current: .landscapeRight))
        #expect(OrientationPolicy.locks(iPadPortrait, current: .portraitUpsideDown))
        #expect(OrientationPolicy.locks(.portrait, current: .portrait))
        #expect(!OrientationPolicy.locks(.landscape, current: .portrait))
        #expect(!OrientationPolicy.locks(.allButUpsideDown, current: .portrait))
        #expect(!OrientationPolicy.locks(.all, current: .landscapeLeft))
        #expect(!OrientationPolicy.locks(.portrait, current: .unknown))
    }
}
