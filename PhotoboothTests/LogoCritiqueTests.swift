import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

// Ask the assistant in the Logo lab. Every request goes to `FakeAssistantProvider`:
// nothing here reaches the network.

private func treatment(colour: String = "ivory", custom: String? = nil, backing: String = "none", reason: String = "Reads well.") -> String {
    let customJSON = custom.map { "\"\($0)\"" } ?? "null"
    return #"{"remove_background": false, "clear_haze": true, "trim": true, "colour": "\#(colour)", "custom_colour": \#(customJSON), "#
        + #""backing": "\#(backing)", "reason": "\#(reason)"}"#
}

private func arguments(corner: String = treatment(), paper: String = treatment(), start: String = treatment(),
                       thankYou: String = treatment(), defaultTreatment: String = treatment()) -> String {
    #"{"corner": \#(corner), "paper": \#(paper), "start": \#(start), "thank_you": \#(thankYou), "default": \#(defaultTreatment)}"#
}

struct LogoTreatmentToolTests {
    @Test func theDemoPickIsValidForAnyLogo() throws {
        guard case let .pick(pick) = LogoTreatmentTool.decode(DemoLogoPick.arguments, offersDiscAndPlate: false) else {
            Issue.record("the demo pick was rejected"); return
        }
        #expect(pick.places[.corner]?.treatment == LogoTreatment(colour: .white, backing: .halo))
        #expect(pick.places[.paper]?.treatment == .original)
        #expect(pick.defaultChoice.treatment == LogoTreatment(colour: .ivory))
        #expect(pick.places[.thankYou]?.reason == "The outline keeps it clear over the blurred camera view.")
    }

    @Test func aValidAnswerDecodesEveryField() throws {
        let args = arguments(corner: treatment(colour: "custom", custom: "#aa3366", backing: "disc_dark"))
        guard case let .pick(pick) = LogoTreatmentTool.decode(args, offersDiscAndPlate: true) else {
            Issue.record("rejected"); return
        }
        let corner = try #require(pick.places[.corner]?.treatment)
        #expect(corner == LogoTreatment(clean: .init(clearHaze: true, trim: true), colour: .custom("#AA3366"), backing: .disc(.dark)))
        #expect(pick.places.count == 4)
    }

    @Test func anUnknownColourIsRejectedWithAPlainReason() {
        guard case let .rejected(problems) = LogoTreatmentTool.decode(arguments(start: treatment(colour: "gold")), offersDiscAndPlate: true) else {
            Issue.record("accepted"); return
        }
        #expect(problems == [#"start.colour is "gold", which isn't allowed; use one of: original, ivory, white, black, ink, accent, custom."#])
    }

    @Test func aDiscIsRejectedForALogoThatIsntRoundOrSquare() {
        let args = arguments(paper: treatment(backing: "plate_light"))
        guard case let .rejected(problems) = LogoTreatmentTool.decode(args, offersDiscAndPlate: false) else {
            Issue.record("accepted"); return
        }
        #expect(problems.count == 1)
        #expect(problems[0].hasPrefix("paper.backing is plate_light, but discs and plates are only for a round or square mark"))
        if case .rejected = LogoTreatmentTool.decode(args, offersDiscAndPlate: true) { Issue.record("a round mark may have a plate") }
    }

    @Test func aMissingPlaceAnExtraFieldAndAHalfSetColourAreEachNamed() {
        let missing = #"{"corner": \#(treatment()), "paper": \#(treatment()), "start": \#(treatment()), "default": \#(treatment()), "redraw": true}"#
        guard case let .rejected(problems) = LogoTreatmentTool.decode(missing, offersDiscAndPlate: true) else {
            Issue.record("accepted"); return
        }
        #expect(problems.contains("thank_you is missing; it is required."))
        #expect(problems.contains { $0.hasPrefix("redraw is not a suggest_logo_treatment field; use only:") })

        guard case let .rejected(colour) = LogoTreatmentTool.decode(arguments(corner: treatment(colour: "custom")), offersDiscAndPlate: true)
        else { Issue.record("accepted"); return }
        #expect(colour == ["corner.custom_colour is null, but colour is custom; send a #RRGGBB colour."])

        guard case let .rejected(hex) = LogoTreatmentTool.decode(arguments(corner: treatment(colour: "custom", custom: "purple")),
                                                                 offersDiscAndPlate: true)
        else { Issue.record("accepted"); return }
        #expect(hex == [#"corner.custom_colour is "purple"; it must be a #RRGGBB hex colour."#])

        guard case .rejected = LogoTreatmentTool.decode("not json", offersDiscAndPlate: true) else { Issue.record("accepted"); return }
    }

