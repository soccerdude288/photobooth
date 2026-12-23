import Foundation

// Shutter sound spike report (Diagnostics → Shutter sound spike → Run 10 shots).
//
// Each run writes a folder `Documents/shutter-spike/<UTC stamp>/` (Share on the screen, or
// `devicectl device copy from --domain-type appDataContainer`) holding:
//
// - `shot-01.wav` … `shot-10.wav`: the room as the iPad microphone heard it for each Shot, 16-bit
//   mono PCM at the input's sample rate, from 1 s before S1 until 2 s after `takeShot()` returned.
// - `report.csv`: lines starting `#` are `# key,value` pairs, the rest is CSV with a header row.
//
//       # Photobooth shutter sound spike
//       # date,2026-10-14T18:02:11Z
//       # camera,ILCE-7M3
//       # microphone,iPad Microphone
//       # sample_rate_hz,48000
//       # input_latency_ms,4.2
//       # focus_ahead_ms,1200
//       # peak_ratio,8
//       # floor_window_ms,500
//       shot,s1_s,s2_s,returned_s,shot_ms,floor_dbfs,s1_to_beep_ms,beep_peak_ratio,s2_to_click_ms,click_peak_ratio,s1_logged_ms,s2_logged_ms,result,wav
//       1,1.000,2.200,3.861,1661.0,-52.3,243.1,31.2,702.4,54.0,61.0,3.0,ok,shot-01.wav
//       …
//       # click_heard,9/10
//       # click_median_ms,702.4
//       # click_spread_ms,38.0
//       # click_sd_ms,11.2
//       # beep_heard,10/10
//       # beep_median_ms,243.1
//       # beep_spread_ms,20.5
//       # beep_sd_ms,6.0
//
// Columns (times on one monotonic clock, `mach_absolute_time`, the audio's own host time):
// - `s1_s`, `s2_s`, `returned_s`: seconds into the WAV when `prepareShot()` (S1) and
//   `takeShot()` (S2) were called on the Main Camera wrapper (`SonyMainCamera`), and when
//   `takeShot()` returned.
// - `shot_ms`: S2 → `takeShot()` returned (the image downloaded).
// - `floor_dbfs`: the noise floor (RMS of the first 500 ms) in dB full scale.
// - `s1_to_beep_ms`, `s2_to_click_ms`: the first sharp transient after each command
//   (`ShutterSoundAnalysis`); empty when none rose over the floor by `peak_ratio`.
// - `beep_peak_ratio`, `click_peak_ratio`: that transient's peak over the floor's RMS.
// - `s1_logged_ms`: from the S1 call to the camera log's "Focus: half-press held" (written after
//   the half-press PTP command returned).
// - `s2_logged_ms`: from the S2 call to the moment `CameraController` published just before
//   sending the full-press PTP command (`shutterPressedAt`, through `shutterPressed(within:)`).
//   The wrapper calls are a little before the PTP commands leave, so these show how long the
//   measured latency runs over. Empty with the fake camera.
// - `result`: `ok` (click heard), `no click heard`, or `error: …` when the Shot failed.
// Summary: `*_heard` is detections over Shots; median, spread (max − min) and the sample
// standard deviation (n − 1) are over the Shots where it was heard.

/// One Shot of a spike run.
struct ShutterSpikeShot: Identifiable, Equatable, Sendable {
    var number: Int
    var s1At: Double
    var s2At: Double
    var returnedAt: Double
    var analysis: ShutterSoundAnalysis.Result?
    var s1LoggedMs: Double?
    var s2LoggedMs: Double?
    var error: String?
    var wavName: String?

    var id: Int { number }
    var shotMs: Double { (returnedAt - s2At) * 1000 }

    var result: String {
        if let error { return "error: \(error)" }
        return analysis?.click == nil ? "no click heard" : "ok"
    }
}

struct ShutterSpikeSummary: Equatable, Sendable {
    var shots: Int
    var clicksHeard: Int
    var beepsHeard: Int
    var click: SpikeStats?
    var beep: SpikeStats?

    init(_ shots: [ShutterSpikeShot]) {
        let clicks = shots.compactMap { $0.analysis?.click?.afterCommandMs }
        let beeps = shots.compactMap { $0.analysis?.beep?.afterCommandMs }
        self.shots = shots.count
        clicksHeard = clicks.count
        beepsHeard = beeps.count
        click = SpikeStats(clicks)
        beep = SpikeStats(beeps)
    }

