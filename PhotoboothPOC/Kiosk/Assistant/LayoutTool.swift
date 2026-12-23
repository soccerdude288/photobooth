import Foundation

/// The `create_layout` tool: the only way the assistant answers with a design.
///
/// One schema drives both sides. It is sent to the provider as the tool's parameters, and the
/// model's arguments are checked against the same schema here (`JSONSchemaCheck`) before they are
/// decoded: `JSONDecoder` alone would silently ignore an unknown field. Enums come from the code
/// (`LayoutFont`, `PrintLook`, `PrintKind`, `SlotStyle`'s limits) so the schema can't drift.
/// There are no id fields: the app assigns every id.
enum LayoutTool {
    static let name = "create_layout"

    /// A Polaroid's bottom band is wider than its border (the built-in one is 160 px).
    static let maxBottomBorderWidth = 3 * SlotStyle.maxBorderWidth
    static let maxNameLength = 40
    static let hexPattern = "^#[0-9A-Fa-f]{6}$"

    /// The tool definition. `artwork` is the sticker images already generated for this Layout (05);
    /// with none, `stickers` is left out of the schema (an empty enum is not a valid schema).
    /// `strict` stays off: this app's own check is the authority, and a strict-mode schema mistake
    /// would only show as a 400 at runtime.
    static func definition(artwork: [String] = []) -> AssistantTool {
        AssistantTool(
            name: name,
            description: "Create the photo booth Layout for the Operator to preview. Always send the whole Layout. "
                + "Rects are fractions (0 to 1) of the canvas width (x, width) and height (y, height).",
            parameters: schema(artwork: artwork))
    }

    static func schema(artwork: [String] = []) -> JSONValue {
        var properties: [String: JSONValue] = [
            "name": .object(["type": "string", "description": "A short name for the Layout (the Operator can rename it)."]),
            "orientation": .object(["type": "string", "enum": strings(["landscape", "portrait"]),
                                    "description": .string("landscape is \(canvas(false)) px, portrait \(canvas(true)) px.")]),
            "background_color": hex("The canvas colour, #RRGGBB."),
            "slots": .object([
                "type": "array", "minItems": 1,
                "description": "Photo slots. The rect is the outer frame, border included.",
                "items": object(required: ["rect", "shot"], [
                    "rect": rect,
                    "shot": .object(["type": "integer", "minimum": 0, "maximum": .number(Double(Layout.maxShots - 1)),
                                     "description": "Which Shot (0-based) this slot shows."]),
                    "style": nullable(object(required: [], [
                        "corner_radius": number(0, SlotStyle.maxCornerRadius, "Canvas px."),
                        "border_width": number(0, SlotStyle.maxBorderWidth, "White frame inside the rect, canvas px."),
                        "bottom_border_width": nullable(number(0, maxBottomBorderWidth, "A thicker bottom edge (Polaroid), canvas px.")),
                        "shadow": .object(["type": "boolean"]),
                        "tilt": number(-SlotStyle.maxTilt, SlotStyle.maxTilt, "Degrees."),
                    ])),
                ]),
            ]),
            "texts": .object([
                "type": "array",
                "items": object(required: ["rect", "font", "color", "size"], [
                    "text": nullable(.object(["type": "string", "description": "Null shows the Event's name."])),
                    "show_date": .object(["type": "boolean", "description": "Adds the Event's date under the text. Default true."]),
                    "rect": rect,
                    "font": .object(["type": "string", "enum": strings(LayoutFont.allCases.map(\.rawValue))]),
                    "color": hex("Text colour, #RRGGBB."),
                    "size": number(1, 400, "Largest title size in canvas px; the text shrinks to fit its rect."),
                ]),
            ]),
            "print_design": nullable(object(required: ["look", "kind", "panels"], [
                "look": .object(["type": "string", "enum": strings(PrintLook.all.map(\.id)),
                                 "description": "The Look whose border, palette and name/date lockup dress the print."]),
                "kind": .object(["type": "string", "enum": strings(PrintKind.allCases.map(\.rawValue)),
                                 "description": "strip is two identical 2×6 strips side by side, one panel each."]),
                "panels": .object(["type": "array", "minItems": 1, "maxItems": 2, "items": object(
                    required: ["lockup", "lockup_alone"], [
                        "frame": nullable(rect),
                        "lockup": rect,
                        "lockup_alone": rect,
                        "logo": nullable(rect),
                        "alignment": nullable(.object(["type": "string", "enum": alignments])),
                        "alone_alignment": nullable(.object(["type": "string", "enum": alignments])),
                        "name_size": nullable(number(20, 300, "Largest Event-name size in canvas px.")),
                    ])]),
            ])),
        ]
        var required: [String] = ["name", "orientation", "background_color", "slots"]
        if !artwork.isEmpty {
            properties["stickers"] = .object([
                "type": "array",
                "items": object(required: ["image", "rect"], [
                    "image": .object(["type": "string", "enum": strings(artwork),
                                      "description": "Artwork already generated for this Layout."]),
                    "rect": rect,
                    "rotation": number(-180, 180, "Degrees."),
                ]),
            ])
        }
        required.sort()
        return object(required: required, properties)
    }

