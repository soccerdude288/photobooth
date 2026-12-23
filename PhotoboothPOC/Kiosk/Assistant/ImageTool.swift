import Foundation

/// The `generate_image` tool: the assistant proposes a background or a sticker.
///
/// The model describes the picture; the app adds the print constraints (no text, safe-area-aware
/// composition, the canvas's aspect, a transparent background for stickers) and picks the size, so
/// the model can't talk the image model out of them. Nothing is kept until the Operator taps Use this.
enum ImageTool {
    static let name = "generate_image"
    /// The model's description is capped before it is sent (cost and abuse control).
    static let maxPromptLength = 1000

    static var definition: AssistantTool {
        AssistantTool(
            name: name,
            description: "Generate one picture for the Layout: a full-canvas background, or a sticker (a small decoration on a "
                + "transparent background). Describe only the picture: subject, style and colours, never words. "
                + "The Operator previews it and decides whether to use it.",
            parameters: schema)
    }

    static var schema: JSONValue {
        .object([
            "type": "object",
            "properties": .object([
                "kind": .object(["type": "string", "enum": .array(ArtworkKind.allCases.map { .string($0.rawValue) }),
                                 "description": "background fills the canvas behind the photos; sticker is a small decoration."]),
                "prompt": .object(["type": "string",
                                   "description": "What to draw: subject, style and colours. No text, names, dates or numbers."]),
                "transparent": .object(["type": "boolean", "description": "A transparent background. Always true for a sticker."]),
            ]),
            "required": .array(["kind", "prompt", "transparent"]),
        ])
    }

    enum DecodeResult: Hashable {
        case request(kind: ArtworkKind, prompt: String, transparent: Bool)
        /// What is wrong with the arguments, one line each, for the model to fix.
        case rejected([String])
    }

    private struct Arguments: Decodable {
        var kind: ArtworkKind
        var prompt: String
        var transparent: Bool
    }

    static func decode(_ arguments: String) -> DecodeResult {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)) else {
            return .rejected(["The arguments are not valid JSON; send one JSON object matching the \(name) schema."])
        }
        let problems = JSONSchemaCheck.problems(in: json, schema: schema)
        guard problems.isEmpty else { return .rejected(problems) }
        guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(arguments.utf8)) else {
            return .rejected(["The arguments don't match the \(name) schema; send kind, prompt and transparent."])
        }
        let prompt = String(args.prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxPromptLength))
        guard !prompt.isEmpty else { return .rejected(["prompt is empty; describe the picture to draw."]) }
        // A sticker is always cut out, whatever the model sent.
        return .request(kind: args.kind, prompt: prompt, transparent: args.transparent || args.kind == .sticker)
    }

    /// The size asked of the image model: the canvas's aspect for a background, square for a sticker.
    static func size(for request: ImageRequest) -> AssistantImageSize {
        switch request.kind {
        case .background: return request.isPortrait ? .portrait : .landscape
        case .sticker: return .square
        }
    }

    /// The prompt the app sends: the model's description plus the print constraints.
    static func printPrompt(for request: ImageRequest) -> String {
        let canvas = Layout.canvasSize(isPortrait: request.isPortrait)
        let shape = request.isPortrait ? "portrait, 2:3" : "landscape, 3:2"
        var lines = [request.prompt, "", "Requirements for a printed 4×6 inch photo booth print:"]
        lines.append("- No text, letters, numbers, logos, signatures or watermarks anywhere in the image.")
        switch request.kind {
        case .background:
            lines.append("- A background that fills the whole \(shape) canvas (\(Int(canvas.width))×\(Int(canvas.height)) px at 300 dpi), edge to edge.")
            lines.append("- Guests' photos are placed on top: keep it calm and fairly even, with no single subject in the centre.")
            lines.append("- The printer trims about \(Int(LayoutPreset.safeAreaInset)) px from every edge: keep anything important away from the edges.")
            if request.transparent {
                lines.append("- A transparent background: draw only the decoration; the Layout's colour shows through.")
            }
        case .sticker:
            lines.append("- One isolated decoration, centred, on a fully transparent background.")
            lines.append("- Nothing touches the image's edges; no frame, box, card or drop shadow behind it.")
            lines.append("- Clean, crisp outlines that print well at about 1 to 2 inches across.")
        }
        return lines.joined(separator: "\n")
    }
}
