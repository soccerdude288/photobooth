import CoreGraphics
import Foundation
import ImageIO
import UIKit
import Vision

/// A rectangle in a Shot as fractions of its width and height (0...1, origin top-left), in the Shot
/// the way it is shown (EXIF orientation applied). The same at any size the Shot is drawn from: the
/// camera's file, an Original Shot at Large or Print, or the Session's 1600 px thumbnail.
struct NormalisedRect: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// Vision's normalised rect, whose origin is bottom-left.
    init(vision rect: CGRect) {
        self.init(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// This rect in a Shot `size` big.
    func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
    }
}

/// A Shot's focus: the part of it that matters when it is cropped to fit a slot, from Apple's
/// attention-based saliency (it works with masks and props, where face and body detection miss).
/// Computed once per Shot from its thumbnail and stored with it (`Shot.focus`, `OriginalShot.focus`),
/// so every render of the Shot crops it the same way.
enum ShotFocus {
    /// Salient objects below this confidence are ignored.
    static let minimumConfidence: Float = 0.5
    /// A focus covering nearly the whole Shot says nothing a centre crop doesn't.
    static let maximumArea: Double = 0.9

    /// The union of the Shot's confident salient objects; nil when saliency is weak or empty (the
    /// Shot is then centre-cropped). Runs off the main actor.
    ///
    /// Vision's saliency doesn't run in a simulator ("Failed to create espresso context"; forced onto
    /// the CPU it returns the same box for every image), so there every Shot gets nil and is
    /// centre-cropped. Simulator tests inject a focus instead (`SessionFlow.shotFocus`).
    static func compute(_ image: UIImage) async -> NormalisedRect? {
        guard let cgImage = image.cgImage else { return nil }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        let box = UncheckedBox(cgImage)
        return await Task.detached(priority: .utility) {
            focus(of: salientObjects(in: box.value, orientation: orientation))
        }.value
    }

    /// One salient object Vision found: where (top-left origin) and how sure.
    struct SalientObject: Equatable, Sendable {
        var rect: NormalisedRect
        var confidence: Float
    }

    /// The attention-based salient objects in `image`; none if Vision fails.
    static func salientObjects(in image: CGImage, orientation: CGImagePropertyOrientation = .up) -> [SalientObject] {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results?.first?.salientObjects ?? []).map {
            SalientObject(rect: NormalisedRect(vision: $0.boundingBox), confidence: $0.confidence)
        }
    }

    /// The union of `objects` at or above `minimumConfidence`, clamped to the Shot; nil when there
    /// are none, or the union is empty or covers nearly everything.
    static func focus(of objects: [SalientObject]) -> NormalisedRect? {
        let union = objects.filter { $0.confidence >= minimumConfidence }
            .map(\.rect.cgRect)
            .reduce(CGRect.null) { $0.union($1) }
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !union.isNull, union.width > 0, union.height > 0,
              Double(union.width * union.height) < maximumArea else { return nil }
        return NormalisedRect(union)
    }
}

/// Where a Shot is cropped to fill a slot: aspect-fill's scale (never zoomed further), panned to
/// keep its focus in frame.
enum SmartCrop {
    /// The part of a Shot `shotSize` big that fills `photoRect`, in the Shot's own coordinates. Its
    /// scale is aspect-fill's; it is centred on `focus` (on its centre when the focus is bigger than
    /// the crop) and kept inside the Shot. With no focus it is the centre crop.
    static func rect(shotSize: CGSize, photoRect: CGRect, focus: NormalisedRect?) -> CGRect {
        guard shotSize.width > 0, shotSize.height > 0, photoRect.width > 0, photoRect.height > 0 else {
            return CGRect(origin: .zero, size: shotSize)
        }
        let fill = max(photoRect.width / shotSize.width, photoRect.height / shotSize.height)
        let size = CGSize(width: min(photoRect.width / fill, shotSize.width), height: min(photoRect.height / fill, shotSize.height))
        let centre = focus.map { CGPoint(x: $0.rect(in: shotSize).midX, y: $0.rect(in: shotSize).midY) }
            ?? CGPoint(x: shotSize.width / 2, y: shotSize.height / 2)
        let x = min(max(centre.x - size.width / 2, 0), shotSize.width - size.width)
        let y = min(max(centre.y - size.height / 2, 0), shotSize.height - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
