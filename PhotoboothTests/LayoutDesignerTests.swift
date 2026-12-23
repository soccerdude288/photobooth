import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

// Every test here uses `FakeAssistantProvider`: no network, no key.

/// `create_layout` arguments for tests, built as JSON values so a test can break one field.
enum LayoutArgs {
    static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> JSONValue {
        .object(["x": .number(x), "y": .number(y), "width": .number(w), "height": .number(h)])
    }

    static func slot(_ rect: JSONValue, shot: Int) -> JSONValue { .object(["rect": rect, "shot": .number(Double(shot))]) }

    static let caption: [String: JSONValue] = [
        "text": .null, "show_date": true, "rect": rect(0.1, 0.82, 0.8, 0.12), "font": "serif", "color": "#1C1C1E", "size": 80,
    ]

    /// `n` non-overlapping 3:2 slots in a grid inside the safe area, with a caption below.
    static func grid(_ n: Int, portrait: Bool, design: JSONValue? = nil) -> [String: JSONValue] {
        let canvas = Layout.canvasSize(isPortrait: portrait)
        // A 3:2 photo's height as a fraction of its width, in canvas fractions.
        let k = Double(canvas.width / canvas.height) / 1.5
        let cols = n == 1 ? 1 : 2, rows = n <= 2 ? 1 : 2, gap = 0.02
        let cellW = (0.9 - Double(cols - 1) * gap) / Double(cols)
        let cellH = (0.72 - Double(rows - 1) * gap) / Double(rows)
        let w = min(cellW, cellH / k), h = w * k
        let slots: [JSONValue] = (0..<n).map { i in
            let (c, r) = (i % cols, i / cols)
            return slot(rect(0.05 + Double(c) * (cellW + gap), 0.06 + Double(r) * (cellH + gap), w, h), shot: i)
        }
        var args: [String: JSONValue] = [
            "name": "Garden party", "orientation": .string(portrait ? "portrait" : "landscape"),
            "background_color": "#F4EFE6", "slots": .array(slots), "texts": .array([.object(caption)]),
        ]
        if let design { args["print_design"] = design }
        return args
    }

    static func json(_ args: [String: JSONValue]) -> String {
        String(decoding: try! JSONEncoder().encode(JSONValue.object(args)), as: UTF8.self)
    }

    static func call(_ args: [String: JSONValue], id: String = "call_\(UUID().uuidString.prefix(8))") -> FakeAssistantProvider.Reply {
        .toolCall(LayoutTool.name, arguments: json(args), id: id)
    }

    /// Two landscape slots, the second overlapping the first.
    static var overlapping: [String: JSONValue] {
        var args = grid(2, portrait: false)
        args["slots"] = .array([slot(rect(0.05, 0.06, 0.4, 0.4), shot: 0), slot(rect(0.3, 0.2, 0.4, 0.4), shot: 1)])
        return args
    }

    /// Each field within 0…1, but the slot runs off the right edge.
    static var offPage: [String: JSONValue] {
        var args = grid(1, portrait: false)
        args["slots"] = .array([slot(rect(0.8, 0.06, 0.4, 0.4), shot: 0)])
        return args
    }

    static var tooSmall: [String: JSONValue] {
        var args = grid(1, portrait: false)
        args["slots"] = .array([slot(rect(0.1, 0.1, 0.05, 0.05), shot: 0)])
        return args
    }
}

@MainActor
struct LayoutDesignerTests {
    private func makeDesigner(_ replies: [FakeAssistantProvider.Reply], artwork: [String] = [],
                          limits: LayoutDesigner.Limits = .standard) -> (LayoutDesigner, FakeAssistantProvider) {
        let fake = FakeAssistantProvider(replies: replies)
        return (LayoutDesigner(provider: fake, systemPrompt: "Test prompt", artwork: artwork, limits: limits), fake)
    }

    /// The validator's error messages for these arguments, as the model should see them.
    private func validatorErrors(_ args: [String: JSONValue]) -> [String] {
        guard case let .layout(layout) = LayoutTool.decode(LayoutArgs.json(args)) else {
            Issue.record("The arguments should get past the schema")
            return []
        }
        return LayoutValidator.errors(in: layout).map(\.message)
    }

