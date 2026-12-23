import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// Live view on the Remote: frames of the camera and the guest screen, their pace,
/// what's withheld, and Take a photo.
@Suite(.serialized)
@MainActor
struct RemoteLiveTests {
    @MainActor
    final class Booth {
        let h: FlowHarness
        let router: KioskRouter
        let host: RemoteHost
        private let root: URL
        var screenDraws = 0

        init(configure: (inout Event) -> Void = { _ in }) {
            h = FlowHarness(configure: configure)
            router = KioskRouter(flow: h.flow, store: h.store, clock: h.clock)
            host = RemoteHost(router: router, flow: h.flow, queue: h.queue, store: h.store, health: { DeviceHealth() },
                              photosIndex: h.photosIndex, clock: h.clock)
            root = h.store.rootURL
            let preview = h.preview
            host.cameraFrames = { [preview] width in await preview.remoteFrame(maxWidth: width) }
            host.screenFrames = { [unowned self] width in
                screenDraws += 1
                return UIGraphicsImageRenderer(size: CGSize(width: width, height: width * 4 / 3)).image { _ in
                    UIColor.orange.setFill()
                    UIRectFill(CGRect(x: 0, y: 0, width: width, height: width))
                }.cgImage
            }
        }

        func frame(_ feed: RemoteLiveFeed, connection: UUID? = nil) async -> RemoteLiveFrame {
            await host.liveFrame(feed, connection: connection)
        }

