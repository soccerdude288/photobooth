import AVFoundation
import Darwin

/// `mach_absolute_time`, the clock AVAudioEngine stamps its input buffers with, so command times
/// and audio samples line up without converting between clocks.
enum HostTime {
    static func now() -> UInt64 { mach_absolute_time() }

    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    static func seconds(from start: UInt64, to end: UInt64) -> Double {
        end >= start ? Double(end - start) * secondsPerTick : -Double(start - end) * secondsPerTick
    }

    static func ticks(_ seconds: Double) -> UInt64 { UInt64(max(0, seconds) / secondsPerTick) }
}

/// Samples recorded between two host times, and the host time of the first one.
struct RoomClip: Sendable {
    var samples: [Float]
    var sampleRate: Double
    var startHostTime: UInt64
}

/// What the shutter sound spike listens with: the iPad microphone, or a quiet fake room.
@MainActor
protocol RoomRecorder: AnyObject {
    var name: String { get }
    var sampleRate: Double { get }
    /// Input latency the hardware reports (written to the report; not subtracted).
    var inputLatency: Double { get }
    /// Asks for the microphone if needed and starts listening.
    func start() async throws
    /// The samples from `start` up to `end` (host times), dropping everything older.
    func clip(from start: UInt64, to end: UInt64) -> RoomClip
    func stop()
}

/// The room through the device microphone (AVAudioEngine input tap, mono, the input's own rate).
/// The audio session is set to measurement mode (no automatic gain or voice processing, which
/// would smear a click) and put back as it was on `stop()`.
@MainActor
final class MicRoomRecorder: RoomRecorder {
    private let engine = AVAudioEngine()
    private let store = SampleStore()
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private(set) var name = "Microphone"
    private(set) var sampleRate: Double = 48_000
    private(set) var inputLatency: Double = 0

    struct Denied: LocalizedError {
        var errorDescription: String? { "Microphone access is off. Turn it on in Settings → SnapSpot Booth → Microphone." }
    }

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw Denied() }
        let session = AVAudioSession.sharedInstance()
        previous = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
            // The Capture Card's USB audio input is silent while the camera is tethered (see
            // HDMICapture), and iOS may route to it: listen with the built-in microphone.
            if let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try session.setPreferredInput(mic)
            }
        } catch {
            restoreSession()
            throw error
        }
        name = session.currentRoute.inputs.first?.portName ?? "Microphone"
        inputLatency = session.inputLatency

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        sampleRate = format.sampleRate
        store.reset(sampleRate: format.sampleRate)
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tap(into: store, sampleRate: format.sampleRate))
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            restoreSession()
            throw error
        }
    }

    /// Built outside the main actor: the tap runs on the audio thread.
    private nonisolated static func tap(into store: SampleStore, sampleRate: Double) -> AVAudioNodeTapBlock {
        { buffer, when in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let frames = Int(buffer.frameLength)
            let host = when.isHostTimeValid
                ? when.hostTime
                : HostTime.now() &- HostTime.ticks(Double(frames) / sampleRate)
            store.append(Array(UnsafeBufferPointer(start: channel, count: frames)), at: host)
        }
    }

    func clip(from start: UInt64, to end: UInt64) -> RoomClip { store.clip(from: start, to: end) }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        restoreSession()
    }

    private func restoreSession() {
        guard let previous else { return }
        self.previous = nil
        try? AVAudioSession.sharedInstance().setCategory(previous.0, mode: previous.1, options: previous.2)
    }
}

/// The tap's buffers, appended on the audio thread and read on the main actor.
private final class SampleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [(host: UInt64, samples: [Float])] = []
    private var sampleRate: Double = 48_000

    func reset(sampleRate: Double) {
        lock.withLock { chunks = []; self.sampleRate = sampleRate }
    }

    func append(_ samples: [Float], at host: UInt64) {
        lock.withLock { chunks.append((host, samples)) }
    }

    func clip(from start: UInt64, to end: UInt64) -> RoomClip {
        lock.withLock {
            let tick = 1 / (sampleRate * HostTime.secondsPerTick) // host ticks per sample
            var samples: [Float] = []
            var first: UInt64?
            for chunk in chunks {
                for (i, s) in chunk.samples.enumerated() {
                    let t = chunk.host &+ UInt64(Double(i) * tick)
                    guard t >= start, t < end else { continue }
                    if first == nil { first = t }
                    samples.append(s)
                }
            }
            chunks.removeAll { $0.host &+ UInt64(Double($0.samples.count) * tick) <= end }
            return RoomClip(samples: samples, sampleRate: sampleRate, startHostTime: first ?? start)
        }
    }
}

/// A quiet room for the simulator and fake devices: seeded low-level noise (≈ −54 dBFS), no
/// microphone permission, nothing to hear, so every Shot reports "no click heard".
@MainActor
final class QuietRoomRecorder: RoomRecorder {
    let name = "Quiet room (fake)"
    let sampleRate: Double = 48_000
    let inputLatency: Double = 0
    private var seed: UInt64 = 0x5EED

    func start() async throws {}
    func stop() {}

    func clip(from start: UInt64, to end: UInt64) -> RoomClip {
        let count = Int(HostTime.seconds(from: start, to: end) * sampleRate)
        var samples = [Float](repeating: 0, count: max(0, count))
        for i in samples.indices {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            samples[i] = (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.007 // uniform, RMS ≈ 0.002
        }
        return RoomClip(samples: samples, sampleRate: sampleRate, startHostTime: start)
    }
}
