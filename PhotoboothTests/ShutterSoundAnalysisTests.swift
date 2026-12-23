import XCTest
@testable import PhotoboothPOC

/// The shutter sound spike's analysis on synthetic audio: 48 kHz, S1 at 1.0 s, S2 at 2.2 s (the
/// harness's 1 s pre-roll and 1200 ms focusAhead), over seeded noise.
final class ShutterSoundAnalysisTests: XCTestCase {
    private let rate = 48_000.0
    private let s1 = 1.0
    private let s2 = 2.2

    /// Uniform noise with the given RMS, `seconds` long, the same every run.
    private func room(rms: Float = 0.01, seconds: Double = 5) -> [Float] {
        var seed: UInt64 = 42
        let scale: Float = 2 * rms * Float(3).squareRoot() // uniform in ±√3·rms has that RMS
        var samples = [Float](repeating: 0, count: Int(seconds * rate))
        for i in samples.indices {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let unit = Float(seed >> 40) / Float(1 << 24) - 0.5
            samples[i] = unit * scale
        }
        return samples
    }

    /// Adds a decaying tone burst: a click is short and broadband-ish, a beep a steady tone.
    private func add(_ samples: inout [Float], at seconds: Double, amplitude: Float, frequency: Double,
                     length: Double, decay: Double? = 0.004) {
        let start = Int(seconds * rate)
        for i in 0..<Int(length * rate) where start + i < samples.count {
            let t = Double(i) / rate
            let envelope: Double = decay.map { exp(-t / $0) } ?? 1
            let wave: Double = sin(2 * Double.pi * frequency * t)
            samples[start + i] += amplitude * Float(envelope * wave)
        }
    }

    private func analyse(_ samples: [Float]) -> ShutterSoundAnalysis.Result {
        ShutterSoundAnalysis.analyse(.init(samples: samples, sampleRate: rate, s1: s1, s2: s2))
    }

    func testFindsAClick700msAfterS2Within5ms() throws {
        var samples = room(rms: 0.01)
        add(&samples, at: s2 + 0.700, amplitude: 0.3, frequency: 3000, length: 0.03)
        let result = analyse(samples)

        let click = try XCTUnwrap(result.click, "the click wasn't found")
        XCTAssertEqual(click.afterCommandMs, 700, accuracy: 5)
        XCTAssertGreaterThan(click.peakRatio, 8)
        XCTAssertEqual(result.floorRMS, 0.01, accuracy: 0.001)
        XCTAssertNil(result.beep, "nothing sounded between S1 and S2")
    }

    func testQuietAudioHearsNoClick() {
        let result = analyse(room(rms: 0.01))
        XCTAssertNil(result.click)
        XCTAssertNil(result.beep)
    }

    func testDigitalSilenceHearsNothingRatherThanEverything() {
        let result = analyse([Float](repeating: 0, count: Int(5 * rate)))
        XCTAssertNil(result.click)
        XCTAssertEqual(result.floorRMS, ShutterSoundAnalysis.Settings().minimumFloor)
        XCTAssertTrue(result.floorDBFS.isFinite)
    }

    func testABeepAndAClickAreToldApartByTheCommandTheyFollow() throws {
        var samples = room()
        add(&samples, at: s1 + 0.250, amplitude: 0.2, frequency: 4000, length: 0.08, decay: nil)
        add(&samples, at: s2 + 0.700, amplitude: 0.3, frequency: 3000, length: 0.03)
        let result = analyse(samples)

        XCTAssertEqual(try XCTUnwrap(result.beep).afterCommandMs, 250, accuracy: 5)
        XCTAssertEqual(try XCTUnwrap(result.click).afterCommandMs, 700, accuracy: 5)
    }

    func testABeepAloneIsNotTakenForTheClick() {
        var samples = room()
        add(&samples, at: s1 + 0.250, amplitude: 0.2, frequency: 4000, length: 0.08, decay: nil)
        let result = analyse(samples)
        XCTAssertNotNil(result.beep)
        XCTAssertNil(result.click)
    }

    /// A sound still ringing at S2 isn't a click at 0 ms: an onset needs quiet before it.
    func testASoundCarryingOverS2IsNotAClick() throws {
        var samples = room()
        add(&samples, at: s2 - 0.050, amplitude: 0.2, frequency: 4000, length: 0.1, decay: nil)
        add(&samples, at: s2 + 0.700, amplitude: 0.3, frequency: 3000, length: 0.03)
        XCTAssertEqual(try XCTUnwrap(analyse(samples).click).afterCommandMs, 700, accuracy: 5)
    }

