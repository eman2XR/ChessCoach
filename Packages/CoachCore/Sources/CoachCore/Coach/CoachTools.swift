import Foundation

/// A coach capability described for tool calling. The pipeline calls these in code; a realtime voice
/// session can expose the same definitions as function tools.
public struct CoachToolDefinition: Sendable, Hashable {
    public let name: String
    public let description: String
    /// JSON schema of the arguments.
    public let parametersSchema: String
}

public enum CoachTools {
    public static let analyzePosition = CoachToolDefinition(
        name: "analyze_position",
        description: "Returns the coaching facts for the current position: threats, chances, opening and relevant principles.",
        parametersSchema: #"{"type":"object","properties":{},"additionalProperties":false}"#
    )

    public static let evaluateMove = CoachToolDefinition(
        name: "evaluate_move",
        description: "Evaluates a move the student asks about and returns its quality and the opponent's best answer.",
        parametersSchema: #"{"type":"object","properties":{"move":{"type":"string","description":"The move in SAN, for example Nf3."}},"required":["move"],"additionalProperties":false}"#
    )

    public static let giveHint = CoachToolDefinition(
        name: "give_hint",
        description: "Returns a hint for the student's move: level 1 is the idea, 2 the piece, 3 the move.",
        parametersSchema: #"{"type":"object","properties":{"level":{"type":"integer","minimum":1,"maximum":3}},"required":["level"],"additionalProperties":false}"#
    )

    public static let showLine = CoachToolDefinition(
        name: "show_line",
        description: "Draws one of the known lines on the board with arrows.",
        parametersSchema: #"{"type":"object","properties":{"line_id":{"type":"string","enum":["best","refutation","threat","opportunity","played","candidate"]}},"required":["line_id"],"additionalProperties":false}"#
    )

    public static let all = [analyzePosition, evaluateMove, giveHint, showLine]
}
