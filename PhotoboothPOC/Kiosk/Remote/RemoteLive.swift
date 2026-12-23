import CoreGraphics
import Foundation
import UIKit

// Live view on the Remote: the camera's picture or the booth's guest screen, one
// frame at a time while the Remote's Live screen is open, and Take a photo.

/// Which picture the Remote's Live screen shows.
enum RemoteLiveFeed: String, Codable, Hashable, Sendable, CaseIterable {
    /// What the camera sees, unmirrored (the Capture Card, or the USB live view).
    case camera
    /// The booth's guest screen, as guests see it. The live preview inside it reads black: the camera
    /// feed shows it.
    case screen
}

/// One frame, or why there isn't one.
struct RemoteLiveFrame: Codable, Hashable, Sendable {
    var feed: RemoteLiveFeed
    /// A JPEG; nil when `unavailable` says why.
    var jpeg: Data?
    /// Shown instead of a picture ("Operator Mode is open at the booth").
    var unavailable: String?
    /// When to ask for the next frame. Slower during a Session, so the booth's countdown and Shot stay smooth.
    var nextAfterMilliseconds: Int
}

enum RemoteLive {
    /// Seconds before Take a photo's Shot: enough for the people in front to notice.
    static let takePhotoCountdown = 3
    /// The longest edge the booth sends, in pixels.
    static let cameraMaxWidth: CGFloat = 640
    static let screenMaxWidth: CGFloat = 480
    static let jpegQuality: CGFloat = 0.5

    /// About 8 fps of camera and 3 fps of screen while idle; 2 fps of either during a Session.
    static func interval(for feed: RemoteLiveFeed, inSession: Bool) -> Int {
        if inSession { return 500 }
        return feed == .camera ? 125 : 333
    }

    static let operatorModeOpen = "Operator Mode is open at the booth"
    static let pinPadOpen = "Someone is entering the PIN at the booth"
    static let settingUp = "The setup guide is open at the booth"
    static let noCamera = "No camera picture right now"
    static let gifCapture = "The camera is busy with a GIF. The picture comes back after it"
    static let frontCamera = "The iPad's own camera is in use. Switch to Screen to watch"

    /// A JPEG of `image`, made off the main actor.
    static func jpeg(_ image: CGImage) async -> Data? {
        await Task.detached(priority: .utility) {
            UIImage(cgImage: image).jpegData(compressionQuality: jpegQuality)
        }.value
    }

    /// `image` scaled down to `maxWidth` wide, keeping its shape.
    static func downscale(_ image: CGImage, maxWidth: CGFloat) -> CGImage? {
        let width = CGFloat(image.width)
        guard width > maxWidth else { return image }
        let size = CGSize(width: maxWidth, height: (CGFloat(image.height) * maxWidth / width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    /// The booth's key window drawn at `maxWidth` wide, or nil without one.
    @MainActor
    static func keyWindowImage(maxWidth: CGFloat) -> CGImage? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first, window.bounds.width > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(1, maxWidth / window.bounds.width)
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }.cgImage
    }
}

// MARK: - Frames from the preview sources

/// A preview source that can hand the Remote a frame of what the camera sees, unmirrored.
@MainActor
protocol RemoteFrameSource: AnyObject {
    /// Nil when there's no picture now. `reason` explains a nil.
    func remoteFrame(maxWidth: CGFloat) async -> (image: CGImage?, reason: String?)
}

extension FakePreviewSource: RemoteFrameSource {
    /// The simulator's party scene, in the picture's shape.
    func remoteFrame(maxWidth: CGFloat) async -> (image: CGImage?, reason: String?) {
        guard activeSource != .none else { return (nil, RemoteLive.noCamera) }
        let aspect = framing?.contentAspect ?? 16.0 / 9.0
        let size = CGSize(width: maxWidth, height: (maxWidth / aspect).rounded())
        let time = Date().timeIntervalSinceReferenceDate
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            PartyScene.draw(in: context.cgContext, size: size, time: time)
        }
        return (image.cgImage, nil)
    }
}

extension HDMIPreviewSource: RemoteFrameSource {
    /// The Capture Card's next frame through the POC's sampler, or the USB live view's latest picture.
    /// The caller never asks during a GIF Session, whose capture uses the same sampler.
    func remoteFrame(maxWidth: CGFloat) async -> (image: CGImage?, reason: String?) {
        switch activeSource {
        case .captureCard:
            let image = await RemoteFrameSampler.next(from: hdmi, maxWidth: maxWidth)
            return (image, image == nil ? RemoteLive.noCamera : nil)
        case .usbLiveView:
            guard let image = camera.liveView?.cgImage else { return (nil, RemoteLive.noCamera) }
            return (RemoteLive.downscale(image, maxWidth: maxWidth), nil)
        case .fallbackCamera:
            return (nil, RemoteLive.frontCamera)
        case .none:
            return (nil, RemoteLive.noCamera)
        }
    }
}

extension SwitchingPreviewSource: RemoteFrameSource {
    func remoteFrame(maxWidth: CGFloat) async -> (image: CGImage?, reason: String?) {
        if activeSource == .fallbackCamera { return (nil, RemoteLive.frontCamera) }
        guard let base = base as? RemoteFrameSource else { return (nil, RemoteLive.noCamera) }
        return await base.remoteFrame(maxWidth: maxWidth)
    }
}

extension GuestbookPreviewSource: RemoteFrameSource {
    func remoteFrame(maxWidth: CGFloat) async -> (image: CGImage?, reason: String?) {
        if activeSource == .fallbackCamera { return (nil, RemoteLive.frontCamera) }
        guard let base = base as? RemoteFrameSource else { return (nil, RemoteLive.noCamera) }
        return await base.remoteFrame(maxWidth: maxWidth)
    }
}

/// Borrows `HDMICapture.sampleFrames` (which the POC already offers for GIFs) for one frame.
enum RemoteFrameSampler {
    /// One resume, from whichever comes first: the sampler's frame or the timeout.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<CGImage?, Never>?
        init(_ continuation: CheckedContinuation<CGImage?, Never>) { self.continuation = continuation }
        func resume(_ image: CGImage?) {
            lock.lock()
            let taken = continuation
            continuation = nil
            lock.unlock()
            taken?.resume(returning: image)
        }
    }

    @MainActor
    static func next(from hdmi: HDMICapture, maxWidth: CGFloat) async -> CGImage? {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            // A short window: the sampler ends by itself, so it's free again for a GIF right after.
            hdmi.sampleFrames(duration: 0.3, fps: 30, maxWidth: maxWidth) { once.resume($0) }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                once.resume(nil)
            }
        }
    }
}
