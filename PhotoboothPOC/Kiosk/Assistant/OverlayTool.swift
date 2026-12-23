import Foundation

/// What an Overlay is made for: the Event's Collage Layout, the one every Collage and
/// Test Session lays the Overlay over, and the Event's name for the caption when the model sends no
/// names. Neither the Event's name nor the Layout's name is sent to the provider; only the Layout's
/// geometry goes into `create_overlay`'s description.
struct OverlayTarget: Hashable, Sendable {
    var layout: Layout
    var eventName: String
}

/// One `create_overlay` request, kept so Regenerate can ask again without a chat turn.
struct OverlayRequest: Hashable, Sendable {
    /// The model's description of the artwork, before the app adds the print constraints.
    var prompt: String
    /// Text for the caption bands, as the model sent it; nil shows the Event's name.
    var names: String?
    var target: OverlayTarget

    /// What the caption bands say.
    var caption: String {
        let name = names ?? target.eventName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Your party" : name
    }
}

/// The `create_overlay` tool: a full-canvas transparent Overlay PNG for the Event.
///
/// The model describes a border or motif and may give names. The app asks the image model for
/// transparent artwork in the canvas's aspect, scales it to the canvas, draws the names in the
/// Layout's Event-name caption bands (an Overlay stands in for them) and cuts every photo slot out
/// itself, so the model's image can't cover a photo (`OverlayComposer`).
enum OverlayTool {
    static let name = "create_overlay"
    /// The model's description is capped before it is sent (cost and abuse control).
    static let maxPromptLength = ImageTool.maxPromptLength
    /// Longer names are cut: a caption band holds one line.
    static let maxNamesLength = 80
    /// The first line of the app's requirements in every Overlay image prompt.
    static let requirementsHeading = "Requirements for a transparent overlay on a printed 4×6 inch photo booth print:"

    /// The tool, describing the Layout it is cut for. Only geometry is described: no names.
    static func definition(target: OverlayTarget?) -> AssistantTool {
        AssistantTool(name: name, description: description(target: target), parameters: schema)
    }

    static func description(target: OverlayTarget?) -> String {
        var text = "Make the Event's Overlay: decoration printed over the whole photo (a border, a motif, names). "
            + "The app generates the artwork from prompt, scales it to the canvas, draws names in the caption bands and cuts every photo slot out, "
            + "so nothing covers a photo. The Operator previews it over sample photos and decides whether to use it. "
        guard let layout = target?.layout else {
            return text + "There is no Event Layout here, so don't call it."
        }
        let size = layout.canvasSize
        text += "It is made for the Event's Collage Layout, which may differ from the Layout in the preview: "
            + "\(layout.isPortrait ? "portrait" : "landscape"), \(Int(size.width)) × \(Int(size.height)) px. "
        let slots = layout.slots.map { rect($0.rect) }
        text += "Photo slots (cut out, as x, y, width, height fractions): \(slots.joined(separator: "; ")). "
        let bands = layout.texts.filter { $0.text == nil }.map { rect($0.rect) }
        text += bands.isEmpty
            ? "This Layout has no caption band, so names are not drawn."
            : "Caption bands where names are drawn: \(bands.joined(separator: "; "))."
        return text
    }

    static var schema: JSONValue {
        .object([
            "type": "object",
            "properties": .object([
                "prompt": .object(["type": "string",
                                   "description": "The decoration to draw around the photos: subject, style and colours. No text, names, dates or numbers."]),
                "names": .object(["type": .array(["string", "null"]),
                                  "description": "Words for the caption bands exactly as the Operator typed them, such as names and a date; null shows the Event's name."]),
            ]),
            "required": .array(["prompt", "names"]),
            "additionalProperties": false,
        ])
    }

    enum DecodeResult: Hashable {
        case request(prompt: String, names: String?)
        /// What is wrong with the arguments, one line each, for the model to fix.
        case rejected([String])
    }

    private struct Arguments: Decodable {
        var prompt: String
        var names: String?
    }

    static func decode(_ arguments: String) -> DecodeResult {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)) else {
            return .rejected(["The arguments are not valid JSON; send one JSON object matching the \(name) schema."])
        }
        let problems = JSONSchemaCheck.problems(in: json, schema: schema)
        guard problems.isEmpty else { return .rejected(problems) }
        guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(arguments.utf8)) else {
            return .rejected(["The arguments don't match the \(name) schema; send prompt and names."])
        }
        let prompt = String(args.prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxPromptLength))
        guard !prompt.isEmpty else { return .rejected(["prompt is empty; describe the decoration to draw."]) }
        let names = args.names.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNamesLength)) }
        return .request(prompt: prompt, names: names?.isEmpty == true ? nil : names)
    }

    /// The size asked of the image model: the canvas's aspect.
    static func size(for request: OverlayRequest) -> AssistantImageSize {
        request.target.layout.isPortrait ? .portrait : .landscape
    }

    /// The prompt the app sends: the model's description plus the print constraints.
    static func printPrompt(for request: OverlayRequest) -> String {
        let layout = request.target.layout
        let canvas = layout.canvasSize
        let shape = layout.isPortrait ? "portrait, 2:3" : "landscape, 3:2"
        return [
            request.prompt, "", requirementsHeading,
            "- Decoration only, on a fully transparent background: a border, corners or a scattered motif around the edges.",
            "- No text, letters, numbers, logos, signatures or watermarks anywhere in the image.",
            "- It covers a \(shape) canvas (\(Int(canvas.width))×\(Int(canvas.height)) px at 300 dpi). Guests' photos fill most of the middle "
                + "and are cut out of the image, so keep the middle empty and transparent.",
            "- The printer trims about \(Int(LayoutPreset.safeAreaInset)) px from every edge: keep anything important away from the very edges.",
        ].joined(separator: "\n")
    }

    private static func rect(_ r: LayoutRect) -> String {
        [r.x, r.y, r.width, r.height].map { String(format: "%.3f", $0) }.joined(separator: ", ")
    }
}