    func testStatsForAFixedSet() throws {
        let stats = try XCTUnwrap(SpikeStats([700, 710, 690, 720, 705]))
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(stats.median, 705)
        XCTAssertEqual(stats.spread, 30)
        // Sample standard deviation: squared deviations 25+25+225+225+0 = 500, / (5 − 1), √ = 11.18.
        XCTAssertEqual(stats.standardDeviation, 125.0.squareRoot(), accuracy: 1e-9)

        let even = try XCTUnwrap(SpikeStats([10, 1, 3, 2]))
        XCTAssertEqual(even.median, 2.5)
        XCTAssertEqual(even.spread, 9)
        XCTAssertEqual(SpikeStats([42])?.standardDeviation, 0)
        XCTAssertNil(SpikeStats([]))
    }

    func testSummaryCountsOnlyTheShotsWhereItWasHeard() {
        func shot(_ n: Int, click: Double?) -> ShutterSpikeShot {
            let transient = click.map { ShutterSoundAnalysis.Transient(at: 0, afterCommandMs: $0, peakRatio: 20) }
            return ShutterSpikeShot(number: n, s1At: 1, s2At: 2.2, returnedAt: 3.7,
                                    analysis: .init(floorRMS: 0.01, beep: nil, click: transient))
        }
        let summary = ShutterSpikeSummary([shot(1, click: 700), shot(2, click: nil), shot(3, click: 720)])
        XCTAssertEqual(summary.clicksHeard, 2)
        XCTAssertEqual(summary.click?.median, 710)
        XCTAssertEqual(summary.text, "click heard 2/3, median 710 ms, spread 20 ms, SD 14 ms; beep heard 0/3")
    }

    func testReportCSVHasOneRowPerShotUnderItsHeader() {
        let shots = [
            ShutterSpikeShot(number: 1, s1At: 1, s2At: 2.2, returnedAt: 3.7,
                             analysis: .init(floorRMS: 0.01, beep: .init(at: 1.25, afterCommandMs: 250, peakRatio: 20),
                                             click: .init(at: 2.9, afterCommandMs: 700, peakRatio: 30)),
                             s1LoggedMs: 61, s2LoggedMs: 3, wavName: "shot-01.wav"),
            ShutterSpikeShot(number: 2, s1At: 1, s2At: 2.2, returnedAt: 2.3, analysis: nil,
                             error: "shot failed, camera busy", wavName: "shot-02.wav"),
        ]
        let header = ShutterSpikeReport.Header(date: Date(timeIntervalSince1970: 0), camera: "ILCE-7M3",
                                               microphone: "iPad Microphone", sampleRate: 48_000, inputLatency: 0.0042,
                                               focusAhead: .milliseconds(1200), settings: .init())
        let lines = ShutterSpikeReport.csv(header, shots: shots).split(separator: "\n").map(String.init)
        let columns = lines.first { !$0.hasPrefix("#") }!.split(separator: ",", omittingEmptySubsequences: false)
        let rows = lines.filter { !$0.hasPrefix("#") }.dropFirst()

        XCTAssertTrue(lines.contains("# sample_rate_hz,48000"))
        XCTAssertTrue(lines.contains("# focus_ahead_ms,1200"))
        XCTAssertEqual(rows.count, 2)
        for row in rows { XCTAssertEqual(row.split(separator: ",", omittingEmptySubsequences: false).count, columns.count) }
        XCTAssertEqual(rows.first, "1,1.000,2.200,3.700,1500.0,-40.0,250.0,20.0,700.0,30.0,61.0,3.0,ok,shot-01.wav")
        XCTAssertEqual(rows.last?.hasSuffix(",error: shot failed  camera busy,shot-02.wav"), true)
        XCTAssertTrue(lines.contains("# click_heard,1/2"))
        XCTAssertTrue(lines.contains("# click_median_ms,700.0"))
        XCTAssertTrue(lines.contains("# beep_sd_ms,0.0"))
    }

    func testWAVIs16BitMonoPCM() {
        let wav = ShutterSpikeReport.wav([0, 1, -1, 2], sampleRate: 48_000)
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(wav.u32(at: 24), 48_000)
        XCTAssertEqual(wav.u16(at: 22), 1, "mono")
        XCTAssertEqual(wav.u16(at: 34), 16, "bits per sample")
        XCTAssertEqual(wav.u32(at: 40), 8, "data bytes")
        XCTAssertEqual(Int16(bitPattern: wav.u16(at: 46)), 32767)
        XCTAssertEqual(Int16(bitPattern: wav.u16(at: 50)), 32767, "clipped")
    }

    func testCameraLogGapIsTimedFromTheCommand() {
        let s2 = Date(timeIntervalSince1970: 100)
        let lines: [(time: Date, text: String)] = [
            (s2.addingTimeInterval(-1), "Shutter: half-press, full-press"),
            (s2.addingTimeInterval(0.004), "Shutter: full-press (half-press already held)"),
        ]
        XCTAssertEqual(ShutterSpikeRun.loggedMs(after: s2, prefix: "Shutter:", in: lines) ?? 0, 4, accuracy: 0.01)
        XCTAssertNil(ShutterSpikeRun.loggedMs(after: s2, prefix: "Focus: half-press held", in: lines))
    }
}
