import Foundation
import Testing
@testable import PhotoboothPOC

extension Event {
    /// The Remote's view of this Event's settings, without a store (layout ids as saved).
    var remoteSetupForTests: RemoteEventSetup {
        RemoteEventSetup(
            name: name, primarySession: primarySession, extraSessions: extraSessions, collageLayoutID: layoutID,
            singleLayoutID: singleLayoutID, stripLayoutID: stripLayoutID, layoutCycleIDs: layoutCycleIDs, smartCrop: smartCrop,
            oneStripBlackAndWhite: oneStripBlackAndWhite, guestLayoutSwitch: guestLayoutSwitch, lookID: themeID, printingEnabled: printingEnabled, printsOnRequest: printsOnRequest, allowRetake: allowRetake, reviewSeconds: reviewSeconds,
            copiesPerSession: copiesPerSession, saveToPhotos: saveToPhotos, qrCodeOnReview: qrCodeOnReview, firstShotCountdown: firstShotCountdown,
            betweenShotsCountdown: betweenShotsCountdown, countdownSounds: countdownSounds, poseHints: poseHints,
            nonstopReviewSeconds: nonstopReviewSeconds, nonstopCheckInEvery: nonstopCheckInEvery, jumpScare: jumpScare,
            customGuestbookPrompt: customGuestbookPrompt, playbackSound: playbackSound,
            showRecentOnStart: showRecentOnStart, showcaseWhenIdle: showcaseWhenIdle)
    }
}

/// Event setup from the Remote: what the booth sends, which Saves it accepts,
/// that it saves only what the Remote changed, and the phone's screen model.
@Suite(.serialized)
@MainActor
struct RemoteEventSetupTests {
    @MainActor
    final class Booth {
        let h: FlowHarness
        let router: KioskRouter
        let host: RemoteHost
        var logged: [String] = []
        private let root: URL

        init(configure: (inout Event) -> Void = { _ in }) {
            h = FlowHarness(configure: configure)
            router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
            host = RemoteHost(router: router, flow: h.flow, queue: h.queue, store: h.store, health: { DeviceHealth() },
                              photosIndex: h.photosIndex, clock: h.clock)
            root = h.store.rootURL
            host.log = { [unowned self] in logged.append($0) }
        }

        var store: EventStore { h.store }

        func form() async throws -> RemoteEventSetupForm {
            let reply = await host.media(RemoteMediaRequest(query: .eventSetup))
            guard case .eventSetup(let form) = reply.result else { throw Unexpected(result: "\(reply.result)") }
            return form
        }

        func save(_ form: RemoteEventSetupForm, _ edit: (inout RemoteEventSetup) -> Void) -> RemoteResult {
            var edited = form.setup
            edit(&edited)
            let change = RemoteEventSetupChange(eventID: form.eventID, base: form.setup, edited: edited)
            return host.handle(RemoteRequest(command: .updateEventSetup(change)), from: "Sam's iPhone").result
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    struct Unexpected: Error { var result: String }

    // MARK: The booth

    @Test func theFormCarriesTheEventsSettingsAndLayouts() async throws {
        let booth = Booth { $0.name = "Jess's 30th"; $0.printingEnabled = true; $0.copiesPerSession = 2; $0.jumpScare = .oneIn8 }
        let form = try await booth.form()
        #expect(form.eventID == booth.store.event.id)
        #expect(form.setup.name == "Jess's 30th")
        #expect(form.setup.printingEnabled)
        #expect(form.setup.copiesPerSession == 2)
        #expect(form.setup.jumpScare == .oneIn8)
        #expect(form.setup.collageLayoutID == booth.store.collageLayout.id)
        #expect(form.setup.singleLayoutID == booth.store.singleLayout.id)
        #expect(!form.collageLayouts.isEmpty && form.collageLayouts.allSatisfy { $0.slotCount > 1 })
        #expect(!form.singleLayouts.isEmpty && form.singleLayouts.allSatisfy { $0.slotCount == 1 })
        #expect(form.layouts.count == booth.store.layouts.all.count)
        #expect(!form.hasOverlay)
        // It travels on the wire.
        let message = BoothToRemote.media(RemoteMediaReply(requestID: UUID(), result: .eventSetup(form)))
        guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(message)) else {
            Issue.record("Didn't decode the form")
            return
        }
        #expect(decoded == message)
    }

