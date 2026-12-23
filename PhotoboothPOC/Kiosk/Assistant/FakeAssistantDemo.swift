import Foundation
import UIKit

extension FakeAssistantProvider {
    /// The scripted conversation behind `-fakeAssistant`: a question about the Event, a first
    /// Layout, then the same Layout with bigger photos, then a background image, a stub
    /// 1536×1024 PNG with a second one for Regenerate. Each Layout passes `LayoutValidator`, so no
    /// reply is spent on a repair (`DesignChatTests` checks it). Then two Overlays for the Event:
    /// a sage border with the Event's name, and a gold one with names. Their art comes
    /// from `imageResponder`, so it doesn't matter how many backgrounds were used before.
    static func designDemo() -> FakeAssistantProvider {
        let provider = FakeAssistantProvider(replies: [
            .text("A garden party, lovely! ", "How many photos should each print have, ", "and landscape or portrait?"),
            .events([.textDelta("Here's a first go: one big photo and two smaller ones, with the name below."),
                     .toolCall(AssistantToolCall(id: "demo_1", name: LayoutTool.name, arguments: DemoLayouts.first))]),
            .events([.textDelta("Done: the photos are bigger and the caption sits a little lower."),
                     .toolCall(AssistantToolCall(id: "demo_2", name: LayoutTool.name, arguments: DemoLayouts.bigger))]),
            .events([.textDelta("Here's a soft watercolour garden background. Use it if you like it."),
                     .toolCall(AssistantToolCall(id: "demo_3", name: ImageTool.name, arguments: DemoArtwork.backgroundArguments))]),
            .events([.textDelta("Here's an Overlay for the Event: a sage leaf border, with the Event's name in the caption."),
                     .toolCall(AssistantToolCall(id: "demo_4", name: OverlayTool.name, arguments: DemoArtwork.overlayArguments))]),
            .events([.textDelta("Here's a gold one with your names."),
                     .toolCall(AssistantToolCall(id: "demo_5", name: OverlayTool.name, arguments: DemoArtwork.goldOverlayArguments))]),
        ], images: [.success(DemoArtwork.background(tint: 0)), .success(DemoArtwork.background(tint: 1))])
        provider.fallback = .text("Tell me what to change, for example the colours or the photo sizes.")
        provider.imageResponder = { prompt in
            guard prompt.contains(OverlayTool.requirementsHeading) else { return nil }
            return DemoArtwork.overlay(gold: prompt.localizedCaseInsensitiveContains("gold"), portrait: prompt.contains("portrait, 2:3"))
        }
        // The Logo lab's Ask the assistant: always a valid pick.
        provider.responder = { tools in
            guard tools.contains(where: { $0.name == LogoTreatmentTool.name }) else { return nil }
            return .events([.toolCall(AssistantToolCall(id: "demo_logo", name: LogoTreatmentTool.name, arguments: DemoLogoPick.arguments))])
        }
        return provider
    }
}

/// `suggest_logo_treatment` arguments for the demo: valid for any logo (no disc or plate), with
/// versions the lab doesn't offer itself (an outline), so the pick shows as new candidates.
enum DemoLogoPick {
    static func treatment(colour: String, backing: String, reason: String) -> String {
        #"{"remove_background": false, "clear_haze": false, "trim": false, "colour": "\#(colour)", "custom_colour": null, "#
            + #""backing": "\#(backing)", "reason": "\#(reason)"}"#
    }

    static let arguments: String = "{"
        + #""corner": "# + treatment(colour: "white", backing: "halo", reason: "A white mark with an outline holds up over both dark and bright photos.") + ", "
        + #""paper": "# + treatment(colour: "original", backing: "none", reason: "The original colour already stands out on the cream paper.") + ", "
        + #""start": "# + treatment(colour: "ivory", backing: "none", reason: "Ivory reads clearly on the dark start screen.") + ", "
        + #""thank_you": "# + treatment(colour: "ivory", backing: "halo", reason: "The outline keeps it clear over the blurred camera view.") + ", "
        + #""default": "# + treatment(colour: "ivory", backing: "none", reason: "Ivory reads well in most places and stays close to the original.")
        + "}"
}

/// `create_layout` arguments for the demo, as the model would send them (1800×1200 landscape, so a
/// 3:2 photo is as many canvas fractions wide as it is tall).
enum DemoLayouts {
    static let first = """
    {"name": "Garden party", "orientation": "landscape", "background_color": "#F4EFE6",
     "slots": [
       {"rect": {"x": 0.05, "y": 0.06, "width": 0.55, "height": 0.55}, "shot": 0},
       {"rect": {"x": 0.63, "y": 0.06, "width": 0.32, "height": 0.32}, "shot": 1},
       {"rect": {"x": 0.63, "y": 0.40, "width": 0.32, "height": 0.32}, "shot": 2}],
     "texts": [{"text": null, "show_date": true, "rect": {"x": 0.1, "y": 0.76, "width": 0.8, "height": 0.16},
                "font": "serif", "color": "#2F4A3A", "size": 90}]}
    """