    /// Every tool call in the history has a result, so the next request is valid for the provider.
    private func expectEveryCallAnswered(_ conversation: AssistantConversation) {
        var open: [String] = []
        for message in conversation.messages {
            switch message {
            case let .toolCall(call): open.append(call.id)
            case let .toolResult(callID, _): open.removeAll { $0 == callID }
            default: #expect(open.isEmpty, "a tool call must be answered before the next message")
            }
        }
        #expect(open.isEmpty)
    }

    private func toolResult(_ message: AssistantMessage?) -> (callID: String, output: String)? {
        if case let .toolResult(callID, output)? = message { return (callID, output) }
        return nil
    }

    // MARK: A valid call

    @Test func validToolCallBecomesALayout() async throws {
        let (designer, fake) = makeDesigner([.events([.textDelta("Here it is."),
                                                  .toolCall(AssistantToolCall(id: "c1", name: LayoutTool.name,
                                                                              arguments: LayoutArgs.json(LayoutArgs.grid(3, portrait: false))))])])
        let reply = try await designer.send("A garden party, sage and cream, 3 Shots, landscape.")

        guard case let .layout(layout, warnings) = reply.outcome else { Issue.record("expected a Layout, got \(reply.outcome)"); return }
        #expect(reply.text == "Here it is.")
        #expect(layout.name == "Garden party")
        #expect(!layout.isBuiltIn)
        #expect(!layout.isPortrait)
        #expect(layout.slots.map(\.shot) == [0, 1, 2])
        #expect(layout.texts.count == 1 && layout.texts[0].text == nil && layout.texts[0].font == .serif)
        #expect(layout.background.colorHex == "#F4EFE6")
        #expect(warnings.isEmpty)
        #expect(UUID(uuidString: layout.id) != nil)
        #expect(BuiltInLayouts.layout(id: layout.id) == nil)

        #expect(fake.sent.count == 1)
        #expect(fake.sent[0].tools.map(\.name) == [LayoutTool.name, ImageTool.name, OverlayTool.name])
        #expect(fake.sent[0].conversation.systemPrompt == "Test prompt")
        #expect(fake.sent[0].conversation.messages == [.user("A garden party, sage and cream, 3 Shots, landscape.")])
        #expect(toolResult(designer.conversation.messages.last)?.output.hasPrefix("Accepted") == true)
        #expect(designer.toolCallCount == 1 && designer.turnCount == 1)
        expectEveryCallAnswered(designer.conversation)
    }

    @Test func everyLayoutGetsFreshIDs() async throws {
        let args = LayoutArgs.grid(2, portrait: true)
        let (designer, _) = makeDesigner([LayoutArgs.call(args), LayoutArgs.call(args)])
        let first = try await designer.send("Two Shots")
        let second = try await designer.send("Again")
        guard case let .layout(a, _) = first.outcome, case let .layout(b, _) = second.outcome else {
            Issue.record("expected two Layouts"); return
        }
        #expect(a.id != b.id)
        #expect(Set(a.slots.map(\.id)).isDisjoint(with: b.slots.map(\.id)))
        #expect(a.texts[0].id != b.texts[0].id)
    }

    @Test func warningsComeBackWithTheLayoutWithoutARepair() async throws {
        var args = LayoutArgs.grid(1, portrait: false)
        // Square, not 3:2: the Shot will be cropped (a warning).
        args["slots"] = .array([LayoutArgs.slot(LayoutArgs.rect(0.1, 0.1, 0.4, 0.6), shot: 0)])
        let (designer, fake) = makeDesigner([LayoutArgs.call(args)])
        let reply = try await designer.send("One Shot")
        guard case let .layout(_, warnings) = reply.outcome else { Issue.record("expected a Layout"); return }
        #expect(warnings.map(\.code) == [.slotAspectCropped])
        #expect(fake.sent.count == 1)
        #expect(toolResult(designer.conversation.messages.last)?.output.contains(warnings[0].message) == true)
    }

