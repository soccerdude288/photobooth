import ImageIO
import UIKit

/// Exactly what Ask the assistant sends, built before anything goes so the confirmation
/// sheet lists the same items the request carries: the original logo, the lab's rendered versions, and
/// the backdrops whose source may be sent (From Photos, a venue test shot, a built-in sample). The
/// Event's Shots (guests) are never in it. Every image is downscaled first, to keep the cost down.
struct LogoCritiquePayload {
    enum Kind: Equatable {
        case logo
        case version(LogoTreatment)
        case backdrop(LogoBackdrop.Source)
    }

    struct Item: Identifiable {
        let id: String
        let kind: Kind
        /// "The logo", a version's name or a backdrop's name.
        let title: String
        /// Where it came from, in plain words.
        let origin: String
        /// What the model reads just before the image.
        let label: String
        let image: AssistantImageInput
        /// The same pixels, for the sheet.
        let preview: UIImage
    }

    /// Long edge, px, of the logo and the photos; versions are smaller, as they are many.
    nonisolated static let maxPixel = 768
    nonisolated static let versionPixel = 384
    nonisolated static let maxVersions = 6
    nonisolated static let maxBackdrops = 6
    nonisolated static let jpegQuality = 0.8

    let items: [Item]
    /// The Event's Shots on the backdrop strip, which are not sent.
    let withheldShots: Int
    /// The context sent before the images: the Event's Look, the places and the lab's own scores.
    let context: String

    var logo: Item? { items.first { $0.kind == .logo } }
    var versions: [Item] { items.filter { if case .version = $0.kind { true } else { false } } }
    var backdrops: [Item] { items.filter { if case .backdrop = $0.kind { true } else { false } } }
    var images: [AssistantImageInput] { items.map(\.image) }

    /// The message's parts: the context, then each image after its label.
    var parts: [AssistantContentPart] {
        [.text(context)] + items.flatMap { [AssistantContentPart.text($0.label), .image($0.image)] }
    }

    /// Whether a backdrop from `source` may be sent. The Event's Shots are guests: never.
    nonisolated static func maySend(_ source: LogoBackdrop.Source) -> Bool {
        switch source {
        case .fromPhotos, .venueTestShot, .sample: true
        case .eventShot: false
        }
    }

    /// Builds the payload. Heavy (downscaling and encoding): call off the main actor.
    /// - Parameters:
    ///   - versions: the rendered versions, best first; the first `maxVersions` are sent.
    ///   - backdrops: every backdrop on the strip; only those `maySend` allows are sent, the first `maxBackdrops`.
    ///   - context: what the model reads first (`LogoCritiquePayload.context`).
    nonisolated static func make(original: UIImage, versions: [(LogoTreatment, UIImage)], backdrops: [LogoBackdrop],
                                 context: String) -> LogoCritiquePayload {
        var items: [Item] = []
        var number = 0
        func nextLabel(_ text: String) -> String {
            number += 1
            return "Image \(number): \(text)"
        }

        if let (png, preview) = encodePNG(original, maxPixel: maxPixel) {
            items.append(Item(id: "logo", kind: .logo, title: "The logo", origin: "As imported",
                              label: nextLabel("the original logo, as imported (transparent background)."),
                              image: .png(png), preview: preview))
        }
        for (index, (treatment, image)) in versions.prefix(maxVersions).enumerated() {
            guard let (png, preview) = encodePNG(image, maxPixel: versionPixel) else { continue }
            let name = LogoLabWording.name(treatment)
            items.append(Item(id: "version-\(index)", kind: .version(treatment), title: name, origin: "A version the lab drew",
                              label: nextLabel("version \"\(name)\" (\(describe(treatment))), on a transparent background."),
                              image: .png(png), preview: preview))
        }
        let sendable = backdrops.filter { maySend($0.source) }
        for backdrop in sendable.prefix(maxBackdrops) {
            guard let (jpeg, preview) = encodeJPEG(backdrop.image, maxPixel: maxPixel) else { continue }
            let origin = sourceName(backdrop.source)
            items.append(Item(id: "backdrop-\(backdrop.id)", kind: .backdrop(backdrop.source), title: backdrop.name, origin: origin,
                              label: nextLabel("a backdrop the logo may be drawn over: \(backdrop.name) (\(origin.lowercased()))."),
                              image: .jpeg(jpeg), preview: preview))
        }
        let withheld = backdrops.filter { !maySend($0.source) }.count
        return LogoCritiquePayload(items: items, withheldShots: withheld, context: context)
    }

