import Foundation
import Observation
import SwiftUI
import Testing
@testable import PhotoboothPOC

/// A front-camera recorder without the camera. Like the real one, `finishSession()` doesn't stop a
/// recording by itself straight away.
@Observable
@MainActor
private final class FakeFrontRecorder: PreviewingGuestbookRecorder {
    var isAvailable = true
    private(set) var isPrepared = false
    private(set) var isRecording = false
    @ObservationIgnored private(set) var calls: [String] = []

    func prepare() async throws {
        calls.append("prepare")
        guard isAvailable else { throw KioskError.recorderUnavailable }
        isPrepared = true
    }

    func start() async throws {
        calls.append("start")
        guard isPrepared else { throw KioskError.recorderUnavailable }
        isRecording = true
    }

    func stop() async throws -> GuestbookMessage {
        calls.append("stop")
        guard isRecording else { throw KioskError.notRecording }
        isRecording = false
        return GuestbookMessage(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("front.mov"), duration: 3)
    }

    func finishSession() {
        calls.append("finish")
        isPrepared = false
    }

    func makePreviewView() -> AnyView { AnyView(Color.black) }
}

@MainActor
private struct Rig {
    let cardPreview = FakePreviewSource()
    let card: FakeGuestbookRecorder
    let front = FakeFrontRecorder()
    let recorder: AvailableGuestbookRecorder
    let preview: GuestbookPreviewSource

    init(cardConnected: Bool) {
        cardPreview.isCaptureCardConnected = cardConnected
        card = FakeGuestbookRecorder(preview: cardPreview)
        recorder = AvailableGuestbookRecorder(card: card, front: front)
        preview = GuestbookPreviewSource(base: cardPreview, recorder: recorder)
    }
}

@MainActor
struct AvailableGuestbookRecorderTests {
    @Test func usesTheCaptureCardWhenItIsPluggedIn() async throws {
        let rig = Rig(cardConnected: true)
        #expect(rig.recorder.isAvailable)
        try await rig.recorder.prepare()
        try await rig.recorder.start()
        #expect(rig.card.isRecording)
        #expect(rig.front.calls.isEmpty)
        #expect(rig.preview.activeSource == .captureCard)
        _ = try await rig.recorder.stop()
        rig.recorder.finishSession()
        #expect(rig.card.calls == ["prepare", "start", "stop", "finish"])
        #expect(!rig.front.isPrepared)
    }

    @Test func usesTheFrontCameraWithoutACaptureCard() async throws {
        let rig = Rig(cardConnected: false)
        #expect(rig.recorder.isAvailable)
        #expect(rig.preview.activeSource == .usbLiveView)
        try await rig.recorder.prepare()
        // Get ready and Recording show the front camera.
        #expect(rig.preview.activeSource == .fallbackCamera)
        try await rig.recorder.start()
        #expect(rig.recorder.isRecording)
        #expect(!rig.card.calls.contains("start"))
        let message = try await rig.recorder.stop()
        #expect(message.duration == 3)
        rig.recorder.finishSession()
        #expect(rig.front.calls == ["prepare", "start", "stop", "finish"])
        #expect(rig.preview.activeSource == .usbLiveView)
    }

    @Test func unavailableWithNeitherCardNorFrontCamera() async {
        let rig = Rig(cardConnected: false)
        rig.front.isAvailable = false
        #expect(!rig.recorder.isAvailable)
        await #expect(throws: KioskError.self) { try await rig.recorder.prepare() }
    }

    @Test func keepsTheFrontCameraForTheSessionWhenACardArrives() async throws {
        let rig = Rig(cardConnected: false)
        try await rig.recorder.prepare()
        rig.cardPreview.isCaptureCardConnected = true
        try await rig.recorder.start()
        #expect(rig.front.isRecording)
        #expect(!rig.card.isRecording)
    }

    /// A Session cancelled mid-recording may finish before the flow's stop arrives.
    @Test func stopsTheFrontRecordingEvenAfterTheSessionFinished() async throws {
        let rig = Rig(cardConnected: false)
        try await rig.recorder.prepare()
        try await rig.recorder.start()
        rig.recorder.finishSession()
        #expect(rig.recorder.isRecording)
        _ = try await rig.recorder.stop()
        #expect(!rig.front.isRecording)
        #expect(!rig.card.calls.contains("stop"))
        // The next Session can record again.
        try await rig.recorder.prepare()
        try await rig.recorder.start()
        #expect(rig.front.isRecording)
    }

    @Test func statusSeesTheRecorderThatMadeTheLastMessage() async throws {
        let rig = Rig(cardConnected: true)
        rig.card.lastMessageSilent = true
        try await rig.recorder.prepare()
        try await rig.recorder.start()
        _ = try await rig.recorder.stop()
        rig.recorder.finishSession()
        #expect(rig.recorder.lastMessageSilent)

        rig.cardPreview.isCaptureCardConnected = false
        try await rig.recorder.prepare()
        try await rig.recorder.start()
        _ = try await rig.recorder.stop()
        rig.recorder.finishSession()
        #expect(!rig.recorder.lastMessageSilent, "the front camera's Message had sound")
    }
}