    @Test func aSaveOnTheAttractScreenChangesTheEvent() async throws {
        let booth = Booth()
        let form = try await booth.form()
        let single = try #require(form.singleLayouts.first { $0.id != form.setup.singleLayoutID })
        let result = booth.save(form) {
            $0.name = "  Sam's Wedding "
            $0.printingEnabled = true
            $0.printsOnRequest = true
            $0.copiesPerSession = 3
            $0.firstShotCountdown = 8
            $0.countdownSounds = false
            $0.jumpScare = .remoteOnly
            $0.lookID = .halloween
            $0.singleLayoutID = single.id
            $0.setPrimary(.single)
            $0.setExtra(.nonstop, offered: true)
            $0.nonstopReviewSeconds = 5
            $0.reviewSeconds = 45
            $0.customGuestbookPrompt = "Say hi to Sam"
        }
        #expect(result == .ok)
        let event = booth.store.event
        #expect(event.name == "Sam's Wedding")
        #expect(event.printingEnabled)
        #expect(event.printsOnRequest)
        #expect(event.copiesPerSession == 3)
        #expect(event.firstShotCountdown == 8)
        #expect(!event.countdownSounds)
        #expect(event.jumpScare == .remoteOnly)
        #expect(event.themeID == .halloween)
        #expect(event.singleLayoutID == single.id)
        #expect(event.primarySession == .single)
        #expect(event.extraSessions.contains(.nonstop))
        #expect(!event.extraSessions.contains(.single))
        #expect(event.nonstopReviewSeconds == 5)
        #expect(event.reviewSeconds == 45)
        #expect(event.customGuestbookPrompt == "Say hi to Sam")
        // Saved to disk, as at the iPad.
        let reloaded = EventStore(rootURL: booth.store.rootURL, defaults: UserDefaults(suiteName: "RemoteEventSetup-\(UUID())")!)
        #expect(reloaded.event.name == "Sam's Wedding")
        #expect(booth.logged.contains { $0.contains("updateEventSetup(") && $0.contains("copies") && $0.hasSuffix("→ ok") })
    }

    @Test func onlyTheSettingsTheRemoteChangedAreSaved() async throws {
        let booth = Booth()
        let form = try await booth.form()
        // Meanwhile another Remote (or the iPad) turned printing on.
        booth.store.event.printingEnabled = true
        #expect(booth.save(form) { $0.countdownSounds = false } == .ok)
        #expect(booth.store.event.printingEnabled, "a stale copy overwrote a setting this Remote didn't touch")
        #expect(!booth.store.event.countdownSounds)
    }

    @Test func theBoothRefusesUnlessItsIdle() async throws {
        let booth = Booth()
        let form = try await booth.form()
        #expect(booth.host.snapshot().setupBlocker == nil)

        booth.router.openOperatorMode(.status)
        #expect(booth.host.snapshot().setupBlocker == .operatorModeOpen)
        #expect(booth.save(form) { $0.poseHints.toggle() } == .refused(.operatorModeOpen))
        booth.router.exitOperatorMode()

        booth.h.flow.start(.collage)
        #expect(booth.host.snapshot().setupBlocker == .sessionInProgress)
        #expect(booth.save(form) { $0.poseHints.toggle() } == .refused(.sessionInProgress))
        #expect(booth.store.event.poseHints == form.setup.poseHints)
    }