    // MARK: Arguments → Layout

    /// The model's arguments, once they have passed `JSONSchemaCheck`.
    struct Arguments: Decodable {
        struct Rect: Decodable { var x, y, width, height: Double }
        struct Style: Decodable {
            var cornerRadius: Double?
            var borderWidth: Double?
            var bottomBorderWidth: Double?
            var shadow: Bool?
            var tilt: Double?
        }
        struct Slot: Decodable { var rect: Rect; var shot: Int; var style: Style? }
        struct Text: Decodable {
            var text: String?
            var showDate: Bool?
            var rect: Rect
            var font: LayoutFont
            var color: String
            var size: Double
        }
        struct Sticker: Decodable { var image: String; var rect: Rect; var rotation: Double? }
        struct Panel: Decodable {
            var frame: Rect?
            var lockup: Rect
            var lockupAlone: Rect
            var logo: Rect?
            var alignment: LockupAlignment?
            var aloneAlignment: LockupAlignment?
            var nameSize: Double?
        }
        struct Design: Decodable { var look: String; var kind: PrintKind; var panels: [Panel] }

        var name: String
        var orientation: String
        var backgroundColor: String
        var slots: [Slot]
        var texts: [Text]?
        var stickers: [Sticker]?
        var printDesign: Design?
    }

    enum DecodeResult {
        case layout(Layout)
        /// What is wrong with the arguments, one line each, for the model to fix.
        case rejected([String])
    }