    /// OpenAI's strict mode: every object closed, every property required.
    @Test func theSchemaMeetsStrictMode() {
        func check(_ schema: JSONValue, path: String) {
            guard schema["type"] == .string("object") else { return }
            #expect(schema["additionalProperties"] == .bool(false), "\(path)")
            guard case let .object(properties)? = schema["properties"], case let .array(required)? = schema["required"] else {
                Issue.record("\(path) has no properties"); return
            }
            #expect(Set(required.compactMap(\.string)) == Set(properties.keys), "\(path)")
            for (key, sub) in properties { check(sub, path: "\(path).\(key)") }
        }
        check(LogoTreatmentTool.schema, path: "")
        #expect(LogoTreatmentTool.definition.strict)
    }
}

@Suite(.serialized)
@MainActor
struct LogoCriticTests {
    private let parts: [AssistantContentPart] = [.text("The Event."), .image(.png(Data([1, 2, 3])))]

    @Test func aValidSuggestionIsOneRequestWithTheImagesAndTheToolOnly() async throws {
        let fake = FakeAssistantProvider(replies: [.toolCall(LogoTreatmentTool.name, arguments: DemoLogoPick.arguments)])
        let outcome = try await LogoCritic(provider: fake).ask(parts, offersDiscAndPlate: false)
        guard case let .pick(pick) = outcome else { Issue.record("no pick: \(outcome)"); return }
        #expect(pick.defaultChoice.treatment == LogoTreatment(colour: .ivory))
        #expect(fake.sent.count == 1)
        #expect(fake.sent[0].conversation.messages == [.userContent(parts)])
        #expect(fake.sent[0].tools.map(\.name) == [LogoTreatmentTool.name])
    }

    @Test func anInvalidAnswerGetsOneRepairTurnWithItsProblems() async throws {
        let fake = FakeAssistantProvider(replies: [
            .toolCall(LogoTreatmentTool.name, arguments: arguments(corner: treatment(colour: "gold")), id: "bad"),
            .toolCall(LogoTreatmentTool.name, arguments: arguments()),
        ])
        let outcome = try await LogoCritic(provider: fake).ask(parts, offersDiscAndPlate: false)
        guard case .pick = outcome else { Issue.record("no pick: \(outcome)"); return }
        #expect(fake.sent.count == 2)
        let repair = fake.sent[1].conversation.messages
        #expect(repair.first == .userContent(parts))
        guard case let .toolResult(callID, output)? = repair.last else { Issue.record("no tool result"); return }
        #expect(callID == "bad")
        #expect(output.contains(#"corner.colour is "gold""#))
    }

    @Test func aSecondInvalidAnswerIsRejectedWithAReasonAndNoThirdRequest() async throws {
        let bad = arguments(start: treatment(backing: "disc_light"))
        let fake = FakeAssistantProvider(replies: [.toolCall(LogoTreatmentTool.name, arguments: bad), .toolCall(LogoTreatmentTool.name, arguments: bad)])
        let outcome = try await LogoCritic(provider: fake).ask(parts, offersDiscAndPlate: false)
        guard case let .rejected(problems) = outcome else { Issue.record("accepted"); return }
        #expect(problems.first?.hasPrefix("start.backing is disc_light") == true)
        #expect(fake.sent.count == 2)
    }

    @Test func aTextOnlyAnswerIsNotASuggestion() async throws {
        let fake = FakeAssistantProvider(replies: [.text("Looks great!"), .text("Really great.")])
        let outcome = try await LogoCritic(provider: fake).ask(parts, offersDiscAndPlate: false)
        #expect(outcome == .rejected(["The assistant answered without suggesting a version."]))
        #expect(fake.sent.count == 2)
    }

    @Test func aProviderErrorIsThrown() async {
        let fake = FakeAssistantProvider(replies: [.failure(.imagesUnsupported("gpt-text"))])
        await #expect(throws: AssistantError.imagesUnsupported("gpt-text")) {
            try await LogoCritic(provider: fake).ask(parts, offersDiscAndPlate: false)
        }
    }
}