    /// The opening text: the Event's Look, which places the Layout draws the logo at, and what the lab's
    /// own check measured for each version (its worst background counts).
    nonisolated static func context(eventName: String, lookName: String, places: [LogoPlace],
                                    scores: [LogoPlace: [LogoSuggestion.Score]], versions: [LogoTreatment]) -> String {
        var lines = ["The Event: \"\(eventName.isEmpty ? "Untitled" : eventName)\", in the \(lookName) Look."]
        let used = places.map { LogoLabWording.shortName($0) }
        lines.append(used.isEmpty ? "The Layout draws the logo nowhere yet." : "The logo is drawn at \(used.joined(separator: ", ")).")
        if !versions.isEmpty {
            lines.append("The app's contrast check (0 lost, 1 stands out; the hardest background counts):")
            for treatment in versions {
                let measured = places.compactMap { place -> String? in
                    guard let score = scores[place]?.first(where: { $0.treatment == treatment }) else { return nil }
                    return "\(LogoLabWording.shortName(place)) \(String(format: "%.2f", score.score)) (\(score.verdict.title.lowercased()))"
                }
                guard !measured.isEmpty else { continue }
                lines.append("- \(LogoLabWording.name(treatment)): \(measured.joined(separator: "; ")).")
            }
        }
        lines.append("Suggest a treatment for every place and a default with \(LogoTreatmentTool.name).")
        return lines.joined(separator: "\n")
    }

    /// A treatment in the tool's own terms, so the model can name it back.
    nonisolated static func describe(_ t: LogoTreatment) -> String {
        let colour: String
        switch t.colour {
        case .original: colour = "original"
        case .ivory: colour = "ivory"
        case .white: colour = "white"
        case .black: colour = "black"
        case .ink: colour = "ink"
        case .accent: colour = "accent"
        case .custom(let hex): colour = "custom \(hex)"
        }
        let backing: String
        switch t.backing {
        case .none: backing = "none"
        case .shadow: backing = "shadow"
        case .disc(let tone): backing = "disc_\(tone.rawValue)"
        case .plate(let tone): backing = "plate_\(tone.rawValue)"
        case .halo: backing = "halo"
        }
        var parts = ["colour \(colour)", "backing \(backing)"]
        if t.clean.removeBackground { parts.append("remove_background") }
        if t.clean.clearHaze { parts.append("clear_haze") }
        if t.clean.trim { parts.append("trim") }
        return parts.joined(separator: ", ")
    }

    nonisolated static func sourceName(_ source: LogoBackdrop.Source) -> String {
        switch source {
        case .eventShot: "This Event"
        case .fromPhotos: "Added from Photos"
        case .venueTestShot: "Venue test shot"
        case .sample: "Built-in"
        }
    }

    // MARK: Encoding

    nonisolated private static func scaled(_ image: CGImage, maxPixel: Int, opaque: Bool) -> UIImage {
        let longest = CGFloat(max(image.width, image.height))
        let scale = min(1, CGFloat(maxPixel) / max(longest, 1))
        let size = CGSize(width: max(1, (CGFloat(image.width) * scale).rounded()), height: max(1, (CGFloat(image.height) * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    nonisolated private static func encodePNG(_ image: UIImage, maxPixel: Int) -> (Data, UIImage)? {
        guard let cg = image.cgImage ?? LogoBitmap(image)?.image().cgImage else { return nil }
        let small = scaled(cg, maxPixel: maxPixel, opaque: false)
        guard let png = small.pngData() else { return nil }
        return (png, small)
    }

    nonisolated private static func encodeJPEG(_ image: CGImage, maxPixel: Int) -> (Data, UIImage)? {
        let small = scaled(image, maxPixel: maxPixel, opaque: true)
        guard let cg = small.cgImage, let jpeg = LogoBackdropImage.jpeg(cg, quality: jpegQuality) else { return nil }
        return (jpeg, small)
    }
}
