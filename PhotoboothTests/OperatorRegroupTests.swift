import Foundation
import Testing
@testable import PhotoboothPOC

/// The regrouped Operator Mode: its groups, what each Event page hides, the device
/// rows' levels and the venue checklist.
@MainActor
struct OperatorRegroupTests {
    // MARK: Groups

    @Test func everyPageIsInExactlyOneGroupOrIsTheEventCard() {
        let grouped = OperatorGroup.allCases.flatMap(\.sections)
        #expect(Set(grouped).count == grouped.count)
        #expect(Set(grouped).union([.events]) == Set(OperatorSection.allCases))
        #expect(!grouped.contains(.events))
    }

    // MARK: Hidden settings

    @Test func settingsShowWithThePresetsThatUseThem() {
        let none = EventSettingsVisibility(offered: [.boomerang])
        #expect(!none.stripLayout && !none.singleLayout && !none.layoutCycle && !none.nonstop && !none.message)
        #expect(EventSettingsVisibility(offered: [.strip]).stripLayout)
        #expect(EventSettingsVisibility(offered: [.single]).singleLayout)
        #expect(EventSettingsVisibility(offered: [.collage]).layoutCycle)
        #expect(EventSettingsVisibility(offered: [.message]).message)
        let nonstop = EventSettingsVisibility(offered: [.nonstop])
        #expect(nonstop.nonstop && nonstop.singleLayout, "Nonstop takes Singles")
    }

    @Test func hidingASettingKeepsItsValue() {
        let store = FlowHarness().store
        store.setPrimarySession(.collage)
        store.setExtraSession(.message, enabled: true)
        store.event.customGuestbookPrompt = "Say hi"
        store.event.singleLayoutID = BuiltInLayouts.polaroid.id
        store.setExtraSession(.message, enabled: false)
        #expect(!store.event.settingsVisibility.message)
        #expect(store.event.customGuestbookPrompt == "Say hi")
        #expect(store.event.singleLayoutID == BuiltInLayouts.polaroid.id)
    }

    @Test func aLayoutFromTheBuilderTakesTheRoleItsPhotosSuit() {
        let store = FlowHarness().store
        for layout in store.layouts.all {
            let role = LayoutRole(for: layout)
            #expect(LayoutRole.allCases.filter { $0.includes(layout) } == [role], "\(layout.name) is in more than one picker")
            store.use(layout, for: role)
            #expect(store.layout(for: role).id == layout.id)
        }
    }

    // MARK: Device rows

    @Test func everyReasonNamesADeviceAndTheListIsUnchanged() {
        let health = DeviceHealth(camera: .gone, cameraBatteryPercent: 5, captureCardConnected: false,
                                  printerStatus: .offline, printQueueFailing: true, storageError: "Disk full",
                                  deviceBatteryLevel: 0.1)
        let attributed = StatusRules.attributed(for: health, offersMessage: true)
        #expect(attributed.map(\.reason) == StatusRules.reasons(for: health, offersMessage: true))
        #expect(StatusRules.level(of: .mainCamera, in: attributed) == .red)
        #expect(StatusRules.level(of: .captureCard, in: attributed) == .yellow)
        #expect(StatusRules.level(of: .printer, in: attributed) == .red)
        #expect(StatusRules.level(of: .thisDevice, in: attributed) == .red)
        #expect(StatusRules.level(of: .printQueue, in: attributed) == .red)
    }

    @Test func aPrinterFaultIsGreenWhileTheEventDoesNotPrint() {
        let health = DeviceHealth(printerStatus: .offline)
        #expect(StatusRules.level(of: .printer, in: StatusRules.attributed(for: health, printingEnabled: false)) == .green)
        #expect(DeviceSummary.printer(health, printing: false).contains("doesn't print"))
        #expect(DeviceSummary.printer(health, printing: true) == PrinterStatus.offline.displayName)
    }

    // MARK: Venue checklist