struct LogoCritiquePayloadTests {
    private func photo(_ colour: UIColor, size: CGSize = CGSize(width: 1200, height: 800)) throws -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return try #require(UIGraphicsImageRenderer(size: size, format: format).image { context in
            colour.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
    }

    private func logo() throws -> UIImage {
        try #require(LogoLabSample.ringLogoPNG().flatMap { UIImage(data: $0) })
    }

    @Test func guestShotsAreNeverSentAndEveryOtherSourceIs() throws {
        let backdrops = [
            LogoBackdrop(id: "shot-1", source: .eventShot(UUID()), name: "Shot 1", image: try photo(.red)),
            LogoBackdrop(id: "kept-a", source: .fromPhotos, name: "From Photos", image: try photo(.blue)),
            LogoBackdrop(id: "shot-2", source: .eventShot(UUID()), name: "Shot 2", image: try photo(.green)),
            LogoBackdrop(id: "kept-b", source: .venueTestShot, name: "Venue test shot", image: try photo(.gray)),
            LogoBackdrop(id: "sample-busyPattern", source: .sample(.busyPattern), name: "Busy pattern", image: try photo(.white)),
        ]
        let original = try logo()
        let payload = LogoCritiquePayload.make(original: original, versions: [(LogoTreatment(colour: .ivory), original)],
                                               backdrops: backdrops, context: "ctx")
        #expect(payload.withheldShots == 2)
        #expect(payload.backdrops.map(\.title) == ["From Photos", "Venue test shot", "Busy pattern"])
        #expect(!payload.items.contains { if case .backdrop(.eventShot) = $0.kind { true } else { false } })
        #expect(payload.logo != nil)
        #expect(payload.versions.count == 1)

        // The message carries exactly the listed images, each after its label, after the context.
        let images = payload.parts.compactMap { if case let .image(image) = $0 { image } else { nil } }
        #expect(images == payload.images)
        #expect(images.count == 5)
        #expect(payload.parts.first == .text("ctx"))
        #expect(payload.logo?.image.mimeType == "image/png")
        #expect(payload.backdrops.allSatisfy { $0.image.mimeType == "image/jpeg" })
    }

    @Test func imagesAreDownscaled() throws {
        let original = try logo()
        let payload = LogoCritiquePayload.make(
            original: original, versions: [(.original, original)],
            backdrops: [LogoBackdrop(id: "kept-a", source: .fromPhotos, name: "From Photos", image: try photo(.blue, size: CGSize(width: 2400, height: 1600)))],
            context: "")
        for item in payload.items {
            let image = try #require(UIImage(data: item.image.data))
            let limit = CGFloat(item.kind == .version(.original) ? LogoCritiquePayload.versionPixel : LogoCritiquePayload.maxPixel)
            #expect(max(image.size.width, image.size.height) <= limit, "\(item.title)")
        }
    }

    @Test func atMostSixPhotosAndSixVersions() throws {
        let original = try logo()
        let many = try (0..<9).map { LogoBackdrop(id: "kept-\($0)", source: .fromPhotos, name: "P\($0)", image: try photo(.blue, size: CGSize(width: 40, height: 30))) }
        let versions = (0..<9).map { (LogoTreatment(colour: .custom(String(format: "#0000%02X", $0))), original) }
        let payload = LogoCritiquePayload.make(original: original, versions: versions, backdrops: many, context: "")
        #expect(payload.backdrops.count == LogoCritiquePayload.maxBackdrops)
        #expect(payload.versions.count == LogoCritiquePayload.maxVersions)
    }
}

@Suite(.serialized)
@MainActor
struct LogoLabAskTests {
    @Test func theButtonHidesWithoutAKeyAndIsDisabledOfflineWithItsReason() {
        typealias Model = LogoLabModel
        #expect(Model.askAvailability(keySaved: false, online: true, hasSuggestion: true, busy: false) == .hidden)
        #expect(Model.askAvailability(keySaved: false, online: false, hasSuggestion: true, busy: false) == .hidden)
        #expect(Model.askAvailability(keySaved: true, online: false, hasSuggestion: true, busy: false) == .disabled(reason: "No internet connection"))
        #expect(Model.askAvailability(keySaved: true, online: true, hasSuggestion: false, busy: false)
            == .disabled(reason: "Wait for the lab's own suggestions"))
        #expect(Model.askAvailability(keySaved: true, online: true, hasSuggestion: true, busy: false) == .ready)

