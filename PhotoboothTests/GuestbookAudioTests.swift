import AVFoundation
import Foundation
import Testing
@testable import PhotoboothPOC

/// Telling a Message with sound from one the microphone gave nothing to.
struct GuestbookAudioTests {
    /// One second of mono AAC: a 440 Hz tone at `amplitude` (0 writes digital silence).
    private func audioFile(amplitude: Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sound-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) {
            samples[index] = amplitude * sin(2 * .pi * 440 * Float(index) / Float(format.sampleRate))
        }
        try file.write(from: buffer)
        return url
    }

    @Test func aToneIsHeard() async throws {
        let url = try audioFile(amplitude: 0.3)
        defer { try? FileManager.default.removeItem(at: url) }
        let sound = await GuestbookAudio.soundOf(url)
        guard case .heard(let peak) = sound else { Issue.record("expected sound, got \(sound)"); return }
        #expect(peak > -20 && peak <= 0)
        #expect(!sound.isSilent)
    }

    @Test func digitalSilenceIsSilent() async throws {
        let url = try audioFile(amplitude: 0)
        defer { try? FileManager.default.removeItem(at: url) }
        let sound = await GuestbookAudio.soundOf(url)
        #expect(sound == .silent)
        #expect(sound.isSilent)
    }

    @Test func aQuietRoomIsStillHeard() async throws {
        // About −60 dB, a quiet room on the iPad's microphone: well above the −80 dB line.
        let url = try audioFile(amplitude: 0.001)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!(await GuestbookAudio.soundOf(url)).isSilent)
    }

    @Test func anUnreadableFileSaysNothing() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let sound = await GuestbookAudio.soundOf(url)
        #expect(sound == .unknown)
        #expect(!sound.isSilent)
    }

    @Test func audioSessionEventsReadPlainlyInTheLog() {
        let began: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        #expect(AudioSessionLog.describe(AVAudioSession.interruptionNotification, userInfo: began).hasPrefix("interrupted"))
        let ended: [AnyHashable: Any] = [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
        ]
        #expect(AudioSessionLog.describe(AVAudioSession.interruptionNotification, userInfo: ended)
                == "interruption ended (should resume yes)")
        let route: [AnyHashable: Any] = [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.categoryChange.rawValue]
        #expect(AudioSessionLog.describe(AVAudioSession.routeChangeNotification, userInfo: route) == "route changed (category change)")
        #expect(AudioSessionLog.describe(AVAudioSession.mediaServicesWereResetNotification, userInfo: [:]) == "MEDIA SERVICES RESET")
    }
}
