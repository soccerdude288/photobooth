import Foundation

/// The shutter sound spike's offline analysis:
/// finds the AF beep after the half-press (S1) and the shutter click after the full-press (S2) in
/// one Shot's room recording. Pure, so it is unit tested with synthetic audio.
///
/// - **Noise floor:** the RMS of the clip's first `floorWindow` (the recording starts 1 s before
///   S1, so this is the room before any command), never below `minimumFloor` so digital silence
///   doesn't make every sample a transient.
/// - **Transient:** the first sample whose magnitude is over `peakRatio` × the floor, with the
///   `quietGap` before it under that threshold (a rising edge, not the tail of an earlier sound).
/// - **Which command:** the beep is searched for in [S1, S2) and the click from S2 to the end of the
///   clip, so a sound is attributed to the command it follows.
/// - "No click heard" is a nil `click`: nothing in its window rose over the threshold.
enum ShutterSoundAnalysis {
    struct Settings: Equatable, Sendable {
        var floorWindow: Double = 0.5
        /// Peak over the floor's RMS that counts as a transient (8× ≈ 18 dB).
        var peakRatio: Float = 8
        /// How long before an onset must stay under the threshold.
        var quietGap: Double = 0.010
        /// The floor never drops below this (≈ −70 dBFS).
        var minimumFloor: Float = 0.0003
        /// The peak ratio reported for a transient is measured over this window from its onset.
        var peakWindow: Double = 0.020
    }

    /// One Shot's recording, with the command times in seconds from its first sample.
    struct Clip: Sendable {
        var samples: [Float]
        var sampleRate: Double
        /// `prepareShot()` called (S1).
        var s1: Double
        /// `takeShot()` called (S2).
        var s2: Double
    }

    struct Transient: Equatable, Sendable {
        /// Seconds from the start of the clip.
        var at: Double
        /// Milliseconds after the command it follows.
        var afterCommandMs: Double
        /// Peak magnitude in `peakWindow` from the onset, over the floor's RMS.
        var peakRatio: Double
    }

    struct Result: Equatable, Sendable {
        var floorRMS: Float
        var beep: Transient?
        var click: Transient?

        var floorDBFS: Double { 20 * log10(Double(floorRMS)) }
    }

    static func analyse(_ clip: Clip, settings: Settings = Settings()) -> Result {
        let rate = clip.sampleRate
        let floor = max(floorRMS(clip.samples, count: Int(settings.floorWindow * rate)), settings.minimumFloor)
        let threshold = floor * settings.peakRatio
        let s1 = index(clip.s1, rate, clip.samples.count)
        let s2 = index(clip.s2, rate, clip.samples.count)
        let gap = max(1, Int(settings.quietGap * rate))
        let peakWindow = max(1, Int(settings.peakWindow * rate))

        func transient(from start: Int, to end: Int, command: Int) -> Transient? {
            guard let onset = firstOnset(clip.samples, from: start, to: end, threshold: threshold, quietGap: gap) else { return nil }
            let peak = clip.samples[onset..<min(onset + peakWindow, clip.samples.count)].reduce(Float(0)) { max($0, abs($1)) }
            return Transient(at: Double(onset) / rate,
                             afterCommandMs: Double(onset - command) / rate * 1000,
                             peakRatio: Double(peak / floor))
        }
        return Result(floorRMS: floor,
                      beep: transient(from: s1, to: s2, command: s1),
                      click: transient(from: s2, to: clip.samples.count, command: s2))
    }

    static func floorRMS(_ samples: [Float], count: Int) -> Float {
        let n = min(count, samples.count)
        guard n > 0 else { return 0 }
        let sum = samples[0..<n].reduce(Double(0)) { $0 + Double($1) * Double($1) }
        return Float((sum / Double(n)).squareRoot())
    }

    /// The first index in `start..<end` over `threshold` whose previous `quietGap` samples are all at or under it.
    static func firstOnset(_ samples: [Float], from start: Int, to end: Int, threshold: Float, quietGap: Int) -> Int? {
        let end = min(end, samples.count)
        guard start < end else { return nil }
        // Index of the latest loud sample seen, so each candidate checks its gap in O(1).
        var lastLoud = Int.min
        for i in max(0, start - quietGap)..<start where abs(samples[i]) > threshold { lastLoud = i }
        for i in start..<end where abs(samples[i]) > threshold {
            if lastLoud == Int.min || i - lastLoud > quietGap { return i }
            lastLoud = i
        }
        return nil
    }

    private static func index(_ seconds: Double, _ rate: Double, _ count: Int) -> Int {
        min(max(0, Int((seconds * rate).rounded())), count)
    }
}

/// Median, spread (max − min) and standard deviation of a run's timings. The standard deviation is
/// the sample one (n − 1), 0 for a single value; the median of an even count is the mean of the
/// middle two.
struct SpikeStats: Equatable, Sendable {
    var count: Int
    var median: Double
    var spread: Double
    var standardDeviation: Double

    init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let n = sorted.count
        count = n
        median = n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
        spread = sorted[n - 1] - sorted[0]
        let mean = sorted.reduce(0, +) / Double(n)
        standardDeviation = n < 2 ? 0 : (sorted.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n - 1)).squareRoot()
    }
}
