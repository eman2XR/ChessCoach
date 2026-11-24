import Foundation

/// Why the coach is being asked to speak.
public enum MomentKind: String, Codable, Sendable {
    case gameStart
    case playerMove
    case opponentMove
    case hint
    case question
    case gameOver
}

/// A line the coach can show on the board with an arrow.
public struct ShowableLine: Codable, Sendable, Hashable {
    /// One of "best", "refutation", "threat", "opportunity", "played" or "candidate".
    public var id: String
    public var label: String
    public var san: [String]
    public var uci: [String]
}

/// A move the student asked about, evaluated by the engine.
public struct CandidateCheck: Codable, Sendable, Hashable {
    public var san: String
    public var uci: String
    public var assessment: MoveAssessment?
    /// The opponent's best answer after the candidate move.
    public var reply: LineStory?

    public init(san: String, uci: String, assessment: MoveAssessment?, reply: LineStory?) {
        self.san = san
        self.uci = uci
        self.assessment = assessment
        self.reply = reply
    }
}

/// Everything the coach knows at one moment of the game. This is the only input a language model receives.
public struct CoachMoment: Codable, Sendable {
    public var kind: MomentKind
    public var playerSide: Side
    public var sideToMove: Side
    public var moveNumber: Int
    public var phase: GamePhase
    public var fen: String
    /// The position before the last move, when there was one.
    public var fenBefore: String?
    /// Whether the last move was one anyone would make: a recapture, getting out of check, or saving an attacked piece.
    public var isObviousMove = false
    /// The student's move took a piece that was free, so it gets a short word rather than big praise.
    public var tookFreePiece = false
    /// Stockfish's evaluation of the position now, from the student's side.
    public var playerScore: EngineScore?
    /// The last move in engine notation.
    public var lastMoveUCI: String?
    public var opening: OpeningInfo?
    public var openingIsNew: Bool
    public var openingIdeas: OpeningIdeas?
    /// SAN of the move that produced the current position.
    public var lastMove: String?
    public var lastMoveBy: Side?
    public var assessment: MoveAssessment?
    /// Facts created by the student's own move, such as a fork it set up.
    public var playedLine: LineStory?
    /// Pieces the student's move left loose.
    public var leftHanging: [Motif]
    /// The move the student should have played, or the student's best move now for hints.
    public var bestLine: LineStory?
    /// The opponent's best answer to the student's move.
    public var refutation: LineStory?
    /// What the opponent threatens in the current position.
    public var threat: LineStory?
    /// A strong tactic available to the student right now.
    public var opportunity: LineStory?
    public var features: PositionFeatures
    public var playerWinProbability: Double?
    public var mistakeThemes: [String]
    public var principles: [Principle]
    public var motifGuides: [MotifGuide]
    public var endgameGuide: EndgameGuide?
    public var recurringThemes: [String]
    /// Finished games before this one.
    public var gamesPlayed = 0
    public var hintLevel: Int?
    public var question: String?
    public var candidates: [CandidateCheck]
    public var recentCoachLines: [String]
    public var showableLines: [ShowableLine]
    /// Every move, in SAN, that the coach is allowed to mention.
    public var mentionableMoves: [String]
    public var result: String?
    /// What the lesson is about, said at the start of a game, or a summary said at its end.
    public var lessonNotes: [String] = []
}

/// What the coach says, and which pieces it points at while saying it.
public struct CoachReply: Codable, Sendable, Hashable {
    public var say: String
    /// Ids of `BoardRef`s to light up on the board.
    public var highlight: [String]
    /// Id of the ref the arrow starts at, or empty for no arrow.
    public var arrowFrom: String
    /// Id of the ref the arrow points to, or empty for no arrow.
    public var arrowTo: String

    public init(say: String, highlight: [String] = [], arrowFrom: String = "", arrowTo: String = "") {
        self.say = say
        self.highlight = highlight
        self.arrowFrom = arrowFrom
        self.arrowTo = arrowTo
    }

    enum CodingKeys: String, CodingKey {
        case say
        case highlight
        case arrowFrom = "arrow_from"
        case arrowTo = "arrow_to"
    }

    /// JSON schema for structured output. Ref ids are listed so the model can only point at known pieces.
    public static func jsonSchema(refIDs: [String]) -> [String: Any] {
        let ids = refIDs.isEmpty ? [""] : refIDs
        return [
            "type": "object",
            "properties": [
                "say": [
                    "type": "string",
                    "description": "What the coach says out loud, in plain words without chess notation or square names.",
                ],
                "highlight": [
                    "type": "array",
                    "items": ["type": "string", "enum": ids],
                    "description": "Ids of the pieces or squares the reply talks about.",
                ],
                "arrow_from": [
                    "type": "string",
                    "enum": [""] + refIDs,
                    "description": "Id where the arrow starts, or an empty string for no arrow.",
                ],
                "arrow_to": [
                    "type": "string",
                    "enum": [""] + refIDs,
                    "description": "Id the arrow points to, or an empty string for no arrow.",
                ],
            ],
            "required": ["say", "highlight", "arrow_from", "arrow_to"],
            "additionalProperties": false,
        ]
    }
}
