import AVFoundation
import CoreImage
import CoreGraphics
import UIKit

/// Frames are unmirrored. The guest preview view applies mirroring separately.
@MainActor
protocol GifCamera: AnyObject {
    func frames(duration: Duration, fps: Double) async -> [CGImage]
    /// One frame for a Stop-motion pose, picked from a short burst (`GifFrames.pose(from:maxWidth:)`).
    /// `taken` runs once, as soon as the burst has its frames and before the pick, so the flow's
    /// flash and shutter sound mark the moment the pose was taken (gif-capture-cues).
    func poseFrame(taken: @MainActor () -> Void) async -> CGImage?
}

extension GifCamera {
    func poseFrame(taken: @MainActor () -> Void) async -> CGImage? {
        let burst = await frames(duration: .milliseconds(250), fps: 12)
        taken()
        return GifFrames.pose(from: burst)
    }
}

@MainActor
final class FakeGifCamera: GifCamera {
    private var sample = 0

    func frames(duration: Duration, fps: Double) async -> [CGImage] {
        let count = max(1, Int((duration.seconds * fps).rounded()))
        return (0..<count).compactMap { _ in
            sample += 1
            return PartyScene.image(size: CGSize(width: 800, height: 560), time: Double(sample) / fps,
                                    lit: true, variant: sample)?.cgImage
        }
    }
}

@MainActor
final class LiveGifCamera: GifCamera {
    let hdmi: HDMICapture
    let camera: CameraController
    let switchingCamera: SwitchingMainCamera?

    init(hdmi: HDMICapture, camera: CameraController, switchingCamera: SwitchingMainCamera? = nil) {
        self.hdmi = hdmi
        self.camera = camera
        self.switchingCamera = switchingCamera
    }

    /// Stop-motion has only a few frames, so a pose can afford more pixels than a Boomerang frame.
    static let poseWidth: CGFloat = 1280
    /// A short burst the pose is picked from: 30 fps for 300 ms is about nine candidates
    /// (it was 200 ms).
    static let poseBurst = Duration.milliseconds(300)
    /// USB live view is looked at this many times over the burst (repeats are dropped).
    private static let usbBurstLooks = 6

    /// Every path keeps its frames at the source's size up to the pick, then `GifFrames.pose`
    /// drops torn frames, keeps the sharpest and shrinks it to `poseWidth` at most. The pick runs
    /// off the main actor so a full-size burst never stalls the preview.
    func poseFrame(taken: @MainActor () -> Void) async -> CGImage? {
        let burst: [CGImage]
        let capturesHDMI = hdmi.deviceName != nil
        if capturesHDMI {
            // Full-size frames: crop the side bars and choose before shrinking, so the winner keeps its detail.
            var frames: [CGImage] = []
            hdmi.sampleFrames(duration: Self.poseBurst.seconds, fps: 30, maxWidth: 1920) { image in
                Task { @MainActor in frames.append(image) }
            }
            try? await Task.sleep(for: Self.poseBurst)
            taken()
            // The last frames are still on their way from the card's queue.
            try? await Task.sleep(for: .milliseconds(100))
            burst = frames
        } else if switchingCamera?.isFallbackActive == true,
                  let fallback = switchingCamera?.fallback as? FrontFallbackCamera {
            burst = await fallback.gifFrames(duration: Self.poseBurst, fps: 30, maxWidth: Self.poseWidth)
            taken()
        } else {
            burst = await usbBurst()
            taken()
        }
        let width = Self.poseWidth
        return await Task.detached(priority: .userInitiated) {
            GifFrames.pose(from: capturesHDMI ? GifFrames.trimmingSideBars(burst) : burst, maxWidth: width)
        }.value
    }