    @Test func badValuesAreRefusedAndNothingIsSaved() async throws {
        let booth = Booth()
        let form = try await booth.form()
        let cases: [(RemoteRefusal.Code, (inout RemoteEventSetup) -> Void)] = [
            (.badCopies, { $0.copiesPerSession = 9; $0.countdownSounds = false }),
            (.badSetting, { $0.firstShotCountdown = 0; $0.countdownSounds = false }),
            (.badSetting, { $0.name = "   "; $0.countdownSounds = false }),
            (.badSetting, { $0.nonstopReviewSeconds = 7; $0.countdownSounds = false }),
            (.badSetting, { $0.reviewSeconds = 12; $0.countdownSounds = false }),
            (.layoutMissing, { $0.collageLayoutID = "nope"; $0.countdownSounds = false }),
            (.layoutMissing, { $0.singleLayoutID = form.setup.collageLayoutID; $0.countdownSounds = false }),
            (.layoutMissing, { $0.stripLayoutID = form.setup.collageLayoutID; $0.countdownSounds = false }),
            (.layoutMissing, { $0.layoutCycleIDs = [form.setup.collageLayoutID, "gone"]; $0.countdownSounds = false }),
        ]
        for (code, edit) in cases {
            guard case .refused(let refusal) = booth.save(form, edit) else {
                Issue.record("Accepted a bad \(code)")
                continue
            }
            #expect(refusal.kind == code)
        }
        // Checked before anything was saved.
        #expect(booth.store.event.countdownSounds)
    }

    @Test func thePhotoStripLayoutIsItsOwnSetting() async throws {
        let booth = Booth()
        let form = try await booth.form()
        #expect(form.setup.stripLayoutID == BuiltInLayouts.stripPair.id)
        #expect(Set(form.stripLayouts.map(\.id)) == PrintSheetKind.stripLayoutIDs)
        #expect(!form.collageLayouts.contains { PrintSheetKind.stripLayoutIDs.contains($0.id) })
        let collage = booth.store.event.layoutID
        guard case .ok = booth.save(form, { $0.stripLayoutID = BuiltInLayouts.wideBorderStrips.id }) else {
            Issue.record("Refused a strip Layout")
            return
        }
        #expect(booth.store.event.stripLayoutID == BuiltInLayouts.wideBorderStrips.id)
        #expect(booth.store.event.layoutID == collage)
    }

    @Test func oneStripInBlackAndWhiteMatchesTheIPad() async throws {
        let booth = Booth()
        booth.store.event.oneStripBlackAndWhite = true
        var form = try await booth.form()
        #expect(form.setup.oneStripBlackAndWhite, "the Remote opens with the iPad's setting")
        guard case .ok = booth.save(form, { $0.oneStripBlackAndWhite = false }) else {
            Issue.record("Refused turning it off")
            return
        }
        #expect(!booth.store.event.oneStripBlackAndWhite)
        #expect(booth.logged.contains { $0.contains("oneStripBlackAndWhite") })
        form = try await booth.form()
        #expect(!form.setup.oneStripBlackAndWhite)
    }

    @Test func qrCodeOnReviewMatchesTheIPad() async throws {
        let booth = Booth()
        var form = try await booth.form()
        #expect(!form.setup.qrCodeOnReview, "off for a new Event")
        guard case .ok = booth.save(form, { $0.qrCodeOnReview = true }) else {
            Issue.record("Refused turning it on")
            return
        }
        #expect(booth.store.event.qrCodeOnReview)
        #expect(booth.logged.contains { $0.contains("qrCodeOnReview") })
        form = try await booth.form()
        #expect(form.setup.qrCodeOnReview, "the Remote opens with the iPad's setting")
    }

    @Test func anotherEventsSaveIsRefused() async throws {
        let booth = Booth()
        var form = try await booth.form()
        form.eventID = UUID()
        #expect(booth.save(form) { $0.printingEnabled = true } == .refused(.eventChanged))
    }

    @Test func aCollageLayoutTheOverlayDoesntFitRemovesIt() async throws {
        let booth = Booth()
        let store = booth.store
        try store.setOverlay(pngData: OverlayTemplate.png(for: store.collageLayout, eventName: "Party"))
        let form = try await booth.form()
        #expect(form.hasOverlay)
        #expect(form.layouts.first { $0.id == form.setup.collageLayoutID }?.keepsOverlay == true)
        let other = try #require(form.collageLayouts.first { !$0.keepsOverlay })
        #expect(booth.save(form) { $0.collageLayoutID = other.id } == .ok)
        #expect(store.event.layoutID == other.id)
        #expect(store.event.overlayFileName == nil)
        #expect(booth.logged.contains { $0.contains("removed the Overlay") })
    }

