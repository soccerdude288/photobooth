import AVFoundation

/// What a GIF Session plays: the countdown's tick, a shutter at each
/// Stop-motion pose, and a Boomerang's start tone and "Done!" chime. The flow plays them, gated by
/// the Event's Countdown sounds; tests give the flow a spy.
enum GifCue: Equatable, Sendable {
    case tick, shutter, recordingStarted, done
}

/// The banner over a Boomerang's capture screen. Banners show whatever Countdown sounds says.
enum GifBanner: Equatable, Sendable {
    /// Red REC while the Boomerang records.
    case recording
    /// "Done!" for a moment after it ends, before GIF Review.
    case done
}

@MainActor
protocol GifCuePlaying: AnyObject {
    func play(_ cue: GifCue)
}

/// The booth's GIF sounds: the photo countdown's tick and shutter (`PhotoSounds`) and two tones of
/// its own, synthesized like `PhotoSounds`' stand-ins (no bundled assets).
@MainActor
final class GifSounds: GifCuePlaying {
    func play(_ cue: GifCue) {
        switch cue {
        case .tick: PhotoSounds.tick()
        case .shutter: PhotoSounds.shutter()
        case .recordingStarted: GifTones.recordingStarted()
        case .done: GifTones.done()
        }
    }
}

/// The Boomerang's start tone and "Done!" chime. Kept apart from `PhotoSounds` (the WAV writer and
/// audio-session setup are a copy of its private ones) while another lane edits that file; fold
/// them together later. Plays on its own queue, through the media channel like `PhotoSounds`.
enum GifTones {
    private static let queue = DispatchQueue(label: "GifTones", qos: .userInitiated)
    // Created on `queue` (static lets are lazy), never on the main thread.
    /// Two quick rising notes (G5 → D6): "recording".
    nonisolated(unsafe) private static let startPlayer = player(wav: notes([784, 1175], each: 0.09))
    /// A bright three-note arpeggio (C6 E6 G6), the last one ringing: "done".
    nonisolated(unsafe) private static let donePlayer = player(wav: notes([1047, 1319, 1568], each: 0.085, lastRing: 0.28))

    static func recordingStarted() { queue.async { play(startPlayer) } }
    static func done() { queue.async { play(donePlayer) } }

    /// The tones' WAVs, for tests.
    static var startWAV: Data { notes([784, 1175], each: 0.09) }
    static var doneWAV: Data { notes([1047, 1319, 1568], each: 0.085, lastRing: 0.28) }

    private static func play(_ player: AVAudioPlayer?) {
        guard let player else { return }
        configureSession()
        player.currentTime = 0
        player.play()
    }

    /// As `PhotoSounds.configureSession()`: playback that ignores the Silent switch and mixes with
    /// others, or the speaker when Guestbook recording owns the session.
    private static func configureSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category == .playAndRecord {
            if !session.categoryOptions.contains(.defaultToSpeaker) {
                try? session.setCategory(.playAndRecord, mode: session.mode,
                                         options: session.categoryOptions.union(.defaultToSpeaker))
            }
        } else if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try? session.setActive(true)
        }
    }

    private static func player(wav: Data) -> AVAudioPlayer? {
        guard let player = try? AVAudioPlayer(data: wav) else { return nil }
        player.prepareToPlay()
        return player
    }

    private static let sampleRate = 44_100

    /// Sine notes one after another, each with a short attack and fade; the last may ring longer.
    private static func notes(_ frequencies: [Double], each: Double, lastRing: Double? = nil) -> Data {
        let lengths = frequencies.indices.map { $0 == frequencies.count - 1 ? (lastRing ?? each) : each }
        let total = lengths.reduce(0, +)
        return wav(samples: Int(Double(sampleRate) * total)) { t in
            var start = 0.0
            for (index, length) in lengths.enumerated() {
                if t < start + length || index == lengths.count - 1 {
                    let local = t - start
                    let attack = min(1, local / 0.006)
                    let fade = pow(max(0, 1 - local / length), 1.6)
                    return sin(2 * .pi * frequencies[index] * local) * attack * fade
                }
                start += length
            }
            return 0
        }
    }

    /// 16-bit mono PCM WAV of `samples` values in -1...1 from `sample(t)`.
    private static func wav(samples count: Int, sample: (Double) -> Double) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(count * 2))
        for index in 0..<count {
            let value = sample(Double(index) / Double(sampleRate)) * 0.35
            append(Int16((max(-1, min(1, value)) * Double(Int16.max)).rounded()))
        }
        return data
    }
}