    /// The distinct USB live-view frames over one pose burst, at the size they arrive (~1024 px).
    /// Live view repeats a frame until the next lands, so repeats are dropped.
    private func usbBurst() async -> [CGImage] {
        var burst: [CGImage] = []
        for look in 0..<Self.usbBurstLooks {
            if let image = camera.liveView?.cgImage, !burst.contains(where: { $0 === image }) { burst.append(image) }
            if look < Self.usbBurstLooks - 1 { try? await Task.sleep(for: Self.poseBurst / (Self.usbBurstLooks - 1)) }
        }
        return burst
    }

    func frames(duration: Duration, fps: Double) async -> [CGImage] {
        if hdmi.deviceName != nil {
            var frames: [CGImage] = []
            hdmi.sampleFrames(duration: duration.seconds, fps: fps, maxWidth: 800) { image in
                Task { @MainActor in frames.append(image) }
            }
            try? await Task.sleep(for: duration + .milliseconds(150))
            return GifFrames.trimmingSideBars(frames)
        }
        if switchingCamera?.isFallbackActive == true,
           let fallback = switchingCamera?.fallback as? FrontFallbackCamera {
            return await fallback.gifFrames(duration: duration, fps: fps)
        }
        let count = max(1, Int((duration.seconds * fps).rounded()))
        var result: [CGImage] = []
        for index in 0..<count {
            if let image = camera.liveView?.cgImage,
               let scaled = GIFMaker.downscale(CIImage(cgImage: image), maxWidth: 800) {
                result.append(scaled)
            }
            if index < count - 1 { try? await Task.sleep(for: .milliseconds(Int(1000 / fps))) }
        }
        return result
    }

    /// One small frame for the group-size detector, prepared off the main actor:
    /// the Capture Card's frame comes straight from its frame queue and is trimmed of side bars on a
    /// background task; the USB live view is scaled down there with Core Graphics (no GPU work next
    /// to the preview). `frames(duration:fps:)` stays as it is for the GIFs.
    func countingFrame(maxWidth: CGFloat = 800) async -> CGImage? {
        if hdmi.deviceName != nil {
            let first = FirstFrame()
            hdmi.sampleFrames(duration: 0.25, fps: 1, maxWidth: maxWidth) { @Sendable image in first.offer(image) }
            guard let frame = await first.wait(timeout: .milliseconds(300)) else { return nil }
            return await Task.detached(priority: .utility) { GifFrames.trimmingSideBars([frame]).first }.value
        }
        if switchingCamera?.isFallbackActive == true,
           let fallback = switchingCamera?.fallback as? FrontFallbackCamera {
            return await fallback.gifFrames(duration: .milliseconds(100), fps: 10).last
        }
        guard let image = camera.liveView?.cgImage else { return nil }
        return await Task.detached(priority: .utility) { Self.scaled(image, maxWidth: maxWidth) }.value
    }

    /// `image` no wider than `maxWidth`, drawn on the CPU. Decodes a lazily decoded JPEG as it draws.
    nonisolated static func scaled(_ image: CGImage, maxWidth: CGFloat) -> CGImage? {
        let scale = min(1, maxWidth / CGFloat(image.width))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// The first frame a sampler delivers (on its own queue), or nil after a timeout.
final class FirstFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var early: CGImage?
    private var continuation: CheckedContinuation<CGImage?, Never>?

    /// Called from any queue; only the first call counts.
    func offer(_ image: CGImage?) {
        let waiting: CheckedContinuation<CGImage?, Never>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            if let continuation {
                self.continuation = nil
                return continuation
            }
            early = image
            return nil
        }
        waiting?.resume(returning: image)
    }

    func wait(timeout: Duration) async -> CGImage? {
        let timer = Task.detached { [self] in
            try? await Task.sleep(for: timeout)
            offer(nil)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            let ready: (done: Bool, image: CGImage?) = lock.withLock {
                if finished { return (true, early) }
                self.continuation = continuation
                return (false, nil)
            }
            if ready.done { continuation.resume(returning: ready.image) }
        }
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
