import Foundation

/// What the assistant picked in the Logo lab: a treatment and a short reason per place,
/// and a default. Parameters only: the app renders every pixel from the imported original.
struct LogoAssistantPick: Hashable, Sendable {
    struct Choice: Hashable, Sendable {
        var treatment: LogoTreatment
        var reason: String
    }

    var places: [LogoPlace: Choice]
    var defaultChoice: Choice

    /// Every treatment it named, default first, without repeats.
    var treatments: [LogoTreatment] {
        var list = [defaultChoice.treatment]
        for place in LogoPlace.allCases {
            if let treatment = places[place]?.treatment, !list.contains(treatment) { list.append(treatment) }
        }
        return list
    }
}

/// The `suggest_logo_treatment` tool: the only way the assistant answers in the Logo lab.
///
/// One schema drives both sides, as `LayoutTool` does: it is sent strict (every field required, no
/// extra fields), and the arguments are checked against the same schema here before decoding, then
/// against the logo itself (a disc or plate only for a round or square mark). Problems are plain
/// sentences the model can fix in its one repair turn.
enum LogoTreatmentTool {
    static let name = "suggest_logo_treatment"
    static let maxReasonLength = 160
    static let hexPattern = LayoutTool.hexPattern

    /// The schema's name for each place.
    static func key(_ place: LogoPlace) -> String {
        switch place {
        case .corner: "corner"
        case .paper: "paper"
        case .start: "start"
        case .thankYou: "thank_you"
        }
    }

    static let colours = ["original", "ivory", "white", "black", "ink", "accent", "custom"]
    static let backings = ["none", "shadow", "disc_light", "disc_dark", "plate_light", "plate_dark", "halo"]

    static var definition: AssistantTool {
        AssistantTool(
            name: name,
            description: "Pick how the Event's logo is treated at each place it is drawn, and a default. "
                + "Only these settings: the app applies them to the original logo itself; never describe or draw a new logo.",
            parameters: schema,
            strict: true)
    }

    static var schema: JSONValue {
        var properties: [String: JSONValue] = [:]
        for place in LogoPlace.allCases {
            properties[key(place)] = treatmentSchema("The treatment for \(LogoLabWording.shortName(place)).")
        }
        properties["default"] = treatmentSchema("The default: what every place without its own version uses.")
        return object(properties)
    }

    private static func treatmentSchema(_ description: String) -> JSONValue {
        guard case var .object(fields) = object([
            "remove_background": .object(["type": "boolean", "description": "Key out a flattened white or solid background."]),
            "clear_haze": .object(["type": "boolean", "description": "Clear a faint haze around the mark."]),
            "trim": .object(["type": "boolean", "description": "Trim clear margins."]),
            "colour": .object(["type": "string", "enum": strings(colours),
                               "description": "What colour the mark becomes. ink is the Look's ink, accent the Event's accent, custom uses custom_colour."]),
            "custom_colour": .object(["type": .array(["string", "null"]), "pattern": .string(hexPattern),
                                      "description": "#RRGGBB when colour is custom, else null."]),
            "backing": .object(["type": "string", "enum": strings(backings),
                                "description": "What sits behind the mark. Discs and plates only for a round or square mark."]),
            "reason": .object(["type": "string", "description": "One short sentence for the Operator: why this reads well here."]),
        ]) else { return .null }
        fields["description"] = .string(description)
        return .object(fields)
    }

    private static func object(_ properties: [String: JSONValue]) -> JSONValue {
        .object(["type": "object", "properties": .object(properties), "required": strings(properties.keys.sorted()),
                 "additionalProperties": false])
    }

    private static func strings(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }

    // MARK: Arguments → a pick

    enum DecodeResult: Hashable {
        case pick(LogoAssistantPick)
        /// What is wrong with the arguments, one line each, for the model to fix.
        case rejected([String])
    }

    /// Checks `arguments` (the model's raw JSON text) against the schema and against the logo: a disc or
    /// plate is refused unless `offersDiscAndPlate` (a round or square mark).
    static func decode(_ arguments: String, offersDiscAndPlate: Bool) -> DecodeResult {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)) else {
            return .rejected(["The arguments are not valid JSON; send one JSON object matching the \(name) schema."])
        }
        let problems = JSONSchemaCheck.problems(in: json, schema: schema, tool: name)
        guard problems.isEmpty else { return .rejected(problems) }

        var found: [String] = []
        func choice(_ key: String) -> LogoAssistantPick.Choice? {
            guard let value = json[key] else { return nil }
            var clean = LogoTreatment.Clean()
            if case let .bool(b)? = value["remove_background"] { clean.removeBackground = b }
            if case let .bool(b)? = value["clear_haze"] { clean.clearHaze = b }
            if case let .bool(b)? = value["trim"] { clean.trim = b }

            let custom = value["custom_colour"]?.string
            let colour: LogoTreatment.Colour
            switch value["colour"]?.string {
            case "ivory": colour = .ivory
            case "white": colour = .white
            case "black": colour = .black
            case "ink": colour = .ink
            case "accent": colour = .accent
            case "custom":
                guard let custom else {
                    found.append("\(key).custom_colour is null, but colour is custom; send a #RRGGBB colour.")
                    return nil
                }
                colour = .custom(custom.uppercased())
            default: colour = .original
            }
            if custom != nil, value["colour"]?.string != "custom" {
                found.append("\(key).custom_colour is set, but colour isn't custom; send null, or set colour to custom.")
            }

            let backing: LogoTreatment.Backing
            switch value["backing"]?.string {
            case "shadow": backing = .shadow
            case "disc_light": backing = .disc(.light)
            case "disc_dark": backing = .disc(.dark)
            case "plate_light": backing = .plate(.light)
            case "plate_dark": backing = .plate(.dark)
            case "halo": backing = .halo
            default: backing = .none
            }
            if !offersDiscAndPlate, case .disc = backing { found.append(discProblem(key, value)) }
            if !offersDiscAndPlate, case .plate = backing { found.append(discProblem(key, value)) }

            let reason = (value["reason"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if reason.isEmpty { found.append("\(key).reason is empty; say in one short sentence why this reads well.") }
            let trimmed = reason.count > maxReasonLength
                ? String(reason.prefix(maxReasonLength - 1)).trimmingCharacters(in: .whitespaces) + "…" : reason
            return LogoAssistantPick.Choice(treatment: LogoTreatment(clean: clean, colour: colour, backing: backing), reason: trimmed)
        }

        var places: [LogoPlace: LogoAssistantPick.Choice] = [:]
        for place in LogoPlace.allCases {
            if let made = choice(key(place)) { places[place] = made }
        }
        let defaultChoice = choice("default")
        guard found.isEmpty, let defaultChoice else { return .rejected(found) }
        return .pick(LogoAssistantPick(places: places, defaultChoice: defaultChoice))
    }

    private static func discProblem(_ key: String, _ value: JSONValue) -> String {
        "\(key).backing is \(value["backing"]?.string ?? ""), but discs and plates are only for a round or square mark, "
            + "and this logo isn't one; use none, shadow or halo."
    }
}