    /// Checks `arguments` (the model's raw JSON text) against the schema and builds a new Layout:
    /// a fresh id and fresh item ids, never built-in, items kept in the model's order so the
    /// validator's "Slot 2" is the model's second slot.
    static func decode(_ arguments: String, artwork: [String] = []) -> DecodeResult {
        let json: JSONValue
        do {
            json = try JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8))
        } catch {
            return .rejected(["The arguments are not valid JSON; send one JSON object matching the create_layout schema."])
        }
        let problems = JSONSchemaCheck.problems(in: json, schema: schema(artwork: artwork))
        guard problems.isEmpty else { return .rejected(problems) }

        let args: Arguments
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            args = try decoder.decode(Arguments.self, from: Data(arguments.utf8))
        } catch {
            return .rejected(["The arguments don't match the create_layout schema; send every required field."])
        }

        var name = args.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "AI Layout" }
        if name.count > maxNameLength { name = String(name.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces) }

        func rect(_ r: Arguments.Rect) -> LayoutRect { LayoutRect(x: r.x, y: r.y, width: r.width, height: r.height) }

        var layout = Layout(id: UUID().uuidString, name: name, isPortrait: args.orientation == "portrait")
        layout.background = LayoutBackground(colorHex: args.backgroundColor.uppercased())
        layout.slots = args.slots.map { slot in
            let style = slot.style.map { s in
                SlotStyle(cornerRadius: s.cornerRadius ?? 0, borderWidth: s.borderWidth ?? 0,
                          bottomBorderWidth: s.bottomBorderWidth, shadow: s.shadow ?? false, tilt: s.tilt ?? 0)
            }
            return LayoutSlot(rect: rect(slot.rect), shot: slot.shot, style: style)
        }
        layout.texts = (args.texts ?? []).map { text in
            LayoutText(text: text.text, showDate: text.showDate ?? true, rect: rect(text.rect), font: text.font,
                       size: text.size, colorHex: text.color.uppercased())
        }
        layout.stickers = (args.stickers ?? []).map { sticker in
            LayoutSticker(imageFileName: sticker.image, rect: rect(sticker.rect), rotation: sticker.rotation ?? 0)
        }
        layout.design = args.printDesign.map { design in
            PrintDesign(lookID: design.look, kind: design.kind, panels: design.panels.map { panel in
                PrintPanel(frame: panel.frame.map(rect), lockup: rect(panel.lockup), lockupAlone: rect(panel.lockupAlone),
                           logo: panel.logo.map(rect), alignment: panel.alignment ?? .centre,
                           aloneAlignment: panel.aloneAlignment, nameSize: panel.nameSize ?? 110)
            })
        }
        return .layout(layout)
    }

    // MARK: Schema building

    private static let alignments = strings(["centre", "leading", "spread"])

    private static var rect: JSONValue {
        object(required: ["x", "y", "width", "height"], [
            "x": number(0, 1, nil), "y": number(0, 1, nil), "width": number(0, 1, nil), "height": number(0, 1, nil),
        ])
    }

    private static func object(required: [String], _ properties: [String: JSONValue]) -> JSONValue {
        .object(["type": "object", "properties": .object(properties), "required": strings(required.sorted()),
                 "additionalProperties": false])
    }

    private static func number(_ min: Double, _ max: Double, _ description: String?) -> JSONValue {
        var fields: [String: JSONValue] = ["type": "number", "minimum": .number(min), "maximum": .number(max)]
        if let description { fields["description"] = .string(description) }
        return .object(fields)
    }

    private static func hex(_ description: String) -> JSONValue {
        .object(["type": "string", "pattern": .string(hexPattern), "description": .string(description)])
    }

    /// The same schema, also accepting null.
    private static func nullable(_ schema: JSONValue) -> JSONValue {
        guard case var .object(fields) = schema, let type = fields["type"]?.string else { return schema }
        fields["type"] = .array([.string(type), "null"])
        return .object(fields)
    }

    private static func strings(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }

    private static func canvas(_ portrait: Bool) -> String {
        let size = Layout.canvasSize(isPortrait: portrait)
        return "\(Int(size.width)) × \(Int(size.height))"
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
}

/// Checks a JSON value against the small JSON Schema subset `LayoutTool` uses: `type` (one or a
/// list), `properties`, `required`, `additionalProperties: false`, `items`, `minItems`, `maxItems`,
/// `enum`, `pattern`, `minimum`, `maximum`. A missing optional property is allowed (a provider
/// without strict mode may leave it out). Problems name the JSON path, with 0-based indices.
enum JSONSchemaCheck {
    /// `tool` names the tool in a problem about an unknown field.
    static func problems(in value: JSONValue, schema: JSONValue, tool: String = LayoutTool.name) -> [String] {
        var problems: [String] = []
        check(value, schema, path: "", tool: tool, into: &problems)
        return problems
    }

