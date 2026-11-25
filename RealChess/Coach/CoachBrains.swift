import CoachCore
import Foundation
import FoundationModels

/// Writes the coach's words for a brief.
protocol CoachBrain: Sendable {
    var name: String { get }
    func reply(to brief: CoachBrief) async throws -> CoachReply
}

/// Claude writes the coach's words for a brief, through the shared Claude client and its endpoint.
struct ClaudeBrain: CoachBrain {
    let client: ClaudeClient

    var name: String { "Claude" }

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        let text = try await client.structured(system: PromptBuilder.instructions(learningNotation: brief.notation),
                                               message: PromptBuilder.userMessage(for: brief),
                                               schema: CoachReply.jsonSchema(refIDs: brief.refs.map(\.id)))
        return try JSONDecoder().decode(CoachReply.self, from: Data(text.utf8))
    }
}

@Generable
struct GeneratedCoachReply {
    @Guide(description: "What the coach says out loud: one or two short sentences of plain words, with no chess notation or square names.")
    var say: String

    @Guide(description: "Ids of the pieces the reply talks about, taken from the list of pieces you may highlight.")
    var highlight: [String]
}

/// Apple's on-device model. Experimental: its replies are checked like any other and replaced when they fail.
struct OnDeviceBrain: CoachBrain {
    var name: String { "On-device model" }

    static var isAvailable: Bool {
        SystemLanguageModel.default.availability == .available
    }

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        let session = LanguageModelSession(instructions: PromptBuilder.compactInstructions)
        let response = try await session.respond(
            to: PromptBuilder.compactBrief(for: brief),
            generating: GeneratedCoachReply.self
        )
        return CoachReply(
            say: response.content.say,
            highlight: response.content.highlight,
            arrowFrom: brief.arrow?.fromID ?? "",
            arrowTo: brief.arrow?.toID ?? ""
        )
    }
}