    /// "click heard 9/10, median 702 ms, spread 38 ms, SD 11 ms; beep heard 10/10, …"
    var text: String {
        func part(_ name: String, _ heard: Int, _ stats: SpikeStats?) -> String {
            guard let stats else { return "\(name) heard 0/\(shots)" }
            return "\(name) heard \(heard)/\(shots), median \(Int(stats.median.rounded())) ms, "
                + "spread \(Int(stats.spread.rounded())) ms, SD \(Int(stats.standardDeviation.rounded())) ms"
        }
        return part("click", clicksHeard, click) + "; " + part("beep", beepsHeard, beep)
    }
}

enum ShutterSpikeReport {
    struct Header: Sendable {
        var date: Date
        var camera: String
        var microphone: String
        var sampleRate: Double
        var inputLatency: Double
        var focusAhead: Duration
        var settings: ShutterSoundAnalysis.Settings
    }

    static func csv(_ header: Header, shots: [ShutterSpikeShot]) -> String {
        var lines = [
            "# Photobooth shutter sound spike",
            "# date,\(header.date.formatted(.iso8601))",
            "# camera,\(field(header.camera))",
            "# microphone,\(field(header.microphone))",
            "# sample_rate_hz,\(Int(header.sampleRate))",
            "# input_latency_ms,\(fixed(header.inputLatency * 1000, 1))",
            "# focus_ahead_ms,\(Int(header.focusAhead / .milliseconds(1)))",
            "# peak_ratio,\(fixed(Double(header.settings.peakRatio), 1))",
            "# floor_window_ms,\(Int(header.settings.floorWindow * 1000))",
            "shot,s1_s,s2_s,returned_s,shot_ms,floor_dbfs,s1_to_beep_ms,beep_peak_ratio,s2_to_click_ms,click_peak_ratio,"
                + "s1_logged_ms,s2_logged_ms,result,wav",
        ]
        for s in shots {
            let a = s.analysis
            var row: [String] = ["\(s.number)", fixed(s.s1At, 3), fixed(s.s2At, 3), fixed(s.returnedAt, 3), fixed(s.shotMs, 1)]
            row.append(optional(a?.floorDBFS))
            row += [optional(a?.beep?.afterCommandMs), optional(a?.beep?.peakRatio)]
            row += [optional(a?.click?.afterCommandMs), optional(a?.click?.peakRatio)]
            row += [optional(s.s1LoggedMs), optional(s.s2LoggedMs)]
            row += [field(s.result), s.wavName ?? ""]
            lines.append(row.joined(separator: ","))
        }
        let summary = ShutterSpikeSummary(shots)
        for (name, heard, stats) in [("click", summary.clicksHeard, summary.click), ("beep", summary.beepsHeard, summary.beep)] {
            lines.append("# \(name)_heard,\(heard)/\(summary.shots)")
            lines.append("# \(name)_median_ms,\(optional(stats?.median))")
            lines.append("# \(name)_spread_ms,\(optional(stats?.spread))")
            lines.append("# \(name)_sd_ms,\(optional(stats?.standardDeviation))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 16-bit mono PCM WAV (RIFF, little-endian), samples clipped to ±1.
    static func wav(_ samples: [Float], sampleRate: Double) -> Data {
        let rate = UInt32(sampleRate.rounded())
        let bytes = UInt32(samples.count * 2)
        var d = Data()
        d.append(contentsOf: Array("RIFF".utf8)); d.appendLE(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); d.appendLE(UInt32(16))
        d.appendLE(UInt16(1)); d.appendLE(UInt16(1)) // PCM, mono
        d.appendLE(rate); d.appendLE(rate * 2) // byte rate
        d.appendLE(UInt16(2)); d.appendLE(UInt16(16)) // block align, bits per sample
        d.append(contentsOf: Array("data".utf8)); d.appendLE(bytes)
        d.reserveCapacity(d.count + Int(bytes))
        for s in samples { d.appendLE(Int16((max(-1, min(1, s)) * 32767).rounded())) }
        return d
    }

    private static func fixed(_ v: Double, _ places: Int) -> String { String(format: "%.\(places)f", v) }
    /// One decimal place, or an empty field.
    private static func optional(_ v: Double?) -> String { v.map { fixed($0, 1) } ?? "" }

    /// A CSV-safe value: commas and line breaks become spaces.
    private static func field(_ s: String) -> String {
        s.map { $0 == "," || $0.isNewline ? " " : String($0) }.joined()
    }
}
