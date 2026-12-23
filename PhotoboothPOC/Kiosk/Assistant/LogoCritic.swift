import Foundation

/// Ask the assistant, in the Logo lab: one request with the logo, its rendered versions and
/// the backdrops the Operator confirmed (`LogoCritiquePayload`), answered with one `suggest_logo_treatment`
/// call. The call is checked by `LogoTreatmentTool`; on problems they go back as the tool result for
/// at most `maxRepairs` repair turn. Nothing is applied here: the screen offers the pick as a candidate.
@MainActor
final class LogoCritic {
    /// Repair turns after a rejected call. Each turn re-sends the images, so one is the cap.
    static let maxRepairs = 1

    enum Outcome: Hashable, Sendable {
        case pick(LogoAssistantPick)
        /// The answer couldn't be used; `problems` are the last ones found, in plain words.
        case rejected([String])
    }

    static let systemPrompt = """
        You advise a photo booth Operator on how to show their Event's logo so it reads well where the booth draws it. \
        You get the original logo, versions the app has already rendered with what its own contrast check measured, \
        and photos of the room or sample backgrounds. Guests' photos are never included.

        The places: the corner (a small logo over each printed photo), the paper panel (on a printed template's paper), \
        the start screen (the Look's dark or light ground) and the thank-you screen (the camera view, blurred and dimmed).

        Answer only by calling suggest_logo_treatment once, with a treatment for every place and a default. You only pick \
        settings: the app applies them to the original artwork, so the lettering stays exact. Never describe a new or \
        redrawn logo. Keep the logo as close to its original as reads well; prefer the original colours when they read well. \
        Each reason is one short, plain sentence for the Operator.
        """

    let provider: any AssistantProvider
    private(set) var conversation = AssistantConversation(systemPrompt: LogoCritic.systemPrompt)
    /// Provider requests made: the Operator's spend.
    private(set) var turnCount = 0

    init(provider: any AssistantProvider) {
        self.provider = provider
    }

    /// Sends `parts` (text and images, exactly what the Operator was shown) and runs the reply, and at most
    /// one repair, to an outcome. Throws an `AssistantError` from the provider, or `CancellationError`.
    func ask(_ parts: [AssistantContentPart], offersDiscAndPlate: Bool) async throws -> Outcome {
        conversation = AssistantConversation(systemPrompt: Self.systemPrompt, messages: [.userContent(parts)])
        var repairs = 0
        while true {
            try Task.checkCancellation()
            turnCount += 1
            var text = ""
            var calls: [AssistantToolCall] = []
            for try await event in provider.send(conversation, tools: [LogoTreatmentTool.definition]) {
                switch event {
                case let .textDelta(delta): text += delta
                case let .toolCall(call): calls.append(call)
                case .done: break
                }
            }
            try Task.checkCancellation()
            if !text.isEmpty { conversation.messages.append(.assistant(text)) }

            let problems: [String]
            if let call = calls.first {
                switch evaluate(call, offersDiscAndPlate: offersDiscAndPlate) {
                case let .pick(pick): return .pick(pick)
                case let .rejected(found): problems = found
                }
                for (index, call) in calls.enumerated() {
                    conversation.messages.append(.toolCall(call))
                    let output = index == 0
                        ? Self.repairOutput(problems, repairsLeft: repairs < Self.maxRepairs)
                        : "Ignored: send one tool call."
                    conversation.messages.append(.toolResult(callID: call.id, output: output))
                }
            } else {
                problems = ["The assistant answered without suggesting a version."]
                conversation.messages.append(.user("Answer by calling \(LogoTreatmentTool.name)."))
            }
            guard repairs < Self.maxRepairs else { return .rejected(problems) }
            repairs += 1
        }
    }

    private func evaluate(_ call: AssistantToolCall, offersDiscAndPlate: Bool) -> LogoTreatmentTool.DecodeResult {
        guard call.name == LogoTreatmentTool.name else {
            return .rejected(["There is no tool named \"\(call.name)\"; call \(LogoTreatmentTool.name)."])
        }
        return LogoTreatmentTool.decode(call.arguments, offersDiscAndPlate: offersDiscAndPlate)
    }

    static func repairOutput(_ problems: [String], repairsLeft: Bool) -> String {
        let header = repairsLeft
            ? "Rejected: fix every problem below and call \(LogoTreatmentTool.name) again with every place and the default."
            : "Rejected, and no repairs are left; the Operator sees these problems."
        return ([header] + problems.map { "- \($0)" }).joined(separator: "\n")
    }
}
