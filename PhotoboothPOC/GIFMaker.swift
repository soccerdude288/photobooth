import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import QuartzCore
import UIKit
import UniformTypeIdentifiers

/// GIF mode: samples ~2.5 s of the preview feed (HDMI when the Capture Card is up, otherwise USB
/// live view), then encodes a looping boomerang GIF (forward, then backward) and saves it.
/// Frames are unmirrored, like Shots.
@MainActor
final class GIFMaker: ObservableObject {
    @Published private(set) var isCapturing = false
    @Published private(set) var saveStatus: String?
    @Published private(set) var count = 0
    @Published private(set) var lastFrame: UIImage?

    var log: (String) -> Void = { print("[GIF] \($0)") }

    static let duration = 2.5
    static let fps = 12.0
    static let maxWidth: CGFloat = 640

    private var frames: [CGImage] = []
    private var lastUSBFrameAt: CFTimeInterval = 0

    func capture(hdmi: HDMICapture, camera: CameraController) {
        guard !isCapturing else { return }
        isCapturing = true
        saveStatus = nil
        frames = []
        let source: String
        if hdmi.deviceName != nil {
            source = "HDMI"
            hdmi.sampleFrames(duration: Self.duration, fps: Self.fps, maxWidth: Self.maxWidth) { [weak self] image in
                Task { @MainActor in self?.frames.append(image) }
            }
        } else {
            source = "USB live view"
            lastUSBFrameAt = 0
            camera.onLiveViewImage = { [weak self] image, time in self?.offerUSBFrame(image, at: time) }
        }
        log("Capturing \(Self.duration) s from \(source)")
        Task {
            try? await Task.sleep(nanoseconds: UInt64((Self.duration + 0.2) * 1_000_000_000))
            camera.onLiveViewImage = nil
            await finish()
        }
    }

    private func offerUSBFrame(_ image: UIImage, at time: CFTimeInterval) {
        guard time - lastUSBFrameAt >= 1 / Self.fps, let cg = image.cgImage,
              let scaled = Self.downscale(CIImage(cgImage: cg), maxWidth: Self.maxWidth) else { return }
        lastUSBFrameAt = time
        frames.append(scaled)
    }

    private func finish() async {
        let captured = frames
        frames = []
        defer { isCapturing = false }
        guard captured.count >= 2 else {
            log("Only \(captured.count) frame(s) captured; no GIF made")
            saveStatus = "GIF failed"
            return
        }
        // Boomerang: play forward, then backward without repeating the end frames.
        let sequence = captured + captured.dropFirst().dropLast().reversed()
        let started = CACurrentMediaTime()
        guard let data = await Task.detached(operation: { Self.encode(sequence, fps: Self.fps) }).value else {
            log("GIF encoding failed")
            saveStatus = "GIF failed"
            return
        }
        let w = captured[0].width, h = captured[0].height
        log(String(format: "Encoded %d frames (%d captured) at %dx%d: %d KB in %.0f ms",
                   sequence.count, captured.count, w, h, data.count / 1024, (CACurrentMediaTime() - started) * 1000))
        lastFrame = UIImage(cgImage: captured[0])

        // Keep the latest GIF in Documents so it can be pulled off the device for inspection.
        let keep = KioskLaunch.storage.documentsURL.appendingPathComponent("last.gif")
        try? data.write(to: keep)

        do {
            try await PhotoLibrary.save(photo: data)
            count += 1
            saveStatus = "GIF saved to Photos"
            log("GIF saved to the \(PhotoLibrary.albumName) album")
        } catch {
            saveStatus = "GIF save failed"
            log("GIF save failed: \(error)")
        }
    }

    // MARK: - Image helpers

    nonisolated(unsafe) private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func downscale(_ image: CIImage, maxWidth: CGFloat) -> CGImage? {
        let scale = min(1, maxWidth / image.extent.width)
        guard scale < 1 else { return ciContext.createCGImage(image, from: image.extent) }
        // Lanczos keeps far more detail than a plain affine transform when shrinking 1080p.
        let filter = CIFilter.lanczosScaleTransform()
        filter.inputImage = image
        filter.scale = Float(scale)
        filter.aspectRatio = 1
        guard let scaled = filter.outputImage else { return nil }
        return ciContext.createCGImage(scaled, from: scaled.extent)
    }

    nonisolated static func encode(_ frames: [CGImage], fps: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.count, nil) else { return nil }
        CGImageDestinationSetProperties(dest, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 1 / fps,
                kCGImagePropertyGIFUnclampedDelayTime: 1 / fps,
            ],
        ] as CFDictionary
        for frame in frames {
            CGImageDestinationAddImage(dest, frame, frameProperties)
        }
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
