import CoreVideo
import QuartzCore
import UIKit

/// Debug launch flags, e.g. `xcrun devicectl device process launch … com.example.photobooth -latencyProbe`.
enum LaunchOptions {
    /// Flash the screen and time how long each preview feed takes to see it (camera pointed at the iPad).
    static let latencyProbe = ProcessInfo.processInfo.arguments.contains("-latencyProbe")
    /// Log reconnect timings and take a Shot automatically after every (re)connect.
    static let reconnectProbe = ProcessInfo.processInfo.arguments.contains("-reconnectProbe")
    /// Probes keep USB live view running even while the HDMI feed is up.
    static var keepUSBLiveView: Bool { latencyProbe || reconnectProbe }
}

enum Luma {
    /// Mean brightness (0–255) of a downscaled copy of the image.
    static func mean(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 0 }
        return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count)
    }

    /// Mean of a sparse grid of samples from the Y (luma) plane of a bi-planar 4:2:0 buffer.
    static func mean(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) >= 1, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return 0 }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, n = 0
        for y in stride(from: 0, to: height, by: 24) {
            for x in stride(from: 0, to: width, by: 24) {
                sum += Int(p[y * bytesPerRow + x])
                n += 1
            }
        }
        return n == 0 ? 0 : Double(sum) / Double(n)
    }
}

/// Measures screen-to-app latency of each preview feed: the screen goes black, then white, and each
/// feed reports when it first sees the jump in brightness. Point the camera at the iPad's screen.
/// The HDMI−USB difference is what matters for the countdown; display latency affects both equally.
@MainActor
final class LatencyProbe: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var white = false

    var log: (String) -> Void = { print($0) }

    private var flashAt: CFTimeInterval?
    private var baseline: [String: Double] = [:]
    private var seen: Set<String> = []
    private var thisFlash: [String: Double] = [:]
    private var results: [String: [Double]] = [:]
    private var frameCounts: [String: Int] = [:]

    /// Called for every frame from a feed, with the time it reached the app (CACurrentMediaTime).
    func frame(_ source: String, luma: Double, at time: CFTimeInterval) {
        frameCounts[source, default: 0] += 1
        guard active else { return }
        guard white, let t0 = flashAt else {
            baseline[source] = baseline[source].map { $0 * 0.7 + luma * 0.3 } ?? luma
            return
        }
        guard !seen.contains(source), time >= t0, let base = baseline[source] else { return }
        if luma > base + max(20, (255 - base) * 0.25) {
            seen.insert(source)
            let ms = (time - t0) * 1000
            thisFlash[source] = ms
            results[source, default: []].append(ms)
        }
    }

    func run(flashes: Int = 12) async {
        guard !active else { return }
        log("Latency probe: point the camera at the iPad screen. \(flashes) flashes…")
        active = true
        for i in 1...flashes {
            white = false
            flashAt = nil
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            seen = []
            thisFlash = [:]
            white = true
            flashAt = CACurrentMediaTime()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let parts = ["HDMI", "USB"].map { s in thisFlash[s].map { "\(s) \(Int($0)) ms" } ?? "\(s) –" }
            log("Flash \(i): \(parts.joined(separator: ", "))")
        }
        white = false
        active = false
        func median(_ v: [Double]) -> Double? {
            guard !v.isEmpty else { return nil }
            let s = v.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        let summary = ["HDMI", "USB"].map { s in
            median(results[s] ?? []).map { "\(s) median \(Int($0)) ms (\(results[s]!.count) hits)" } ?? "\(s) no hits"
        }
        log("Latency summary: \(summary.joined(separator: "; ")). Frames seen: \(frameCounts)")
        if let h = median(results["HDMI"] ?? []), let u = median(results["USB"] ?? []) {
            log("USB live view lags HDMI by \(Int(u - h)) ms")
        }
    }
}
