import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
struct OnboardingTests {
    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OnboardingTests-\(UUID().uuidString)")
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "OnboardingTests-\(UUID().uuidString)")!
    }

    // MARK: Who sees it

    @Test func aFreshInstallNeedsSetup() {
        let store = EventStore(rootURL: makeRoot(), defaults: makeDefaults())
        #expect(store.isFreshInstall)
        #expect(!store.onboardingCompleted)
    }

    @Test func quittingHalfwayResumesSetupNextLaunch() {
        let root = makeRoot(), defaults = makeDefaults()
        _ = EventStore(rootURL: root, defaults: defaults)
        let relaunched = EventStore(rootURL: root, defaults: defaults)
        #expect(!relaunched.isFreshInstall)
        #expect(!relaunched.onboardingCompleted)
    }

    @Test func aBoothSetUpBeforeOnboardingExistedSkipsIt() {
        let root = makeRoot(), defaults = makeDefaults()
        _ = EventStore(rootURL: root, defaults: defaults)
        // What an earlier build left behind: an Event on disk and no onboarding key.
        defaults.removeObject(forKey: EventStore.onboardingDefaultsKey)
        let upgraded = EventStore(rootURL: root, defaults: defaults)
        #expect(upgraded.onboardingCompleted)
    }

    @Test func finishingIsRemembered() {
        let root = makeRoot(), defaults = makeDefaults()
        let store = EventStore(rootURL: root, defaults: defaults)
        store.onboardingCompleted = true
        store.operatorHoldHintPending = true
        let relaunched = EventStore(rootURL: root, defaults: defaults)
        #expect(relaunched.onboardingCompleted)
        #expect(relaunched.operatorHoldHintPending)
    }

    @Test func unitTestsAndPreviewsNeverShowIt() {
        // This process hosts the unit tests, so setup never covers the screen under test.
        #expect(!KioskLaunch.showsOnboarding(completed: false))
        #expect(!KioskLaunch.showsOnboarding(completed: true))
    }

    // MARK: Router

    @Test func finishingOpensTheBoothAndQueuesTheHint() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.startOnboarding()
        #expect(router.mode == .onboarding)
        router.finishOnboarding()
        #expect(router.mode == .guest)
        #expect(h.store.onboardingCompleted)
        #expect(h.store.operatorHoldHintPending)
    }

    @Test func setupHasNoIdleTimeout() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.startOnboarding()
        router.noteActivity()
        await h.clock.advance(by: .seconds(120))
        #expect(router.mode == .onboarding)
    }

    @Test func theStatusLightCantOpenThePINPadDuringSetup() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.startOnboarding()
        router.requestOperatorMode()
        #expect(router.mode == .onboarding)
    }

    @Test func aReplayedGuideKeepsOperatorModesTimeout() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode(.events)
        router.startOnboarding()
        #expect(router.isReplayingOnboarding)
        #expect(router.operatorSection == nil)
        await h.clock.advance(by: .seconds(100))
        router.noteActivity()
        await h.clock.advance(by: .seconds(119))
        #expect(router.mode == .onboarding)
        await h.clock.advance(by: .seconds(1))
        #expect(router.mode == .guest)
        #expect(!router.isReplayingOnboarding)
    }

    @Test func aKeyboardHoldsAReplayedGuideOpen() async {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.openOperatorMode()
        router.startOnboarding()
        router.beginIdleHold()
        await h.clock.advance(by: .seconds(300))
        #expect(router.mode == .onboarding)
        router.endIdleHold()
        await h.clock.advance(by: .seconds(120))
        #expect(router.mode == .guest)
    }

    @Test func holdingTheLightRetiresTheHint() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        router.startOnboarding()
        router.finishOnboarding()
        router.requestOperatorMode()
        #expect(router.mode == .operatorPin)
        #expect(!h.store.operatorHoldHintPending)
    }

    @Test func onlyOperatorFacingModesTurnUprightOnAPhone() {
        #expect(KioskRouter.Mode.onboarding.isOperatorFacing)
        #expect(KioskRouter.Mode.operatorMode.isOperatorFacing)
        #expect(!KioskRouter.Mode.guest.isOperatorFacing)
        #expect(!KioskRouter.Mode.operatorPin.isOperatorFacing)
    }

    // MARK: PIN and Sessions

    @Test func aNewPINMustBeFourMatchingDigits() {
        #expect(OnboardingPIN().canContinue)
        #expect(!OnboardingPIN(entry: "12", confirmation: "").canContinue)
        #expect(!OnboardingPIN(entry: "2468", confirmation: "2469").canContinue)
        #expect(OnboardingPIN(entry: "2468", confirmation: "2468").canContinue)
        #expect(OnboardingPIN.sanitized("9a8 7-65") == "9876")
    }

    @Test func savingAPINChangesWhatThePadAccepts() {
        let h = FlowHarness()
        let router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
        OnboardingPIN(entry: "2468", confirmation: "2468").save(to: h.store)
        OnboardingPIN().save(to: h.store)
        router.requestOperatorMode()
        #expect(!router.submitPIN(EventStore.defaultPIN))
        #expect(router.submitPIN("2468"))
    }

    @Test func choosingTheStartButtonDropsItFromTheExtras() {
        let store = EventStore(rootURL: makeRoot(), defaults: makeDefaults())
        store.setPrimarySession(.collage)
        store.setExtraSession(.single, enabled: true)
        store.setExtraSession(.message, enabled: true)
        store.setPrimarySession(.single)
        #expect(store.event.primarySession == .single)
        #expect(!store.event.extraSessions.contains(.single))
        #expect(store.event.extraSessions.contains(.message))
        store.setExtraSession(.message, enabled: false)
        #expect(!store.event.extraSessions.contains(.message))
    }
}
