import AVFoundation

/// Countdown sounds (Event setting "Countdown sounds"): a tick each second and a shutter at 0.
///
/// They play through the media channel (an `AVAudioPlayer` in a `.playback` audio session), so the
/// iPhone's Silent switch can't mute them; system sounds would be. The sounds are iOS's own key tick
/// and camera shutter where the system files can be read (no bundled assets), otherwise short
/// synthesized stand-ins. They play at the media volume.
///
/// Everything runs on a private queue: activating an audio session can block for a second or more,
/// which froze the countdown on iPhone when it ran on the main thread.
enum PhotoSounds {
    private static let queue = DispatchQueue(label: "PhotoSounds", qos: .userInitiated)
    // Created on `queue` (static lets are lazy), never on the main thread.
    nonisolated(unsafe) private static let tickPlayer = player(file: "Tink.caf") ?? player(wav: tone(frequency: 1047, duration: 0.09))
    nonisolated(unsafe) private static let shutterPlayer = player(file: "photoShutter.caf") ?? player(wav: shutterNoise(duration: 0.16))
    /// The jump scare's sting (`Event.jumpScare`), always synthesized. Plays even with countdown sounds off.
    nonisolated(unsafe) private static let scarePlayer = player(wav: scareSting(duration: 1.5))

    static func tick() { queue.async { play(tickPlayer) } }
    static func shutter() { queue.async { play(shutterPlayer) } }
    /// The sting ducks other audio (music playing through the iPad) while it plays, then lets it back up.
    /// A Guestbook recording's session is left alone.
    static func scare() {
        queue.async {
            duckOthers(true)
            play(scarePlayer)
            queue.asyncAfter(deadline: .now() + (scarePlayer?.duration ?? 1.5) + 0.1) { duckOthers(false) }
        }
    }

    /// On `queue`.
    private static func duckOthers(_ duck: Bool) {
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playAndRecord else { return }
        if !duck { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        try? session.setCategory(.playback, mode: .default, options: duck ? [.mixWithOthers, .duckOthers] : .mixWithOthers)
        try? session.setActive(true)
    }

    /// Loads the sounds and sets up the audio session ahead of the first countdown.
    static func prepare() {
        queue.async {
            _ = tickPlayer
            _ = shutterPlayer
            // Ready ahead of time: the scare has only `scareLead` (0.6 s) before the Shot.
            _ = scarePlayer
            configureSession()
        }
    }

    /// On `queue`.
    private static func play(_ player: AVAudioPlayer?) {
        guard let player else { return }
        configureSession()
        player.currentTime = 0
        player.play()
    }

    /// On `queue`. Leaves the session alone when it's already right, so a tick costs nothing.
    private static func configureSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category == .playAndRecord {
            // Guestbook recording owns the session; that category ignores the Silent switch too.
            // Just make sure it plays on the speaker, not the iPhone's earpiece.
            if !session.categoryOptions.contains(.defaultToSpeaker) {
                try? session.setCategory(.playAndRecord, mode: session.mode,
                                         options: session.categoryOptions.union(.defaultToSpeaker))
            }
        } else if session.category != .playback {
            // Mix with others: the countdown must never interrupt a camera or another app's audio.
            try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try? session.setActive(true)
        }
    }

    private static func player(file name: String) -> AVAudioPlayer? {
        let url = URL(fileURLWithPath: "/System/Library/Audio/UISounds").appendingPathComponent(name)
        return (try? AVAudioPlayer(contentsOf: url)).map(prepared)
    }

    private static func player(wav: Data) -> AVAudioPlayer? {
        (try? AVAudioPlayer(data: wav)).map(prepared)
    }

    private static func prepared(_ player: AVAudioPlayer) -> AVAudioPlayer {
        player.prepareToPlay()
        return player
    }

    // MARK: - Synthesized stand-ins

    private static let sampleRate = 44_100

    /// A short sine "tink" that fades out.
    private static func tone(frequency: Double, duration: Double) -> Data {
        wav(samples: Int(Double(sampleRate) * duration)) { t in
            sin(2 * .pi * frequency * t) * pow(max(0, 1 - t / duration), 2)
        }
    }

    /// Two quick noise bursts, like a shutter opening and closing.
    private static func shutterNoise(duration: Double) -> Data {
        var random: UInt32 = 0x7F4A7C15
        return wav(samples: Int(Double(sampleRate) * duration)) { t in
            random = random &* 1_664_525 &+ 1_013_904_223
            let noise = Double(Int32(bitPattern: random)) / Double(Int32.max)
            return noise * (max(0, 1 - t / 0.035) + max(0, 1 - abs(t - 0.08) / 0.035) * 0.65)
        }
    }

    /// A horror sting: a detuned, wavering shriek over a falling boom and a hiss, hitting at once and
    /// soft-clipped near full scale, so it carries over party noise. Original, made here.
    static func scareSting(duration: Double) -> Data {
        var random: UInt32 = 0x2545F491
        var shriek = [0.0, 0.0, 0.0]
        var boom = 0.0
        let dt = 1 / Double(sampleRate)
        return wav(samples: Int(Double(sampleRate) * duration), gain: 0.95) { t in
            let attack = min(1, t / 0.004)
            let fade = max(0, 1 - t / duration)
            // Three voices a semitone and a tritone apart, bending up and wavering like a bowed shriek.
            let bend = 1 + 0.12 * min(1, t / 0.25)
            let waver = 1 + 0.035 * sin(2 * .pi * 9 * t)
            var voice = 0.0
            for (index, base) in [1760.0, 1865.0, 2490.0].enumerated() {
                shriek[index] += 2 * .pi * base * bend * waver * dt
                let phase = shriek[index]
                voice += sin(phase) + 0.5 * sin(2 * phase) + 0.33 * sin(3 * phase)
            }
            voice /= 5.5
            // A boom falling from 70 to 35 Hz.
            boom += 2 * .pi * (70 - 35 * min(1, t / 0.6)) * dt
            let low = sin(boom) * exp(-t * 2.5)
            random = random &* 1_664_525 &+ 1_013_904_223
            let hiss = Double(Int32(bitPattern: random)) / Double(Int32.max) * exp(-t * 18)
            let mix = voice * (0.55 + 0.45 * exp(-t * 3)) * fade + 0.7 * low * fade + 0.45 * hiss
            return tanh(1.8 * mix * attack)
        }
    }

    /// 16-bit mono PCM WAV of `samples` values in -1...1 from `sample(t)`, scaled by `gain`.
    private static func wav(samples count: Int, gain: Double = 0.35, sample: (Double) -> Double) -> Data {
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
            let value = sample(Double(index) / Double(sampleRate)) * gain
            append(Int16((max(-1, min(1, value)) * Double(Int16.max)).rounded()))
        }
        return data
    }
}
