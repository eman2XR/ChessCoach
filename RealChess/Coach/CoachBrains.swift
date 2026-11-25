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
    /// The side the coach plays when the coach is also the opponent: the facts then name owners, and Claude
    /// speaks of that side's pieces as its own.
    var coach: Side?
    /// Whether a joke is welcome this time, and the coach's recent lines.
    var cues = ""

    var name: String { "Claude" }

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        var system = PromptBuilder.instructions(learningNotation: brief.notation)
        var message = PromptBuilder.userMessage(for: brief)
        system += "\n\n" + CoachMoveChoice.personality
        if let coach {
            system += "\n\nYou are also the student's opponent: you play \(coach.rawValue). The facts name owners as \"the coach\" and \"the student\" only so you know whose piece is whose. The coach's pieces are yours: say \"my knight\". The student's are theirs: say \"your bishop\". Never call either side by its color or say \"the coach\" or \"the student\" out loud. \(CoachMoveChoice.squareRule)"
            message = PerspectiveRewriter.labeled(message, coach: coach)
        }
        if !cues.isEmpty { message += "\n" + cues }
        let text = try await client.structured(system: system,
                                               message: message,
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
