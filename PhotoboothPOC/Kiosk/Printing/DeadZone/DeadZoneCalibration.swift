import Foundation
import UIKit

/// The calibration test: a portrait 4×6 with a millimetre ruler running in from every edge and each edge named,
/// so the Operator can see which edge the dead band is on and how wide it is. It prints whole, never fitted
/// (`PrintImage.sheetJPEG`), through the Print Queue as a Test Print.
enum DeadZoneCalibration {
    static let layoutID = "deadZoneCalibration"
    static let layoutName = "Dead zone calibration"
    /// The rulers run this far in from each edge.
    static let rulerMM = 20

    /// Draws the sheet. `current` is printed in the middle so the sheet says what it was checked against.
    static func image(current: PrintDeadZone, date: Date = Date()) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let size = DeadZoneSheet.size
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            // Light 5 mm bands from each edge, so a blank band's width reads even between the rulers.
            for edge in PrintDeadZone.Edge.allCases { drawShading(edge, size: size, in: cg) }
            for edge in PrintDeadZone.Edge.allCases {
                // Side rulers sit between the end rulers' reach, so none cross in the corners.
                let fractions: [CGFloat] = edge == .top || edge == .bottom ? [0.25, 0.5, 0.75] : [0.3, 0.5, 0.7]
                for fraction in fractions { drawRuler(edge, at: fraction, size: size, in: cg) }
                drawEdgeName(edge, size: size, in: cg)
            }
            drawCutLine(size: size, in: cg)
            drawInstructions(current: current, date: date, size: size)
        }
    }

    static func jpeg(current: PrintDeadZone, date: Date = Date()) -> Data? {
        image(current: current, date: date).jpegData(compressionQuality: 0.95)
    }

    // MARK: - Drawing

    private static let ppmm = PrintDeadZone.pixelsPerMM

    /// Unit vector pointing into the sheet from `edge`, and the start of a ruler `fraction` along it.
    private static func geometry(_ edge: PrintDeadZone.Edge, fraction: CGFloat, size: CGSize) -> (origin: CGPoint, inward: CGVector, along: CGVector) {
        switch edge {
        case .top: return (CGPoint(x: size.width * fraction, y: 0), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0))
        case .bottom: return (CGPoint(x: size.width * fraction, y: size.height), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0))
        case .left: return (CGPoint(x: 0, y: size.height * fraction), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1))
        case .right: return (CGPoint(x: size.width, y: size.height * fraction), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1))
        }
    }

    private static func drawShading(_ edge: PrintDeadZone.Edge, size: CGSize, in cg: CGContext) {
        for step in stride(from: 0, to: rulerMM, by: 5) where (step / 5).isMultiple(of: 2) {
            let a = CGFloat(step) * ppmm, w = 5 * ppmm
            let rect: CGRect = switch edge {
            case .top: CGRect(x: 0, y: a, width: size.width, height: w)
            case .bottom: CGRect(x: 0, y: size.height - a - w, width: size.width, height: w)
            case .left: CGRect(x: a, y: 0, width: w, height: size.height)
            case .right: CGRect(x: size.width - a - w, y: 0, width: w, height: size.height)
            }
            UIColor(white: 0.93, alpha: 1).setFill()
            cg.fill(rect)
        }
    }

    private static func drawRuler(_ edge: PrintDeadZone.Edge, at fraction: CGFloat, size: CGSize, in cg: CGContext) {
        let (origin, inward, along) = geometry(edge, fraction: fraction, size: size)
        func point(_ mm: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + inward.dx * mm * ppmm + along.dx * side, y: origin.y + inward.dy * mm * ppmm + along.dy * side)
        }
        UIColor.black.setStroke()
        cg.setLineWidth(2)
        cg.move(to: point(0, 0)); cg.addLine(to: point(CGFloat(rulerMM), 0)); cg.strokePath()
        for halfMM in stride(from: 0, through: rulerMM * 2, by: 1) {
            let mm = CGFloat(halfMM) / 2
            let isWhole = halfMM.isMultiple(of: 2), isFive = halfMM.isMultiple(of: 10)
            let length: CGFloat = isFive ? 44 : isWhole ? 26 : 12
            cg.setLineWidth(isFive ? 3 : isWhole ? 2 : 1)
            cg.move(to: point(mm, -length)); cg.addLine(to: point(mm, length)); cg.strokePath()
            if isFive, halfMM > 0 {
                let label = "\(Int(mm))" as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold),
                                                                 .foregroundColor: UIColor.black]
                let text = label.size(withAttributes: attributes)
                let at = point(mm, 50 + text.width / 2)
                label.draw(at: CGPoint(x: at.x - text.width / 2, y: at.y - text.height / 2), withAttributes: attributes)
            }
        }
    }

    /// Each edge's name runs along it, just inside the rulers, reading upright from that edge.
    private static func drawEdgeName(_ edge: PrintDeadZone.Edge, size: CGSize, in cg: CGContext) {
        let name = "\(edge.displayName.uppercased()) EDGE" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 40, weight: .heavy),
                                                         .foregroundColor: UIColor.systemRed]
        let text = name.size(withAttributes: attributes)
        let inset = CGFloat(rulerMM + 5) * ppmm
        let (center, angle): (CGPoint, CGFloat) = switch edge {
        case .top: (CGPoint(x: size.width * 0.375, y: inset), 0)
        case .bottom: (CGPoint(x: size.width * 0.375, y: size.height - inset), 0)
        case .left: (CGPoint(x: inset, y: size.height * 0.4), -.pi / 2)
        case .right: (CGPoint(x: size.width - inset, y: size.height * 0.4), .pi / 2)
        }
        cg.saveGState()
        cg.translateBy(x: center.x, y: center.y)
        cg.rotate(by: angle)
        name.draw(at: CGPoint(x: -text.width / 2, y: -text.height / 2), withAttributes: attributes)
        cg.restoreGState()
    }

    private static func drawCutLine(size: CGSize, in cg: CGContext) {
        let x = size.width / 2, inset = CGFloat(rulerMM + 10) * ppmm
        UIColor.systemBlue.setStroke()
        cg.setLineWidth(3)
        cg.setLineDash(phase: 0, lengths: [24, 16])
        cg.move(to: CGPoint(x: x, y: inset)); cg.addLine(to: CGPoint(x: x, y: size.height - inset)); cg.strokePath()
        cg.setLineDash(phase: 0, lengths: [])
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                                                         .foregroundColor: UIColor.systemBlue]
        // Above the instructions, which cover the middle of the line.
        ("2×6 strip 1" as NSString).draw(at: CGPoint(x: x - 200, y: size.height * 0.44), withAttributes: attributes)
        ("2×6 strip 2" as NSString).draw(at: CGPoint(x: x + 30, y: size.height * 0.44), withAttributes: attributes)
        ("cut" as NSString).draw(at: CGPoint(x: x + 12, y: inset + 8), withAttributes: attributes)
    }

    private static func drawInstructions(current: PrintDeadZone, date: Date, size: CGSize) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 6
        let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 46, weight: .bold), .paragraphStyle: paragraph]
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 25), .paragraphStyle: paragraph,
                                                   .foregroundColor: UIColor.darkGray]
        let text = NSMutableAttributedString(string: "Dead zone calibration\n", attributes: title)
        text.append(NSAttributedString(string: """
            Hold this sheet so the words read upright.
            Find each edge where the ruler is missing.
            The first number you can read there
            is about that band's width in mm.

            Set each edge's width in
            Printer settings → Print head dead zone.

            Ticks every 5, 1 and 0.5 mm; grey bands 5 mm wide.

            Workaround when printed: \(current.isEnabled ? current.summary : "off")
            \(date.formatted(date: .abbreviated, time: .shortened))
            """, attributes: body))
        let inset = CGFloat(rulerMM + 10) * ppmm
        let box = CGRect(x: inset, y: size.height * 0.47, width: size.width - inset * 2, height: size.height * 0.34)
        UIColor.white.setFill()
        UIRectFill(box.insetBy(dx: -10, dy: -10))
        text.draw(in: box)
    }
}