    @Test func aProtectedEventStaysOutOfPhotos() async throws {
        let booth = Booth()
        booth.store.vaultIterations = 1_000
        _ = try await booth.store.startProtectedEvent(named: "Secret", password: "pw-for-tests")
        let form = try await booth.form()
        #expect(form.isProtected)
        #expect(booth.save(form) { $0.saveToPhotos = true; $0.showRecentOnStart = true } == .ok)
        #expect(!booth.store.event.saveToPhotos)
        #expect(!booth.store.event.showRecentOnStart)
    }

    // MARK: The phone

    @MainActor
    final class FakeBooth: RemoteGallerySource {
        var form: RemoteEventSetupForm
        var reply: RemoteResult? = .ok
        private(set) var sent: [RemoteCommand] = []

        init(form: RemoteEventSetupForm) { self.form = form }

        func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult? {
            guard case .eventSetup = query else { return .notFound }
            return .eventSetup(form)
        }

        func download(id: UUID, progress: @MainActor (Int, Int) -> Void) async throws -> RemoteDownload {
            throw RemoteDownloadError.notFound
        }

        func send(_ command: RemoteCommand) async -> RemoteResult? {
            sent.append(command)
            if reply == .ok, case .updateEventSetup(let change) = command { form.setup = change.edited }
            return reply
        }
    }

    private func sampleForm() -> RemoteEventSetupForm {
        let event = Event(name: "Party")
        return RemoteEventSetupForm(eventID: event.id, setup: event.remoteSetupForTests, isProtected: false, hasOverlay: false,
                                    layouts: [])
    }

    @Test func thePhoneSendsOnlyOnSaveAndReloads() async throws {
        let fake = FakeBooth(form: sampleForm())
        let model = RemoteEventSetupModel(source: fake)
        await model.load()
        #expect(model.phase == .loaded)
        #expect(!model.hasChanges)
        model.edited?.printingEnabled = true
        model.edited?.copiesPerSession = 2
        #expect(model.hasChanges)
        #expect(fake.sent.isEmpty)
        await model.save()
        #expect(fake.sent.count == 1)
        guard case .updateEventSetup(let change) = fake.sent.first else {
            Issue.record("Sent \(fake.sent)")
            return
        }
        #expect(change.changedSettings == ["printing", "copies"])
        #expect(model.outcome?.value == "ok")
        #expect(model.form?.setup.printingEnabled == true)
        #expect(!model.hasChanges)
    }

    @Test func aRefusedSaveKeepsTheEdits() async throws {
        let fake = FakeBooth(form: sampleForm())
        fake.reply = .refused(.sessionInProgress)
        let model = RemoteEventSetupModel(source: fake)
        await model.load()
        model.edited?.poseHints = true
        await model.save()
        #expect(model.outcome?.isError == true)
        #expect(model.outcome?.value == "refused:sessionInProgress")
        #expect(model.edited?.poseHints == true)
        #expect(model.hasChanges)
        // No answer keeps them too.
        fake.reply = nil
        await model.save()
        #expect(model.outcome?.value == "noAnswer")
        #expect(model.hasChanges)
        model.revert()
        #expect(!model.hasChanges)
    }

    @Test func editsFollowTheIPadsRules() {
        var setup = Event(name: "Party").remoteSetupForTests
        setup.setPrimary(.single)
        setup.setExtra(.collage, offered: true)
        setup.setExtra(.single, offered: true)
        #expect(setup.primarySession == .single)
        #expect(!setup.extraSessions.contains(.single))
        #expect(setup.extraSessions.contains(.collage))
        setup.setCycling(true)
        #expect(setup.layoutCycleIDs == [setup.collageLayoutID])
        // The last tick stays; the toggle turns cycling off.
        setup.setCycle(setup.collageLayoutID, ticked: false)
        #expect(setup.layoutCycleIDs == [setup.collageLayoutID])
        setup.setCycling(false)
        #expect(setup.layoutCycleIDs.isEmpty)
    }
}
