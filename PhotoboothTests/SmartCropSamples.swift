import UIKit
@testable import PhotoboothPOC

/// Sample Shots for smart crop, made from the bundled `LayoutSample` photo (three guests against a
/// curtain) and drawn shapes. No downloads.
enum SmartCropSamples {
    static let shotSize = CGSize(width: 1500, height: 1000)
    /// The curtain's colour in `LayoutSample`.
    static let wall = UIColor(red: 0.89, green: 0.86, blue: 0.81, alpha: 1)

    static var layoutSample: UIImage { UIImage(named: "LayoutSample")! }

    /// Where the guest stands in `offCentrePerson` (a fraction of the Shot, top-left origin).
    static let personRect = CGRect(x: 0.03, y: 0.12, width: 0.3, height: 0.88)

    /// One guest (the man on the left of `LayoutSample`) standing at the left of a plain wall, 3:2.
    static var offCentrePerson: UIImage {
        render { context in
            wall.setFill()
            context.fill(CGRect(origin: .zero, size: shotSize))
            let sample = layoutSample
            // The man: x 0–700, y 80–1024 of the 1536×1024 sample.
            let crop = CGRect(x: 0, y: 80, width: 700, height: 944)
            guard let cg = sample.cgImage?.cropping(to: crop) else { return }
            let target = CGRect(x: personRect.minX * shotSize.width, y: personRect.minY * shotSize.height,
                                width: personRect.width * shotSize.width, height: personRect.height * shotSize.height)
            UIImage(cgImage: cg).draw(in: target)
        }
    }

    /// The same guest at the right of the wall.
    static var offCentrePersonRight: UIImage {
        render { context in
            context.cgContext.translateBy(x: shotSize.width, y: 0)
            context.cgContext.scaleBy(x: -1, y: 1)
            offCentrePerson.draw(in: CGRect(origin: .zero, size: shotSize))
        }
    }

    /// A plain wall: nothing to look at.
    static var emptyWall: UIImage {
        render { context in
            wall.setFill()
            context.fill(CGRect(origin: .zero, size: shotSize))
        }
    }

    /// A bright subject drawn off-centre on a flat dark ground (deterministic, no photo).
    static var brightSubject: UIImage {
        render { context in
            UIColor(white: 0.12, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: shotSize))
            UIColor(red: 1, green: 0.55, blue: 0.1, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 1080, y: 300, width: 300, height: 420))
        }
    }

    static func render(_ draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: shotSize, format: format).image(actions: draw)
    }
}