    private func input(_ change: (inout VenueChecklist.Input) -> Void = { _ in }) -> VenueChecklist.Input {
        var input = VenueChecklist.Input(
            health: DeviceHealth(cameraSavesToCard: true, cameraSingleShotDrive: true), printingEnabled: true,
            keepsOriginalShots: true, offersMessage: false, printerConfigured: true, printerProblem: nil, guidedAccess: true,
            usesDefaultPIN: false, lastTestSession: Date(), remotesConnected: 1,
            ticked: [.hdmiInfoOff, .afPriority, .paperLoaded])
        change(&input)
        return input
    }

    private func row(_ item: VenueChecklist.Item, _ change: (inout VenueChecklist.Input) -> Void) -> VenueChecklist.Row? {
        VenueChecklist(input(change)).rows.first { $0.item == item }
    }

    @Test func everythingReadyCountsFull() {
        let checklist = VenueChecklist(input())
        #expect(checklist.readyCount == checklist.total)
        #expect(checklist.total == 9)
    }

    @Test func theCameraRowFollowsEveryReasonAboutIt() {
        #expect(row(.mainCamera) { $0.health.camera = .gone }?.isReady == false)
        #expect(row(.mainCamera) { $0.health.fallbackCameraInUse = true }?.isReady == false)
        #expect(row(.mainCamera) { $0.health.cameraSingleShotDrive = false }?.isReady == false)
        #expect(row(.mainCamera) { $0.health.cameraSavesToCard = false }?.isReady == false)
        #expect(row(.mainCamera) { $0.health.cameraFocusMode = "AF-S"; $0.offersMessage = true }?.isReady == false)
        #expect(row(.mainCamera) { $0.health.cameraFocusMode = "AF-S" }?.isReady == true)
    }

    @Test func rowsThatDoNotApplyAreLeftOut() {
        let noCard = VenueChecklist(input { $0.health.supportsCaptureCard = false }).rows.map(\.item)
        #expect(!noCard.contains(.captureCard) && !noCard.contains(.hdmiInfoOff))
        let digital = VenueChecklist(input { $0.printingEnabled = false; $0.health.printerStatus = .offline }).rows.map(\.item)
        #expect(!digital.contains(.printer) && !digital.contains(.paperLoaded))
    }

    @Test func thePrinterRowNeedsAPrinterWithNoProblem() {
        #expect(row(.printer) { $0.printerConfigured = false }?.isReady == false)
        #expect(row(.printer) { $0.printerProblem = "Wrong paper" }?.detail == "Wrong paper")
        #expect(row(.printer) { $0.health.printerStatus = .offline }?.isReady == false)
        #expect(row(.printer) { $0.health.paperRemaining = 1 }?.isReady == false)
        #expect(row(.printer) { _ in }?.opens == .printer)
    }

    @Test func theRemoteNeverBlocks() {
        let checklist = VenueChecklist(input { $0.remotesConnected = 0 })
        #expect(checklist.readyCount == checklist.total)
        #expect(checklist.rows.first { $0.item == .remote }?.isReady == false)
    }

    @Test func aTestSessionFromYesterdayIsNotReady() {
        #expect(row(.testSession) { $0.lastTestSession = nil }?.isReady == false)
        #expect(row(.testSession) { $0.lastTestSession = $0.now.addingTimeInterval(-48 * 3600) }?.isReady == false)
        #expect(row(.operatorPIN) { $0.usesDefaultPIN = true }?.isReady == false)
        #expect(row(.guidedAccess) { $0.guidedAccess = false }?.isReady == false)
        #expect(row(.paperLoaded) { $0.ticked = [] }?.isReady == false)
    }