    // MARK: Repairs

    @Test(arguments: ["overlap", "offPage", "tooSmall"])
    func invalidLayoutTriggersARepairCarryingTheValidatorsMessages(_ kind: String) async throws {
        let bad: [String: JSONValue] = switch kind {
        case "overlap": LayoutArgs.overlapping
        case "offPage": LayoutArgs.offPage
        default: LayoutArgs.tooSmall
        }
        let expected = validatorErrors(bad)
        #expect(!expected.isEmpty)

        let (designer, fake) = makeDesigner([LayoutArgs.call(bad, id: "bad1"), LayoutArgs.call(LayoutArgs.grid(2, portrait: false))])
        let reply = try await designer.send("Make it")

        guard case .layout = reply.outcome else { Issue.record("expected the repaired Layout, got \(reply.outcome)"); return }
        #expect(fake.sent.count == 2)
        let repair = fake.sent[1].conversation.messages
        #expect(repair.count == 3)
        guard case let .toolCall(call)? = repair.dropLast().last else { Issue.record("expected the bad call replayed"); return }
        #expect(call.id == "bad1")
        let result = try #require(toolResult(repair.last))
        #expect(result.callID == "bad1")
        #expect(result.output.hasPrefix("Rejected"))
        #expect(result.output.contains("repair 1 of 3"))
        for message in expected { #expect(result.output.contains(message)) }
        expectEveryCallAnswered(designer.conversation)
    }

    @Test func overlapMessageNamesBothSlots() throws {
        let messages = validatorErrors(LayoutArgs.overlapping)
        #expect(messages.contains { $0.hasPrefix("Slot 2 overlaps slot 1") })
    }

    @Test func aModelThatNeverFixesItStopsAfterThreeRepairs() async throws {
        let bad = LayoutArgs.overlapping
        let (designer, fake) = makeDesigner((0..<6).map { LayoutArgs.call(bad, id: "bad\($0)") })
        let reply = try await designer.send("Make it")

        #expect(fake.sent.count == 4, "the first try and three repairs")
        guard case let .stopped(reason, problems) = reply.outcome else { Issue.record("expected a stop, got \(reply.outcome)"); return }
        #expect(reason == .repairsExhausted)
        #expect(problems == (validatorErrors(bad)))
        #expect(toolResult(designer.conversation.messages.last)?.output.contains("no repairs are left") == true)
        expectEveryCallAnswered(designer.conversation)

        // The next request gets its own three repairs: two more bad calls, then a good one.
        fake.enqueue(LayoutArgs.call(LayoutArgs.grid(1, portrait: false)))
        let next = try await designer.send("Try one Shot")
        #expect(fake.sent.count == 7)
        if case .layout = next.outcome {} else { Issue.record("expected a Layout after two repairs, got \(next.outcome)") }
    }

    @Test func unknownFontIsRejected() async throws {
        var args = LayoutArgs.grid(1, portrait: false)
        var caption = LayoutArgs.caption
        caption["font"] = "comic-sans"
        args["texts"] = .array([.object(caption)])
        let (designer, fake) = makeDesigner([LayoutArgs.call(args), LayoutArgs.call(LayoutArgs.grid(1, portrait: false))])
        _ = try await designer.send("Fun fonts")

        #expect(fake.sent.count == 2)
        let output = try #require(toolResult(fake.sent[1].conversation.messages.last)).output
        #expect(output.contains("texts[0].font is \"comic-sans\""))
        #expect(output.contains(LayoutFont.allCases.map(\.rawValue).joined(separator: ", ")))
    }

    @Test func unknownFieldIsRejected() async throws {
        var args = LayoutArgs.grid(1, portrait: false)
        // The model may not choose ids.
        args["slots"] = .array([.object(["rect": LayoutArgs.rect(0.1, 0.1, 0.4, 0.4), "shot": 0, "id": "slot-1"])])
        args["glitter"] = true
        guard case let .rejected(problems) = LayoutTool.decode(LayoutArgs.json(args)) else {
            Issue.record("unknown fields must be rejected"); return
        }
        #expect(problems.contains { $0.hasPrefix("glitter is not a create_layout field") })
        #expect(problems.contains { $0.hasPrefix("slots[0].id is not a create_layout field") })
    }

    @Test(arguments: [
        ("background_color", JSONValue.string("sage"), "background_color is \"sage\"; it must be a #RRGGBB hex colour."),
        ("orientation", JSONValue.string("square"), "orientation is \"square\", which isn't allowed"),
        ("slots", JSONValue.array([]), "slots has 0 items"),
        ("name", JSONValue.number(3), "name is 3; it must be a string."),
    ])
    func malformedFieldsAreRejected(field: String, value: JSONValue, message: String) {
        var args = LayoutArgs.grid(1, portrait: false)
        args[field] = value
        guard case let .rejected(problems) = LayoutTool.decode(LayoutArgs.json(args)) else {
            Issue.record("\(field) must be rejected"); return
        }
        #expect(problems.contains { $0.hasPrefix(message) }, "\(problems)")
    }

    @Test func outOfRangeRectsStylesAndShotsAreRejected() {
        var args = LayoutArgs.grid(1, portrait: false)
        args["slots"] = .array([.object(["rect": LayoutArgs.rect(-0.1, 0.1, 1.4, 0.4), "shot": 4,
                                         "style": .object(["tilt": 30])])])
        guard case let .rejected(problems) = LayoutTool.decode(LayoutArgs.json(args)) else {
            Issue.record("must be rejected"); return
        }
        #expect(problems.contains("slots[0].rect.x is -0.1; it must be at least 0."))
        #expect(problems.contains("slots[0].rect.width is 1.4; it must be at most 1."))
        #expect(problems.contains("slots[0].shot is 4; it must be at most \(Layout.maxShots - 1)."))
        #expect(problems.contains("slots[0].style.tilt is 30; it must be at most \(Int(SlotStyle.maxTilt))."))
    }

    @Test func notJSONIsRejected() {
        guard case let .rejected(problems) = LayoutTool.decode("{not json") else { Issue.record("must be rejected"); return }
        #expect(problems.count == 1)
    }

    @Test func stickersOnlyFromGeneratedArtwork() async throws {
        var args = LayoutArgs.grid(1, portrait: false)
        args["stickers"] = .array([.object(["image": "balloons.png", "rect": LayoutArgs.rect(0.7, 0.1, 0.2, 0.2)])])

        // No artwork yet: no stickers in the schema, and a sticker is an unknown field.
        #expect(LayoutTool.schema()["properties"]?["stickers"] == nil)
        guard case .rejected = LayoutTool.decode(LayoutArgs.json(args)) else { Issue.record("no artwork: rejected"); return }

        // An invented image name is rejected; a generated one is kept.
        guard case let .rejected(problems) = LayoutTool.decode(LayoutArgs.json(args), artwork: ["confetti.png"]) else {
            Issue.record("unknown artwork: rejected"); return
        }
        #expect(problems.contains { $0.hasPrefix("stickers[0].image is \"balloons.png\", which isn't allowed; use one of: confetti.png") })
        guard case let .layout(layout) = LayoutTool.decode(LayoutArgs.json(args), artwork: ["balloons.png"]) else {
            Issue.record("known artwork: accepted"); return
        }
        #expect(layout.stickers.map(\.imageFileName) == ["balloons.png"])
    }

    @Test func unknownToolNameIsRepaired() async throws {
        let (designer, fake) = makeDesigner([.toolCall("make_poster", arguments: "{}", id: "p1"),
                                         LayoutArgs.call(LayoutArgs.grid(1, portrait: false))])
        let reply = try await designer.send("Go")
        if case .layout = reply.outcome {} else { Issue.record("expected a Layout, got \(reply.outcome)") }
        #expect(fake.sent.count == 2)
        #expect(toolResult(fake.sent[1].conversation.messages.last)?.output.contains("no tool named \"make_poster\"") == true)
    }

    @Test func extraCallsInOneReplyAreAnswered() async throws {
        let args = LayoutArgs.json(LayoutArgs.grid(1, portrait: false))
        let (designer, _) = makeDesigner([.events([
            .toolCall(AssistantToolCall(id: "a", name: LayoutTool.name, arguments: args)),
            .toolCall(AssistantToolCall(id: "b", name: LayoutTool.name, arguments: args)),
        ])])
        let reply = try await designer.send("Go")
        if case .layout = reply.outcome {} else { Issue.record("expected a Layout") }
        #expect(designer.toolCallCount == 2)
        expectEveryCallAnswered(designer.conversation)
    }

    // MARK: Chat

    @Test func plainTextReplyIsPassedThrough() async throws {
        let (designer, fake) = makeDesigner([.text("What's the ", "Event's theme?")])
        var streamed: [String] = []
        let reply = try await designer.send("Design me a Layout") { streamed.append($0) }
        #expect(reply.outcome == .message)
        #expect(reply.text == "What's the Event's theme?")
        #expect(streamed == ["What's the ", "Event's theme?"])
        #expect(fake.sent.count == 1)
        #expect(designer.conversation.messages == [.user("Design me a Layout"), .assistant("What's the Event's theme?")])
    }

    @Test func providerErrorLeavesTheConversationAsItWas() async throws {
        let (designer, _) = makeDesigner([.text("Hi"), .failure(.offline)])
        _ = try await designer.send("Hello")
        let before = designer.conversation
        await #expect(throws: AssistantError.offline) { try await designer.send("Again") }
        #expect(designer.conversation == before)
    }

    // MARK: Caps

    @Test func toolCallCapStopsTheConversation() async throws {
        let bad = LayoutArgs.overlapping
        let (designer, fake) = makeDesigner((0..<6).map { _ in LayoutArgs.call(bad) },
                                        limits: LayoutDesigner.Limits(maxRepairs: 3, maxToolCalls: 2, maxMessages: 80))
        let reply = try await designer.send("Make it")
        #expect(fake.sent.count == 2)
        guard case let .stopped(reason, problems) = reply.outcome else { Issue.record("expected a stop"); return }
        #expect(reason == .toolCallLimit)
        #expect(!problems.isEmpty)
        expectEveryCallAnswered(designer.conversation)

        let later = try await designer.send("Please?")
        #expect(later.outcome == .stopped(.toolCallLimit, problems: []))
        #expect(fake.sent.count == 2, "no request once the cap is reached")
    }

    @Test func messageCapStopsTheConversation() async throws {
        let (designer, fake) = makeDesigner([.text("One"), .text("Two"), .text("Three")],
                                        limits: LayoutDesigner.Limits(maxRepairs: 3, maxToolCalls: 20, maxMessages: 4))
        _ = try await designer.send("1")
        #expect(designer.conversation.messages.count == 2)
        // The second request still fits: its user message is the 3rd of 4.
        let second = try await designer.send("2")
        #expect(second.outcome == .message)
        // A third would be the 5th message: stopped without a request or a dangling user message.
        let capped = try await designer.send("3")
        #expect(capped.outcome == .stopped(.messageLimit, problems: []))
        #expect(fake.sent.count == 2)
        #expect(designer.conversation.messages.count == 4)
    }

    @Test func standardLimits() {
        #expect(LayoutDesigner.Limits.standard.maxRepairs == 3)
        #expect(LayoutDesigner.Limits.standard.maxToolCalls > LayoutDesigner.Limits.standard.maxRepairs + 1)
        #expect(LayoutDesigner.Limits.standard.maxMessages > 0)
    }

    // MARK: Schema

    @Test func schemaEnumsComeFromTheCode() {
        let schema = LayoutTool.schema()
        let font = schema["properties"]?["texts"]?["items"]?["properties"]?["font"]?["enum"]
        #expect(font == .array(LayoutFont.allCases.map { .string($0.rawValue) }))
        let look = schema["properties"]?["print_design"]?["properties"]?["look"]?["enum"]
        #expect(look == .array(PrintLook.all.map { .string($0.id) }))
        let tilt = schema["properties"]?["slots"]?["items"]?["properties"]?["style"]?["properties"]?["tilt"]
        #expect(tilt?["maximum"] == .number(SlotStyle.maxTilt))
        #expect(LayoutTool.definition().strict == false)
    }

    @Test func schemaHasNoIDFieldsAndClosesEveryObject() {
        func walk(_ value: JSONValue, path: String) {
            guard case let .object(fields) = value else { return }
            if case let .object(properties)? = fields["properties"] {
                #expect(properties["id"] == nil, "\(path) offers an id")
                #expect(fields["additionalProperties"] == .bool(false), "\(path) is open")
                for (key, sub) in properties { walk(sub, path: "\(path).\(key)") }
            }
            if let items = fields["items"] { walk(items, path: "\(path)[]") }
        }
        walk(LayoutTool.schema(artwork: ["a.png"]), path: "create_layout")
    }

    // MARK: Rendering

    @Test(arguments: [1, 2, 3, 4], [false, true])
    func generatedLayoutRenders(slots: Int, portrait: Bool) async throws {
        let (designer, _) = makeDesigner([LayoutArgs.call(LayoutArgs.grid(slots, portrait: portrait))])
        let reply = try await designer.send("Make it")
        guard case let .layout(layout, _) = reply.outcome else { Issue.record("expected a Layout, got \(reply.outcome)"); return }
        #expect(layout.slots.count == slots)
        #expect(layout.isPortrait == portrait)

        let image = CompositeRenderer().render(shots: sampleShots(slots), layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Garden party"))
        #expect(image.size == Layout.canvasSize(isPortrait: portrait))
        #expect(image.cgImage != nil)
    }

    @Test(arguments: [false, true])
    func generatedPrintDesignRenders(portrait: Bool) async throws {
        let design: JSONValue = .object([
            "look": .string(PrintLook.weddingEditorial.id), "kind": "collage",
            "panels": .array([.object([
                "frame": LayoutArgs.rect(0.03, 0.03, 0.94, 0.94),
                "lockup": LayoutArgs.rect(0.3, 0.82, 0.6, 0.12),
                "lockup_alone": LayoutArgs.rect(0.1, 0.82, 0.8, 0.12),
                "logo": LayoutArgs.rect(0.1, 0.82, 0.15, 0.12),
                "alignment": "leading",
            ])]),
        ])
        var args = LayoutArgs.grid(4, portrait: portrait, design: design)
        args["texts"] = .array([])
        let (designer, _) = makeDesigner([LayoutArgs.call(args)])
        let reply = try await designer.send("Wedding")
        guard case let .layout(layout, _) = reply.outcome else { Issue.record("expected a Layout, got \(reply.outcome)"); return }
        #expect(layout.design?.lookID == PrintLook.weddingEditorial.id)
        #expect(layout.design?.panels.first?.alignment == .leading)
        let image = CompositeRenderer().render(shots: sampleShots(4), layout: layout, overlay: nil,
                                               caption: FooterCaption(eventName: "Sam & Alex"), scale: 0.5)
        #expect(image.size.width == Layout.canvasSize(isPortrait: portrait).width * 0.5)
    }

    private func sampleShots(_ n: Int) -> [UIImage] {
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return (0..<n).map { i in
            UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400), format: format).image { context in
                colors[i % colors.count].setFill()
                context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
            }
        }
    }
}

