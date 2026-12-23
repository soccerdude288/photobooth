import CoreGraphics

/// What a live preview shows, so the frame mask can say where a Shot's crop lands on screen.
///
/// A preview fills its view (aspect fill) with a picture of `contentAspect`. The camera's Shot, of
/// `shotAspect`, sits inside that picture: `.fit` is the whole Shot visible, with bars where the
/// picture is wider or taller than the Shot; `.fill` is the Shot covering the whole picture, with
/// the Shot's overflow cropped away.
struct PreviewFraming: Equatable, Sendable {
    enum ShotPlacement: Sendable { case fit, fill }

    /// Width over height of the picture the preview draws, before the view's aspect fill crops it.
    var contentAspect: CGFloat
    /// Width over height of a Shot from the camera this preview comes from.
    var shotAspect: CGFloat
    var shotPlacement: ShotPlacement = .fit
    /// The preview is mirrored like a selfie camera (Shots and the frozen Shot are not).
    var isMirrored = true
    /// The picture turns with the device (its own front camera), so it's portrait in an upright booth.
    /// The Main Camera's stays landscape however the device stands.
    var turnsWithDevice = false

    /// The Capture Card: the A7 III's HDMI frame is 16:9 and the Shots are 3:2.
    ///
    /// Assumes the HDMI frame shows the whole 3:2 image with bars at the sides (`.fit`). If the kit
    /// instead crops the 3:2 image to 16:9, change this to `.fill`; `countdown-frame-mask` 03 checks.
    static let captureCard = PreviewFraming(contentAspect: 16.0 / 9.0, shotAspect: 3.0 / 2.0)
    /// The Main Camera's USB live view is the 3:2 sensor frame.
    static let usbLiveView = PreviewFraming(contentAspect: 3.0 / 2.0, shotAspect: 3.0 / 2.0)
    /// The front camera: `.photo` preset, 4:3 video and 4:3 photos.
    static let frontCamera = PreviewFraming(contentAspect: 4.0 / 3.0, shotAspect: 4.0 / 3.0, turnsWithDevice: true)

    /// This framing in a window that is upright or not: a front camera's is as tall as it was wide.
    func turned(portrait: Bool) -> PreviewFraming {
        guard turnsWithDevice, portrait, contentAspect > 1 else { return self }
        var turned = self
        turned.contentAspect = 1 / contentAspect
        turned.shotAspect = 1 / shotAspect
        return turned
    }

    /// A Shot that has already downloaded, aspect-filling the view and not mirrored.
    static func frozenShot(aspect: CGFloat) -> PreviewFraming {
        PreviewFraming(contentAspect: aspect, shotAspect: aspect, shotPlacement: .fit, isMirrored: false)
    }
}