    @Test func handTicksLastUntilTheNextBoothDay() throws {
        let suite = KioskLaunch.storage.suiteName("venue-ticks-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let noon = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        var ticks = VenueTicks(defaults: defaults, now: noon)
        ticks.set(.paperLoaded, ticked: true, now: noon)
        ticks.set(.afPriority, ticked: true, now: noon)
        ticks.set(.afPriority, ticked: false, now: noon)
        #expect(VenueTicks(defaults: defaults, now: noon.addingTimeInterval(12 * 3600)).items == [.paperLoaded], "2 am is still that party")
        #expect(VenueTicks(defaults: defaults, now: noon.addingTimeInterval(24 * 3600)).items.isEmpty)
    }

    @Test func aPhotoTestIsRememberedForItsEventOnly() throws {
        let store = FlowHarness().store
        #expect(store.lastTestSession == nil)
        _ = try store.saveComposite(jpegData: Data([1]), layout: BuiltInLayouts.polaroid)
        #expect(store.lastTestSession == nil, "a guest's Session isn't a test")
        _ = try store.saveComposite(jpegData: Data([1]), layout: BuiltInLayouts.polaroid, isTest: true)
        #expect(store.lastTestSession != nil)
        store.startNewEvent(named: "Another")
        #expect(store.lastTestSession == nil)
    }

    // MARK: PIN

    @Test func onlyACompleteMatchingPINIsSaved() {
        let store = FlowHarness().store
        let before = store.operatorPIN
        OnboardingPIN(entry: "246", confirmation: "246").save(to: store)
        OnboardingPIN(entry: "2468", confirmation: "2469").save(to: store)
        #expect(store.operatorPIN == before)
        OnboardingPIN(entry: "2468", confirmation: "2468").save(to: store)
        #expect(store.operatorPIN == "2468")
    }
}

/// What the pane beside an Event page shows.
@MainActor
struct GuestPreviewTests {
    @Test func theButtonsAndRecentsFollowTheEvent() {
        let store = FlowHarness().store
        store.setPrimarySession(.single)
        for preset in SessionPreset.allCases where preset != .single { store.setExtraSession(preset, enabled: preset == .message) }
        store.event.showRecentOnStart = true
        #expect(GuestPreview(store: store).presets == [.single, .message])
        #expect(GuestPreview(store: store).showsRecents)
        store.event.showRecentOnStart = false
        #expect(!GuestPreview(store: store).showsRecents)
    }

    @Test func thePrintIsTheFirstPhotoPresetsLayout() {
        let store = FlowHarness().store
        store.setPrimarySession(.message)
        for preset in SessionPreset.allCases where preset != .message { store.setExtraSession(preset, enabled: false) }
        #expect(GuestPreview(store: store).layout == nil)
        #expect(GuestPreview(store: store).printCaption.contains("nothing prints"))
        store.setExtraSession(.strip, enabled: true)
        #expect(GuestPreview(store: store).layout?.id == store.stripLayout.id)
        store.setPrimarySession(.single)
        #expect(GuestPreview(store: store).layout?.id == store.singleLayout.id)
    }

    @Test func theOverlayIsOnWhatASessionWouldPutItOn() {
        let store = FlowHarness().store
        store.setPrimarySession(.collage)
        #expect(!GuestPreview(store: store).carriesOverlay)
        store.event.overlayFileName = "overlay.png"
        #expect(GuestPreview(store: store).carriesOverlay)
        store.setPrimarySession(.single)
        #expect(!GuestPreview(store: store).carriesOverlay, "a Single never carries the Overlay")
    }

    @Test func theCaptionSaysWhenItPrints() {
        let store = FlowHarness().store
        store.event.printingEnabled = false
        #expect(GuestPreview.caption(store.event, preset: .collage).contains("Digital only"))
        store.event.printingEnabled = true
        store.event.copiesPerSession = 2
        #expect(GuestPreview.caption(store.event, preset: .collage) == "2 copies per Session")
        store.event.printsOnRequest = true
        #expect(GuestPreview.caption(store.event, preset: .collage) == "2 copies when a guest taps Print")
        #expect(GuestPreview.caption(store.event, preset: .nonstop).contains("never"))
    }

    @Test func reviewOffersWhatTheEventAllows() {
        let store = FlowHarness().store
        store.setPrimarySession(.collage)
        store.event.allowRetake = false
        store.event.printingEnabled = false
        #expect(GuestPreview(store: store).reviewButtons == ["Done"])
        store.event.allowRetake = true
        store.event.printingEnabled = true
        store.event.printsOnRequest = true
        store.event.reviewSeconds = 45
        #expect(GuestPreview(store: store).reviewButtons == ["Done", "Retake", "Print"])
        #expect(GuestPreview(store: store).reviewSeconds == 45)
    }
}