        // No assistant at all: hidden whatever the key says.
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        #expect(LogoLabModel(store: store).askAvailability(keySaved: true, online: true) == .hidden)
    }

    @Test func theRequestCarriesWhatTheSheetListsAndAValidPickBecomesACandidate() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        LogoLabSample.seed(store)
        let fake = FakeAssistantProvider(replies: [.toolCall(LogoTreatmentTool.name, arguments: DemoLogoPick.arguments)])
        let model = LogoLabModel(store: store, assistant: fake)
        await model.start()
        #expect(model.askAvailability(keySaved: true, online: true) == .ready)
        let before = store.event.logoVariants

        await model.prepareAsk()
        let payload = try #require(model.askPayload)
        #expect(fake.sent.isEmpty, "nothing goes before Send")
        #expect(payload.logo != nil)
        #expect(!payload.versions.isEmpty)
        #expect(payload.backdrops.contains { $0.kind == .backdrop(.fromPhotos) })
        #expect(!payload.items.contains { if case .backdrop(.eventShot) = $0.kind { true } else { false } })
        #expect(payload.context.contains("The logo is drawn at the corner, the paper panel, the start screen, the thank-you screen."))

        model.sendAsk()
        await model.finishAsk()
        #expect(model.assistantMessage == nil)
        #expect(fake.sent.count == 1)
        guard case let .userContent(parts)? = fake.sent.first?.conversation.messages.first else { Issue.record("no images sent"); return }
        let sent = parts.compactMap { if case let .image(image) = $0 { image } else { nil } }
        #expect(sent == payload.images)

        // The pick is one more candidate where it is new, scored like the rest, and nothing is applied.
        let pick = try #require(model.assistantPick)
        let corner = LogoTreatment(colour: .white, backing: .halo)
        #expect(pick.places[.corner]?.treatment == corner)
        #expect(model.candidates(for: .corner).first == corner)
        #expect(model.score(.corner, corner) != nil)
        #expect(model.score(.thankYou, LogoTreatment(colour: .ivory, backing: .halo)) != nil)
        #expect(model.candidates.contains(pick.defaultChoice.treatment))
        #expect(store.event.logoVariants == before, "the assistant's pick is never applied by itself")

        // The Operator applies it with the usual choose and make-default.
        model.choose(corner, for: .corner)
        #expect(store.event.logoVariants.treatment(for: .corner) == corner)
        model.makeDefault(pick.defaultChoice.treatment)
        #expect(store.event.logoVariants.defaultTreatment == pick.defaultChoice.treatment)
    }

    @Test func anInvalidAnswerIsRejectedWithAReasonAndAddsNoCandidate() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        LogoLabSample.seed(store)
        let bad = arguments(corner: treatment(colour: "gold"))
        let fake = FakeAssistantProvider(replies: [.toolCall(LogoTreatmentTool.name, arguments: bad), .toolCall(LogoTreatmentTool.name, arguments: bad)])
        let model = LogoLabModel(store: store, assistant: fake)
        await model.start()
        let candidates = model.candidates
        await model.prepareAsk()
        model.sendAsk()
        await model.finishAsk()
        #expect(model.assistantPick == nil)
        #expect(model.candidates == candidates)
        let message = try #require(model.assistantMessage)
        #expect(message.hasPrefix("The assistant's answer couldn't be used: corner.colour is \"gold\""))
        #expect(fake.sent.count == 2)
    }

    @Test func aModelThatCantSeeImagesShowsAClearMessage() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        LogoLabSample.seed(store)
        let fake = FakeAssistantProvider(replies: [.failure(.imagesUnsupported("gpt-text-only"))])
        let model = LogoLabModel(store: store, assistant: fake)
        await model.start()
        await model.prepareAsk()
        model.sendAsk()
        await model.finishAsk()
        #expect(model.assistantMessage == AssistantError.imagesUnsupported("gpt-text-only").message)
        #expect(!model.isAsking)
    }

    @Test func cancellingTheSheetSendsNothing() async throws {
        let store = LogoBackdropsTests.makeStore()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        LogoLabSample.seed(store)
        let fake = FakeAssistantProvider()
        let model = LogoLabModel(store: store, assistant: fake)
        await model.start()
        await model.prepareAsk()
        #expect(model.askPayload != nil)
        model.cancelAsk()
        #expect(model.askPayload == nil)
        model.sendAsk()
        await model.finishAsk()
        #expect(fake.sent.isEmpty)
    }
}
