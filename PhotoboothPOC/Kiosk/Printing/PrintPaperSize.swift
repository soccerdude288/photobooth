import CoreGraphics
import Foundation
import UIKit

/// A physical paper size a printer can print on, stored in portrait (short edge × long edge).
///
/// Discovered from an IPP printer's `Get-Printer-Attributes` (`media-ready`, `media-supported`,
/// `media-col-ready`, `media-col-database`), learned from AirPrint's `UIPrintPaper` list, or
/// configured on a fake printer for tests.
struct PrintPaperSize: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier for SwiftUI pickers and deduplication.
    let id: String
    /// Short Operator-facing label, e.g. "4×6", "5×7", "6×8", "Letter", "A4".
    let displayName: String
    /// Short edge in hundredths of a millimetre (IPP units, e.g. 10160 for 4 in).
    let widthMM100: Int
    /// Long edge in hundredths of a millimetre (IPP units, e.g. 15240 for 6 in).
    let heightMM100: Int
    /// The printer's own IPP `media` keyword when it expects a name (such as DNP Gutenprint's
    /// `om_w288h432_104.99x162.56mm`). Nil when the job sends a `media-col` size instead.
    var mediaName: String?
    /// Whether the printer currently reports this media as loaded (`media-ready` / `media-col-ready`).
    var isReady: Bool
    /// Whether the printer supports borderless (zero-margin) printing on this size.
    var borderless: Bool

    init(id: String? = nil, displayName: String? = nil, widthMM100: Int, heightMM100: Int,
         mediaName: String? = nil, isReady: Bool = false, borderless: Bool = true) {
        let short = max(100, min(widthMM100, heightMM100))
        let long = max(short, max(widthMM100, heightMM100))
        self.widthMM100 = short
        self.heightMM100 = long
        self.displayName = displayName ?? Self.formatName(widthMM100: short, heightMM100: long)
        self.mediaName = mediaName
        self.isReady = isReady
        self.borderless = borderless
        self.id = id ?? mediaName ?? "\(short)x\(long)"
    }

    // MARK: - Standard sizes

    static let fourBySix = PrintPaperSize(id: "4x6", displayName: "4×6", widthMM100: 10160, heightMM100: 15240)
    static let fiveBySeven = PrintPaperSize(id: "5x7", displayName: "5×7", widthMM100: 12700, heightMM100: 17780)
    static let sixByEight = PrintPaperSize(id: "6x8", displayName: "6×8", widthMM100: 15240, heightMM100: 20320)
    static let eightByTen = PrintPaperSize(id: "8x10", displayName: "8×10", widthMM100: 20320, heightMM100: 25400)
    static let letter = PrintPaperSize(id: "letter", displayName: "Letter", widthMM100: 21590, heightMM100: 27940)

    /// Fallback choices when an AirPrint printer hasn't reported its `UIPrintPaper` list yet.
    static let airPrintFallback: [PrintPaperSize] = [.fourBySix, .fiveBySeven, .sixByEight, .eightByTen, .letter]

    // MARK: - Geometry

    /// Portrait aspect ratio (width / height, <= 1).
    var portraitAspect: CGFloat { CGFloat(widthMM100) / CGFloat(heightMM100) }

    /// Whether the paper is square (portrait and landscape are the same).
    var isSquare: Bool { abs(widthMM100 - heightMM100) <= 100 }

    /// Size in points (72 pt/in) for AirPrint's `UIPrintPaper` matching.
    var pointsSize: CGSize {
        CGSize(width: Double(widthMM100) / 2540.0 * 72.0,
               height: Double(heightMM100) / 2540.0 * 72.0)
    }

    /// Portrait sheet pixel dimensions at 300 DPI, capped at 3600 px on the long edge to keep
    /// memory bounded for large formats while preserving exact aspect ratio.
    var portraitPixelSize: CGSize {
        let rawW = Double(widthMM100) / 2540.0 * 300.0
        let rawH = Double(heightMM100) / 2540.0 * 300.0
        let maxSide = 3600.0
        let scale = rawH > maxSide ? maxSide / rawH : 1.0
        return CGSize(width: max(1, (rawW * scale).rounded()),
                      height: max(1, (rawH * scale).rounded()))
    }

    /// Whether this size matches standard 4×6 photo paper (including Selphy postcard / metric 4×6).
    var isFourBySixClass: Bool {
        let size = ippMediaSize
        return IPPJobTicket.MediaSize.preferred.contains { size.matches($0) }
    }

    var ippMediaSize: IPPJobTicket.MediaSize {
        IPPJobTicket.MediaSize(x: widthMM100, y: heightMM100)
    }

    func matchesDimensions(_ other: PrintPaperSize, tolerance: Int = 200) -> Bool {
        abs(widthMM100 - other.widthMM100) <= tolerance && abs(heightMM100 - other.heightMM100) <= tolerance
    }

    // MARK: - AirPrint discovery

    /// Converts iOS's `UIPrintPaper` entries (reported during `choosePaper`) into deduplicated paper sizes.
    static func fromAirPrintPapers(_ papers: [(size: CGSize, printable: CGRect)]) -> [PrintPaperSize] {
        var result: [PrintPaperSize] = []
        for paper in papers {
            guard paper.size.width > 20, paper.size.height > 20 else { continue }
            let shortPt = min(paper.size.width, paper.size.height)
            let longPt = max(paper.size.width, paper.size.height)
            let w = Int((shortPt / 72.0 * 2540.0).rounded())
            let h = Int((longPt / 72.0 * 2540.0).rounded())
            let borderless = paper.printable.insetBy(dx: -0.5, dy: -0.5)
                .contains(CGRect(origin: .zero, size: paper.size))
            let candidate = PrintPaperSize(widthMM100: w, heightMM100: h, isReady: true, borderless: borderless)
            merge(candidate, into: &result)
        }
        return sort(result, defaultSize: nil)
    }

    // MARK: - IPP discovery

    /// Extracts every discrete printable paper size an IPP printer advertises in its
    /// `Get-Printer-Attributes` reply. Returns `[.fourBySix]` when the printer lists no sizes.
    static func supported(from reply: IPPMessage) -> [PrintPaperSize] {
        let texts = { (name: String) in reply.values(name).compactMap(\.text) }
        let collections = { (name: String) -> [[IPPAttribute]] in
            reply.values(name).compactMap {
                if case .collection(let members) = $0 { return members }
                return nil
            }
        }
        let zeroMarginsSupported: [Bool?] = ["top", "bottom", "left", "right"].map { side in
            let values = reply.values("media-\(side)-margin-supported").compactMap(\.int)
            return values.isEmpty ? nil : values.contains(0)
        }
        return supported(mediaSupported: texts("media-supported"),
                         mediaReady: texts("media-ready"),
                         mediaDefault: texts("media-default").first,
                         mediaColDatabase: collections("media-col-database"),
                         mediaColReady: collections("media-col-ready"),
                         zeroMarginsSupported: zeroMarginsSupported,
                         isGutenprintDNP: IPPJobTicket.isGutenprintDNP(reply))
    }

    static func supported(mediaSupported: [String], mediaReady: [String], mediaDefault: String?,
                          mediaColDatabase: [[IPPAttribute]], mediaColReady: [[IPPAttribute]],
                          zeroMarginsSupported: [Bool?], isGutenprintDNP: Bool = false) -> [PrintPaperSize] {
        let zeroEverySide = zeroMarginsSupported.allSatisfy { $0 ?? true }
        let allCols = mediaColReady + mediaColDatabase

        func supportsBorderless(for size: IPPJobTicket.MediaSize) -> Bool {
            if zeroEverySide { return true }
            return allCols.contains { members in
                guard let entry = IPPJobTicket.size(in: members), entry.matches(size) else { return false }
                let margins = ["media-top-margin", "media-bottom-margin", "media-left-margin", "media-right-margin"]
                    .compactMap { name in members.first { $0.name == name }?.values.first?.int }
                return margins.count == 4 && margins.allSatisfy { $0 == 0 }
            }
        }

        var result: [PrintPaperSize] = []

        // Ready entries first so loaded media gets priority on name & ready flag.
        for keyword in mediaReady {
            if let size = parseKeyword(keyword, isReady: true, borderlessLookup: supportsBorderless) {
                merge(size, into: &result)
            }
        }
        for members in mediaColReady {
            if let size = parseCollection(members, isReady: true, zeroEverySide: zeroEverySide) {
                merge(size, into: &result)
            }
        }
        for keyword in mediaSupported {
            if let size = parseKeyword(keyword, isReady: false, borderlessLookup: supportsBorderless) {
                merge(size, into: &result)
            }
        }
        for members in mediaColDatabase {
            if let size = parseCollection(members, isReady: false, zeroEverySide: zeroEverySide) {
                merge(size, into: &result)
            }
        }

        // A Gutenprint DNP queue that lists only custom_* bounds still prints 4×6 via w288h432.
        if result.isEmpty, isGutenprintDNP {
            return [PrintPaperSize(id: IPPJobTicket.cupsPhotoName, displayName: "4×6",
                                   widthMM100: 10160, heightMM100: 15240,
                                   mediaName: IPPJobTicket.cupsPhotoName, isReady: true, borderless: true)]
        }
        guard !result.isEmpty else { return [.fourBySix] }

        let defaultSize = mediaDefault.flatMap { parseKeyword($0, isReady: false, borderlessLookup: supportsBorderless) }
        return sort(result, defaultSize: defaultSize)
    }

    /// Parses one PWG media keyword into a `PrintPaperSize`, skipping range bounds (`custom_min_*`,
    /// `custom_max_*`, `roll_*`) and DNP cut-in-half strip variants (`-div2`, `-multicut`).
    private static func parseKeyword(_ keyword: String, isReady: Bool,
                                     borderlessLookup: (IPPJobTicket.MediaSize) -> Bool) -> PrintPaperSize? {
        let lower = keyword.lowercased()
        if lower.hasPrefix("custom_min") || lower.hasPrefix("custom_max")
            || lower.hasPrefix("roll_min") || lower.hasPrefix("roll_max") || lower.hasPrefix("roll_current") {
            return nil
        }
        let base = IPPJobTicket.mediaBaseName(keyword)
        let baseLower = base.lowercased()
        // Cut-in-half / multicut media is for Photo strips, not whole single-photo manual prints.
        if baseLower.contains("-div") || baseLower.contains("multicut") { return nil }

        // Gutenprint PPD point-dimension names (e.g. `w288h432` = 4×6, `w360h504` = 5×7, `w432h576` = 6×8).
        if let pts = parsePointDimensions(baseLower) {
            let w = Int((pts.width / 72.0 * 2540.0).rounded())
            let h = Int((pts.height / 72.0 * 2540.0).rounded())
            guard w >= 2000, h >= 2000 else { return nil }
            let size = IPPJobTicket.MediaSize(x: min(w, h), y: max(w, h))
            return PrintPaperSize(id: keyword, widthMM100: size.x, heightMM100: size.y,
                                  mediaName: keyword, isReady: isReady, borderless: borderlessLookup(size))
        }

        // Standard PWG self-describing media name (e.g. `na_index-4x6_4x6in`, `iso_a4_210x297mm`).
        guard let parsed = IPPJobTicket.size(named: keyword), parsed.x >= 2000, parsed.y >= 2000 else {
            return nil
        }
        return PrintPaperSize(id: keyword, widthMM100: parsed.x, heightMM100: parsed.y,
                              mediaName: nil, isReady: isReady, borderless: borderlessLookup(parsed))
    }

    private static func parseCollection(_ members: [IPPAttribute], isReady: Bool,
                                        zeroEverySide: Bool) -> PrintPaperSize? {
        guard let size = IPPJobTicket.size(in: members), size.x >= 2000, size.y >= 2000 else { return nil }
        let margins = ["media-top-margin", "media-bottom-margin", "media-left-margin", "media-right-margin"]
            .compactMap { name in members.first { $0.name == name }?.values.first?.int }
        let borderless = margins.count == 4 ? margins.allSatisfy { $0 == 0 } : zeroEverySide
        return PrintPaperSize(widthMM100: size.x, heightMM100: size.y,
                              mediaName: nil, isReady: isReady, borderless: borderless)
    }

    /// Parses Gutenprint point names like `w288h432` into `(288, 432)`.
    private static func parsePointDimensions(_ base: String) -> CGSize? {
        guard base.hasPrefix("w"), let hIndex = base.firstIndex(of: "h") else { return nil }
        let wPart = base[base.index(after: base.startIndex)..<hIndex]
        let hPart = base[base.index(after: hIndex)...]
        guard !wPart.isEmpty, !hPart.isEmpty,
              let w = Double(wPart), let h = Double(hPart), w > 0, h > 0 else { return nil }
        return CGSize(width: min(w, h), height: max(w, h))
    }

    private static func merge(_ candidate: PrintPaperSize, into list: inout [PrintPaperSize]) {
        if let index = list.firstIndex(where: { $0.matchesDimensions(candidate) }) {
            var existing = list[index]
            existing.isReady = existing.isReady || candidate.isReady
            existing.borderless = existing.borderless || candidate.borderless
            if existing.mediaName == nil, let name = candidate.mediaName { existing.mediaName = name }
            list[index] = existing
        } else {
            list.append(candidate)
        }
    }

    private static func sort(_ sizes: [PrintPaperSize], defaultSize: PrintPaperSize?) -> [PrintPaperSize] {
        sizes.sorted { a, b in
            if a.isReady != b.isReady { return a.isReady }
            if let defaultSize {
                let aDef = a.matchesDimensions(defaultSize)
                let bDef = b.matchesDimensions(defaultSize)
                if aDef != bDef { return aDef }
            }
            if a.isFourBySixClass != b.isFourBySixClass { return a.isFourBySixClass }
            let areaA = a.widthMM100 * a.heightMM100
            let areaB = b.widthMM100 * b.heightMM100
            if areaA != areaB { return areaA < areaB }
            return a.displayName < b.displayName
        }
    }

    // MARK: - Formatting

    private struct KnownSize {
        let name: String
        let widthMM100: Int
        let heightMM100: Int
    }

    private static let knownSizes: [KnownSize] = [
        KnownSize(name: "2×3", widthMM100: 5400, heightMM100: 8600),
        KnownSize(name: "2×3", widthMM100: 5080, heightMM100: 7620),
        KnownSize(name: "3.5×5", widthMM100: 8890, heightMM100: 12700),
        KnownSize(name: "4×4", widthMM100: 10160, heightMM100: 10160),
        KnownSize(name: "4×6 Postcard", widthMM100: 10000, heightMM100: 14800),
        KnownSize(name: "4×6", widthMM100: 10160, heightMM100: 15240),
        KnownSize(name: "4×6", widthMM100: 10000, heightMM100: 15000),
        KnownSize(name: "A6", widthMM100: 10500, heightMM100: 14800),
        KnownSize(name: "5×5", widthMM100: 12700, heightMM100: 12700),
        KnownSize(name: "5×7", widthMM100: 12700, heightMM100: 17780),
        KnownSize(name: "6×6", widthMM100: 15240, heightMM100: 15240),
        KnownSize(name: "6×8", widthMM100: 15240, heightMM100: 20320),
        KnownSize(name: "6×9", widthMM100: 15240, heightMM100: 22860),
        KnownSize(name: "A5", widthMM100: 14800, heightMM100: 21000),
        KnownSize(name: "8×10", widthMM100: 20320, heightMM100: 25400),
        KnownSize(name: "8×12", widthMM100: 20320, heightMM100: 30480),
        KnownSize(name: "A4", widthMM100: 21000, heightMM100: 29700),
        KnownSize(name: "Letter", widthMM100: 21590, heightMM100: 27940),
        KnownSize(name: "Legal", widthMM100: 21590, heightMM100: 35560),
        KnownSize(name: "A3", widthMM100: 29700, heightMM100: 42000),
    ]

    static func formatName(widthMM100: Int, heightMM100: Int) -> String {
        let short = min(widthMM100, heightMM100)
        let long = max(widthMM100, heightMM100)
        if let known = knownSizes.first(where: { abs($0.widthMM100 - short) <= 150 && abs($0.heightMM100 - long) <= 150 }) {
            return known.name
        }
        let wIn = Double(short) / 2540.0
        let hIn = Double(long) / 2540.0
        if abs(wIn * 2 - (wIn * 2).rounded()) < 0.08, abs(hIn * 2 - (hIn * 2).rounded()) < 0.08 {
            return "\(trimZero(wIn))×\(trimZero(hIn))\""
        }
        let wMM = Int((Double(short) / 100.0).rounded())
        let hMM = Int((Double(long) / 100.0).rounded())
        return "\(wMM)×\(hMM) mm"
    }

    private static func trimZero(_ value: Double) -> String {
        let rounded = (value * 2).rounded() / 2
        if rounded == rounded.rounded() { return "\(Int(rounded))" }
        return String(format: "%.1f", rounded)
    }
}