/// The system prompt is a bundled text file; the numbers it states must match the code.
struct LayoutDesignerPromptTests {
    private let prompt: String

    init() throws { prompt = try LayoutDesigner.systemPrompt() }

    private func captures(_ pattern: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(prompt.startIndex..., in: prompt)
        let match = try #require(regex.firstMatch(in: prompt, range: range), "the prompt should state: \(pattern)")
        return (1..<match.numberOfRanges).map { String(prompt[Range(match.range(at: $0), in: prompt)!]) }
    }

    private func fractionUp(_ value: Double) -> String { String(format: "%.3f", (value * 1000).rounded(.up) / 1000) }

    @Test func bundledAndSaysToCallTheTool() {
        #expect(prompt.contains("create_layout"))
        #expect(prompt.contains("ask the Operator"))
        #expect(prompt.localizedCaseInsensitiveContains("theme"))
        #expect(prompt.localizedCaseInsensitiveContains("Never invent a font"))
    }

    @Test func canvasSizes() throws {
        let numbers = try captures(#"Canvas: (\d+) × (\d+) px landscape, (\d+) × (\d+) px portrait"#).map { Int($0)! }
        let landscape = Layout.canvasSize(isPortrait: false), portrait = Layout.canvasSize(isPortrait: true)
        #expect(numbers == [Int(landscape.width), Int(landscape.height), Int(portrait.width), Int(portrait.height)])
    }

    @Test func safeArea() throws {
        let inset = Double(LayoutPreset.safeAreaInset)
        #expect(try captures(#"Safe margin: (\d+) px"#) == [String(Int(inset))])
        #expect(Int(inset) == Int(LayoutValidator.Limits.safeAreaInset))
        let landscape = Layout.canvasSize(isPortrait: false)
        let (ofWidth, ofHeight) = (fractionUp(inset / landscape.width), fractionUp(inset / landscape.height))
        let stated = try captures(#"landscape canvas that is (0\.\d+) of the width and (0\.\d+) of the height; on a portrait canvas (0\.\d+) of the width and (0\.\d+) of the height"#)
        #expect(stated == [ofWidth, ofHeight, ofHeight, ofWidth])
    }

    @Test func maxShots() throws {
        #expect(try captures(#"Shots: 1 to (\d+) Shots per Layout"#) == [String(Layout.maxShots)])
        #expect(try captures(#"Shot index, 0 to (\d+)"#) == [String(Layout.maxShots - 1)])
    }

    @Test func photoSizeAndAspect() throws {
        #expect(try captures(#"at least (\d+) px \(0\.8 in\)"#) == [String(Int(LayoutValidator.Limits.minSlotLongEdge))])
        #expect(LayoutValidator.Limits.sonyAspect == 1.5)
        let k = Double(Layout.canvasSize(isPortrait: true).width / Layout.canvasSize(isPortrait: true).height) / LayoutValidator.Limits.sonyAspect
        #expect(try captures(#"height = (0\.\d+) × width on a portrait canvas"#) == [String(format: "%.3f", k)])
        let tall = Double(Layout.canvasSize(isPortrait: false).width / Layout.canvasSize(isPortrait: false).height) * LayoutValidator.Limits.sonyAspect
        #expect(try captures(#"2:3 photo has height = (\d+\.\d+) × width on a landscape canvas"#) == [String(format: "%.2f", tall)])
    }

    @Test func textAndContrast() throws {
        let stated = try captures(#"size at least (\d+) px \(8 pt\), never below (\d+) px \(6 pt\)"#)
        #expect(stated == [String(Int(LayoutValidator.Limits.legibleTextSize.rounded(.up))),
                           String(Int(LayoutValidator.Limits.minTextSize.rounded()))])
        let contrast = try captures(#"at least (\d(?:\.\d)?):1, never below (\d(?:\.\d)?):1"#)
        #expect(contrast == [String(format: "%.1f", LayoutValidator.Limits.goodContrast), String(Int(LayoutValidator.Limits.minContrast))])
    }

    /// A pixel number added to the prompt later must be one of the code's constants.
    @Test func everyPixelNumberIsAConstant() throws {
        let canvas = Layout.canvasSize(isPortrait: false)
        let known: Set<Int> = [Int(canvas.width), Int(canvas.height), Int(LayoutPreset.safeAreaInset),
                               Int(LayoutValidator.Limits.minSlotLongEdge),
                               Int(LayoutValidator.Limits.legibleTextSize.rounded(.up)),
                               Int(LayoutValidator.Limits.minTextSize.rounded())]
        let regex = try NSRegularExpression(pattern: #"(\d+) px"#)
        let matches = regex.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt))
        #expect(!matches.isEmpty)
        for match in matches {
            let number = Int(prompt[Range(match.range(at: 1), in: prompt)!])!
            #expect(known.contains(number), "\(number) px in the prompt is not one of the code's constants")
        }
    }
}