    private static func check(_ value: JSONValue, _ schema: JSONValue, path: String, tool: String, into problems: inout [String]) {
        let label = path.isEmpty ? "The arguments" : path
        let types: [String] = {
            switch schema["type"] {
            case let .string(t)?: return [t]
            case let .array(ts)?: return ts.compactMap(\.string)
            default: return []
            }
        }()
        if case .null = value {
            if !types.contains("null") { problems.append("\(label) is null; it needs a \(types.first ?? "value").") }
            return
        }
        guard types.isEmpty || types.contains(where: { matches(value, type: $0) }) else {
            problems.append("\(label) is \(describe(value)); it must be \(article(types.filter { $0 != "null" }.first ?? "value")).")
            return
        }

        if case let .array(allowed)? = schema["enum"], !allowed.contains(value) {
            let options = allowed.compactMap(\.string).joined(separator: ", ")
            problems.append("\(label) is \(describe(value)), which isn't allowed; use one of: \(options).")
        }
        if case let .string(pattern)? = schema["pattern"], case let .string(text) = value,
           text.range(of: pattern, options: .regularExpression) == nil {
            problems.append("\(label) is \"\(text)\"; it must be a #RRGGBB hex colour.")
        }
        if case let .number(n) = value {
            if case let .number(min)? = schema["minimum"], n < min {
                problems.append("\(label) is \(format(n)); it must be at least \(format(min)).")
            }
            if case let .number(max)? = schema["maximum"], n > max {
                problems.append("\(label) is \(format(n)); it must be at most \(format(max)).")
            }
        }

        switch value {
        case let .object(fields):
            let properties: [String: JSONValue] = {
                if case let .object(p)? = schema["properties"] { return p }
                return [:]
            }()
            if case let .array(required)? = schema["required"] {
                for key in required.compactMap(\.string) where fields[key] == nil {
                    problems.append("\(join(path, key)) is missing; it is required.")
                }
            }
            for key in fields.keys.sorted() {
                guard let sub = properties[key] else {
                    if schema["additionalProperties"] == .bool(false) {
                        let known = properties.keys.sorted().joined(separator: ", ")
                        let note = tool == LayoutTool.name ? " (ids are set by the app)" : ""
                        problems.append("\(join(path, key)) is not a \(tool) field\(note); use only: \(known).")
                    }
                    continue
                }
                check(fields[key]!, sub, path: join(path, key), tool: tool, into: &problems)
            }
        case let .array(items):
            if case let .number(min)? = schema["minItems"], Double(items.count) < min {
                problems.append("\(label) has \(items.count) items; it needs at least \(format(min)).")
            }
            if case let .number(max)? = schema["maxItems"], Double(items.count) > max {
                problems.append("\(label) has \(items.count) items; it may have at most \(format(max)).")
            }
            if let itemSchema = schema["items"] {
                for (i, item) in items.enumerated() { check(item, itemSchema, path: "\(label)[\(i)]", tool: tool, into: &problems) }
            }
        default:
            break
        }
    }

    private static func matches(_ value: JSONValue, type: String) -> Bool {
        switch (type, value) {
        case ("object", .object), ("array", .array), ("string", .string), ("boolean", .bool), ("number", .number), ("null", .null):
            return true
        case let ("integer", .number(n)):
            return n.rounded() == n
        default:
            return false
        }
    }

    private static func join(_ path: String, _ key: String) -> String { path.isEmpty ? key : "\(path).\(key)" }

    private static func article(_ type: String) -> String {
        switch type {
        case "object", "array", "integer": return "an \(type)"
        default: return "a \(type)"
        }
    }

    private static func describe(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case let .bool(b): return b ? "true" : "false"
        case let .number(n): return format(n)
        case let .string(s): return "\"\(s)\""
        case .array: return "an array"
        case .object: return "an object"
        }
    }

    private static func format(_ n: Double) -> String {
        n.rounded() == n && abs(n) < 1e15 ? String(Int(n)) : String(n)
    }
}