    static let bigger = """
    {"name": "Garden party, bigger photos", "orientation": "landscape", "background_color": "#F4EFE6",
     "slots": [
       {"rect": {"x": 0.035, "y": 0.05, "width": 0.62, "height": 0.62}, "shot": 0},
       {"rect": {"x": 0.665, "y": 0.05, "width": 0.31, "height": 0.31}, "shot": 1},
       {"rect": {"x": 0.665, "y": 0.37, "width": 0.31, "height": 0.31}, "shot": 2}],
     "texts": [{"text": null, "show_date": true, "rect": {"x": 0.1, "y": 0.75, "width": 0.8, "height": 0.18},
                "font": "serif", "color": "#2F4A3A", "size": 90}]}
    """
}

/// Stub artwork for the demo: drawn on the device, never fetched.
enum DemoArtwork {
    static let backgroundArguments = #"{"kind": "background", "prompt": "Soft watercolour garden: sage leaves and cream flowers around the edges", "transparent": false}"#

    /// A 1536×1024 opaque PNG, the size the image API returns for a landscape canvas: cream paper with
    /// leaves in the corners. `tint` varies it for Regenerate.
    static func background(tint: Int) -> Data {
        let size = CGSize(width: 1536, height: 1024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let leaf = tint == 0 ? UIColor(red: 0.56, green: 0.68, blue: 0.55, alpha: 0.55) : UIColor(red: 0.72, green: 0.58, blue: 0.66, alpha: 0.55)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            leaf.setFill()
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height), CGPoint(x: size.width, y: size.height)]
            for corner in corners {
                for i in 0..<6 {
                    let radius = CGFloat(70 + i * 22)
                    let angle = CGFloat(i) * .pi / 3
                    let centre = CGPoint(x: corner.x + cos(angle) * CGFloat(60 + i * 30) * (corner.x == 0 ? 1 : -1),
                                         y: corner.y + sin(angle) * CGFloat(60 + i * 30) * (corner.y == 0 ? 1 : -1))
                    UIBezierPath(ovalIn: CGRect(x: centre.x - radius, y: centre.y - radius * 0.55, width: radius * 2, height: radius * 1.1)).fill()
                }
            }
        }
        return image.pngData() ?? Data()
    }

    static let overlayArguments = #"{"prompt": "A border of sage leaves and small cream flowers, watercolour", "names": null}"#
    static let goldOverlayArguments = #"{"prompt": "A thin gold border with gold confetti in the corners", "names": "Jess & Sam"}"#

    /// Transparent Overlay art the size the image API returns for the canvas (1536×1024, or 1024×1536
    /// for a portrait one): a solid band inside the edges and leaves (or confetti) in the corners,
    /// clear in the middle. It also draws across where the photos go, so the app's cut-out shows.
    static func overlay(gold: Bool, portrait: Bool = false) -> Data {
        let size = portrait ? CGSize(width: 1024, height: 1536) : CGSize(width: 1536, height: 1024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let ink = gold ? UIColor(red: 0.80, green: 0.64, blue: 0.25, alpha: 1) : UIColor(red: 0.33, green: 0.52, blue: 0.38, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            ink.setStroke()
            cg.setLineWidth(44)
            cg.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 52, dy: 52))
            // A thin rule through the middle, where the photos go: the app cuts it out of the slots.
            cg.setLineWidth(10)
            cg.strokeLineSegments(between: [CGPoint(x: 0, y: size.height / 2), CGPoint(x: size.width, y: size.height / 2)])
            ink.withAlphaComponent(0.8).setFill()
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height), CGPoint(x: size.width, y: size.height)]
            for corner in corners {
                for i in 0..<5 {
                    let radius = CGFloat(gold ? 14 + i * 4 : 34 + i * 10)
                    let angle = CGFloat(i) * .pi / 8
                    let distance = CGFloat(90 + i * 26)
                    let centre = CGPoint(x: corner.x + cos(angle) * distance * (corner.x == 0 ? 1 : -1),
                                         y: corner.y + sin(angle) * distance * (corner.y == 0 ? 1 : -1))
                    UIBezierPath(ovalIn: CGRect(x: centre.x - radius, y: centre.y - radius * 0.6, width: radius * 2, height: radius * 1.2)).fill()
                }
            }
        }
        return image.pngData() ?? Data()
    }
}
