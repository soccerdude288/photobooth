import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct OperatorNavigationTests {
    @Test func thePINOpensOnTheLanding() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.requestOperatorMode()
        #expect(router.submitPIN(h.store.operatorPIN))
        #expect(router.mode == .operatorMode)
        // Nil: Status on a regular-width split view, the section list on a collapsed one.
        #expect(router.operatorSection == nil)
    }

    @Test func anExplicitSectionOpensAndExitResetsToTheLanding() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode(.gallery)
        #expect(router.mode == .operatorMode)
        #expect(router.operatorSection == .gallery)
        router.operatorSection = nil
        #expect(router.operatorSection == nil)
        router.operatorSection = .events
        router.exitOperatorMode()
        #expect(router.mode == .guest)
        #expect(router.operatorSection == nil)
        router.requestOperatorMode()
        router.submitPIN(h.store.operatorPIN)
        #expect(router.operatorSection == nil)
    }

    @Test func navigationCountsAsActivity() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.requestOperatorMode()
        router.submitPIN(h.store.operatorPIN)
        await h.clock.advance(by: .seconds(100))
        // What OperatorModeView does on a section tap or Back.
        router.operatorSection = .events
        router.noteActivity()
        await h.clock.advance(by: .seconds(100))
        #expect(router.mode == .operatorMode)
        router.operatorSection = nil
        router.noteActivity()
        await h.clock.advance(by: .seconds(119))
        #expect(router.mode == .operatorMode)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
    }

    @Test func aHoldOutlastsTheTimeoutWhileNavigating() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode(.gallery)
        router.beginIdleHold()
        router.operatorSection = nil
        router.noteActivity()
        await h.clock.advance(by: .seconds(300))
        #expect(router.mode == .operatorMode)
        router.endIdleHold()
        await h.clock.advance(by: .seconds(120))
        #expect(router.mode == .guest)
    }

    @Test func operatorModeWarnsAt1m50AndClosesAt2m() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode()
        await h.clock.advance(by: .seconds(109))
        #expect(router.idleWarningSecondsLeft == nil)
        await h.clock.advance(by: .seconds(1))
        #expect(router.idleWarningSecondsLeft == 10)
        await h.clock.advance(by: .seconds(4))
        #expect(router.idleWarningSecondsLeft == 6)
        await h.clock.advance(by: .seconds(5))
        #expect(router.mode == .operatorMode)
        #expect(router.idleWarningSecondsLeft == 1)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
        #expect(router.idleWarningSecondsLeft == nil)
    }

    @Test func stayDismissesTheWarningAndRestartsTheTimer() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode()
        await h.clock.advance(by: .seconds(115))
        #expect(router.idleWarningSecondsLeft == 5)
        router.noteActivity()  // Stay, or any touch
        #expect(router.idleWarningSecondsLeft == nil)
        await h.clock.advance(by: .seconds(109))
        #expect(router.mode == .operatorMode)
        #expect(router.idleWarningSecondsLeft == nil)
        await h.clock.advance(by: .seconds(11))
        #expect(router.mode == .guest)
    }

    @Test func aHoldDuringTheWarningClearsIt() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode()
        await h.clock.advance(by: .seconds(112))
        router.beginIdleHold()
        #expect(router.idleWarningSecondsLeft == nil)
        await h.clock.advance(by: .seconds(60))
        #expect(router.mode == .operatorMode)
    }

    @Test func thePINPadStillCancelsAfter20sWithoutAWarning() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.requestOperatorMode()
        await h.clock.advance(by: .seconds(19))
        #expect(router.mode == .operatorPin)
        #expect(router.idleWarningSecondsLeft == nil)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
    }

    @Test func aReplayedGuideGetsTheLongTimeoutAndWarning() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode()
        router.startOnboarding()
        await h.clock.advance(by: .seconds(110))
        #expect(router.idleWarningSecondsLeft == 10)
        await h.clock.advance(by: .seconds(10))
        #expect(router.mode == .guest)
    }

    @Test func firstLaunchSetupNeverTimesOut() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.startOnboarding()
        router.noteActivity()
        await h.clock.advance(by: .seconds(600))
        #expect(router.mode == .onboarding)
        #expect(router.idleWarningSecondsLeft == nil)
    }
}