        func send(_ command: RemoteCommand) -> RemoteResult {
            host.handle(RemoteRequest(command: command)).result
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @Test func theCameraFeedSendsAJPEGOfThePicture() async throws {
        let booth = Booth()
        let frame = await booth.frame(.camera)
        let jpeg = try #require(frame.jpeg)
        let image = try #require(UIImage(data: jpeg))
        #expect(image.size.width <= RemoteLive.cameraMaxWidth)
        #expect(frame.unavailable == nil)
        #expect(frame.nextAfterMilliseconds == 125)
        // It fits the wire's frame cap many times over.
        #expect(jpeg.count < RemoteChannel.maxFrameLength / 10)
    }

    @Test func theScreenFeedIsWithheldOutsideTheGuestScreens() async throws {
        let booth = Booth()
        #expect(await booth.frame(.screen).jpeg != nil)
        #expect(await booth.frame(.screen).nextAfterMilliseconds == 333)
        booth.router.openOperatorMode(.status)
        let draws = booth.screenDraws
        let frame = await booth.frame(.screen)
        #expect(frame.jpeg == nil)
        #expect(frame.unavailable == RemoteLive.operatorModeOpen)
        #expect(booth.screenDraws == draws, "the screen was drawn with Operator Mode open")
        // The camera's picture isn't private: it still comes.
        #expect(await booth.frame(.camera).jpeg != nil)
    }

    @Test func noCameraPictureWithoutACamera() async {
        let booth = Booth()
        booth.h.preview.isCaptureCardConnected = false
        booth.h.preview.isUSBLiveViewAvailable = false
        let frame = await booth.frame(.camera)
        #expect(frame.jpeg == nil)
        #expect(frame.unavailable == RemoteLive.noCamera)
    }

    @Test func aSessionSlowsTheFeedAndAGIFStopsTheCamera() async {
        let booth = Booth { $0.extraSessions = [.boomerang] }
        booth.h.flow.start(.collage)
        #expect(await booth.frame(.camera).nextAfterMilliseconds == 500)
        #expect(await booth.frame(.screen).nextAfterMilliseconds == 500)
        booth.h.flow.cancelByRemote()
        await booth.h.clock.settle()

        booth.h.flow.start(.boomerang)
        let frame = await booth.frame(.camera)
        #expect(frame.jpeg == nil)
        #expect(frame.unavailable == RemoteLive.gifCapture)
    }

    @Test func aRemoteThatAsksTooOftenWaits() async {
        let booth = Booth()
        let connection = UUID()
        _ = await booth.frame(.camera, connection: connection)
        // Asked again at once: the booth waits out the interval on its clock before answering.
        let second = Task { await booth.frame(.camera, connection: connection) }
        await booth.h.clock.settle()
        await booth.h.clock.advance(by: .milliseconds(125))
        #expect(await second.value.jpeg != nil)
        // Another phone has its own pace.
        #expect(await booth.frame(.camera, connection: UUID()).jpeg != nil)
    }

    @Test func takeAPhotoStartsASingleWithAShortCountdown() async {
        let booth = Booth { $0.firstShotCountdown = 8 }
        #expect(booth.send(.takePhoto) == .ok)
        #expect(booth.h.flow.activeSession == .photo)
        #expect(!booth.h.flow.isTestSession)
        await booth.h.clock.settle()
        guard case .countdown(shot: 1, let seconds) = booth.h.flow.screen else {
            Issue.record("Not counting down: \(booth.h.flow.screen)")
            return
        }
        #expect(seconds == RemoteLive.takePhotoCountdown)
        // The next guest's Session counts down as the Event says again.
        booth.h.flow.cancelByRemote()
        await booth.h.clock.settle()
        booth.h.flow.start(.collage)
        await booth.h.clock.settle()
        guard case .countdown(shot: 1, let next) = booth.h.flow.screen else {
            Issue.record("Not counting down: \(booth.h.flow.screen)")
            return
        }
        #expect(next == 8)
    }

    @Test func takeAPhotoIsRefusedAsStartSessionIs() {
        let booth = Booth()
        booth.router.openOperatorMode(.status)
        #expect(booth.send(.takePhoto) == .refused(.operatorModeOpen))
        booth.router.exitOperatorMode()
        booth.h.flow.start(.collage)
        #expect(booth.send(.takePhoto) == .refused(.sessionInProgress))

        let gifOnly = Booth { $0.primarySession = .boomerang; $0.extraSessions = [] }
        #expect(gifOnly.send(.takePhoto) == .refused(.noPhotoSessions))
    }

    @Test func theFrameTravelsOnTheWire() throws {
        let frame = RemoteLiveFrame(feed: .camera, jpeg: Data([0xFF, 0xD8, 0xFF]), unavailable: nil, nextAfterMilliseconds: 125)
        let message = BoothToRemote.media(RemoteMediaReply(requestID: UUID(), result: .liveFrame(frame)))
        guard case .message(let decoded) = RemoteWire.decode(BoothToRemote.self, from: try RemoteWire.encode(message)) else {
            Issue.record("Didn't decode")
            return
        }
        #expect(decoded == message)
    }

    // MARK: The phone

    @MainActor
    final class FakeBooth: RemoteGallerySource {
        var frame = RemoteLiveFrame(feed: .camera, jpeg: PartyScene.shotJPEG(size: CGSize(width: 64, height: 36), variant: 1),
                                    unavailable: nil, nextAfterMilliseconds: 125)
        private(set) var sent: [RemoteCommand] = []
        private(set) var asked: [RemoteLiveFeed] = []

        func request(_ query: RemoteMediaQuery) async -> RemoteMediaResult? {
            guard case .liveFrame(let feed) = query else { return .notFound }
            asked.append(feed)
            var frame = frame
            frame.feed = feed
            return .liveFrame(frame)
        }

        func download(id: UUID, progress: @MainActor (Int, Int) -> Void) async throws -> RemoteDownload {
            throw RemoteDownloadError.notFound
        }

        func send(_ command: RemoteCommand) async -> RemoteResult? {
            sent.append(command)
            return .ok
        }
    }

    @Test func thePhoneShowsFramesAndWhyNot() async {
        let fake = FakeBooth()
        let model = RemoteLiveModel(source: fake)
        #expect(await model.fetchOne() == 125)
        #expect(model.image != nil)
        #expect(model.frameCount == 1)
        fake.frame = RemoteLiveFrame(feed: .camera, jpeg: nil, unavailable: RemoteLive.gifCapture, nextAfterMilliseconds: 500)
        #expect(await model.fetchOne() == 500)
        #expect(model.image == nil)
        #expect(model.message == RemoteLive.gifCapture)
        model.feed = .screen
        _ = await model.fetchOne()
        #expect(fake.asked.last == .screen)
    }

    @Test func thePhoneStopsAskingWhenTheScreenCloses() async throws {
        let fake = FakeBooth()
        fake.frame.nextAfterMilliseconds = 50
        let model = RemoteLiveModel(source: fake)
        model.start()
        try await Task.sleep(for: .milliseconds(300))
        model.stop()
        let asked = fake.asked.count
        #expect(asked >= 2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fake.asked.count <= asked + 1)
    }

    @Test func takeAPhotoFromThePhone() async {
        let fake = FakeBooth()
        let model = RemoteLiveModel(source: fake)
        await model.takePhoto()
        #expect(fake.sent == [.takePhoto])
        #expect(model.outcome?.value == "ok")
    }
}
