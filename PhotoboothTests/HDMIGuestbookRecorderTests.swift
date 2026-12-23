import Foundation
import Testing
@testable import PhotoboothPOC

@MainActor
private final class StubCapture: GuestbookCapture {
    var isRecording = false
    var onFinishedRecording: ((Result<URL, Error>) -> Void)?
    /// Knobs: does recording ever begin / does a file ever arrive after stop.
    var startsRecording = true
    var deliversFile = true
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("stub-\(UUID().uuidString).mov")

    func startRecording() {
        startCalls += 1
        if startsRecording { isRecording = true }
    }

    func stopRecording() {
        stopCalls += 1
        guard isRecording else { return }
        isRecording = false
        if deliversFile {
            FileManager.default.createFile(atPath: file.path, contents: Data([1]))
            onFinishedRecording?(.success(file))
        }
    }
}

/// A value the test's `@Sendable` closures can read and change (tests run one step at a time).
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor
private struct Harness {
    let clock = TestClock()
    let capture = StubCapture()
    let recorder: HDMIGuestbookRecorder

    init(duration: TimeInterval? = 7) {
        recorder = HDMIGuestbookRecorder(capture: capture, clock: clock, durationOf: { _ in duration })
        recorder.setAvailable(true)
    }
}

@MainActor
struct HDMIGuestbookRecorderTests {
    @Test func recordsAndReturnsTheFile() async throws {
        let h = Harness(duration: 7)
        try await h.recorder.start()
        #expect(h.recorder.isRecording)
        let message = try await h.recorder.stop()
        #expect(!h.recorder.isRecording)
        #expect(message.fileURL == h.capture.file)
        #expect(message.duration == 7)
    }

    @Test func fallsBackToWallClockDurationWhenTheFileHasNone() async throws {
        let h = Harness(duration: nil)
        try await h.recorder.start()
        let message = try await h.recorder.stop()
        #expect(message.duration >= 0)
    }

    @Test func unavailableWithoutTheCaptureCard() async {
        let h = Harness()
        h.recorder.setAvailable(false)
        await #expect(throws: KioskError.recorderUnavailable) { try await h.recorder.start() }
        #expect(h.capture.startCalls == 0)
    }

    @Test func stopWithoutStartThrows() async {
        let h = Harness()
        await #expect(throws: KioskError.notRecording) { _ = try await h.recorder.stop() }
    }

    @Test func startGivesUpWhenRecordingNeverBegins() async {
        let h = Harness()
        h.capture.startsRecording = false
        let task = Task { try await h.recorder.start() }
        await h.clock.advance(by: .seconds(4))
        await #expect(throws: KioskError.recorderUnavailable) { try await task.value }
        #expect(!h.recorder.isRecording)
        #expect(h.capture.stopCalls == 1)
    }

    @Test func stopGivesUpWhenTheFileNeverArrives() async throws {
        let h = Harness()
        try await h.recorder.start()
        h.capture.deliversFile = false
        let task = Task { try await h.recorder.stop() }
        await h.clock.advance(by: .seconds(11))
        await #expect(throws: KioskError.recorderUnavailable) { _ = try await task.value }
        #expect(!h.recorder.isRecording)
    }

    @Test func aRecordingThatFailedOnItsOwnSurfacesAtStop() async throws {
        let h = Harness()
        try await h.recorder.start()
        h.capture.onFinishedRecording?(.failure(KioskError.notRecording))
        await #expect(throws: KioskError.notRecording) { _ = try await h.recorder.stop() }
    }

    @Test func canRecordAgainAfterAMessage() async throws {
        let h = Harness()
        try await h.recorder.start()
        _ = try await h.recorder.stop()
        try await h.recorder.start()
        #expect(h.recorder.isRecording)
    }

    // MARK: - The microphone

    @Test func claimsTheMicrophoneBeforeEveryRecordingStarts() async throws {
        let capture = StubCapture()
        let startsSeenAtClaim = Box<[Int]>([])
        let audio = GuestbookAudio(claim: { startsSeenAtClaim.value.append(capture.startCalls); return "claimed" },
                                   check: { _ in .unknown })
        let recorder = HDMIGuestbookRecorder(capture: capture, clock: TestClock(), durationOf: { _ in 5 }, audio: audio)
        var lines: [String] = []
        recorder.log = { lines.append($0) }
        recorder.setAvailable(true)
        try await recorder.start()
        _ = try await recorder.stop()
        try await recorder.start()
        _ = try await recorder.stop()
        #expect(startsSeenAtClaim.value == [0, 1])
        #expect(lines.filter { $0 == "claimed" }.count == 2)
    }

    @Test func aSilentMessageIsFlaggedUntilOneWithSound() async throws {
        let capture = StubCapture()
        let next = Box<MessageSound>(.silent)
        let audio = GuestbookAudio(claim: { nil }, check: { _ in next.value })
        let recorder = HDMIGuestbookRecorder(capture: capture, clock: TestClock(), durationOf: { _ in 5 }, audio: audio)
        var lines: [String] = []
        recorder.log = { lines.append($0) }
        recorder.setAvailable(true)

        try await recorder.start()
        _ = try await recorder.stop()
        #expect(recorder.lastMessageSilent)
        #expect(lines.contains("WARNING: the message has no sound"))

        next.value = .unknown
        try await recorder.start()
        _ = try await recorder.stop()
        #expect(recorder.lastMessageSilent, "a file it can't read says nothing either way")

        next.value = .heard(peakDecibels: -20)
        try await recorder.start()
        _ = try await recorder.stop()
        #expect(!recorder.lastMessageSilent)

        next.value = .noTrack
        try await recorder.start()
        _ = try await recorder.stop()
        #expect(recorder.lastMessageSilent)
    }
}
