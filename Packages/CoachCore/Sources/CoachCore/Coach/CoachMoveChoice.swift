import Foundation

/// The coach's move chosen by a language model from the engine's candidates. The engine guarantees every candidate
/// is sound; the model picks one that suits the student and says why, so it always knows the reason for its own
/// move.
public enum CoachMoveChoice {
    /// One of the engine's moves for the coach, with the line it expects.
    public struct Candidate: Sendable {
        public var uci: String
        public var san: String
        /// The engine's score for the coach after this move.
        public var score: EngineScore
        /// The expected continuation in SAN, starting with this move.
        public var line: [String]

        public init(uci: String, san: String, score: EngineScore, line: [String]) {
            self.uci = uci
            self.san = san
            self.score = score
            self.line = line
        }
    }

    /// The model's answer: one of the candidates, and what the coach says before playing it.
    public struct Choice: Codable, Sendable {
        public var move: String
        public var say: String
    }

    /// The engine's top lines in the coach's position, as candidates.
    public static func candidates(from analysis: EngineAnalysis, limit: Int = 5) -> [Candidate] {
        var seen = Set<String>()
        return analysis.lines.prefix(limit).compactMap { line in
            guard let first = line.moves.first, seen.insert(first).inserted,
                  let san = SANFormatter.san(for: first, from: analysis.fen) else { return nil }
            return Candidate(uci: first, san: san, score: line.score, line: SANFormatter.san(for: Array(line.moves.prefix(8)), from: analysis.fen))
        }
    }

    public static let system = """
    You are a chess coach and also the student's opponent, sitting across the board. Stockfish has proposed your \
    candidate moves; every one is sound. Choose one. Then decide whether it is worth explaining to a player at the \
    student's level: only when the move is interesting for them, such as a tactic, a threat or trap, punishing \
    their mistake, a clear change of plan, or an endgame idea. Routine moves get no comment at all: normal opening \
    development, recaptures, simple king or pawn moves, and anything a club player would play without thinking. \
    Most moves are routine, so leave "say" empty most of the time. When it is worth it, say out loud, in one or two \
    short sentences, why you play it. Pick for teaching: against a club player you may choose a slightly gentler candidate that sets a \
    learnable problem, keeps the game instructive, or fits what the student is practicing, but don't throw away a \
    winning position or walk into a lost one. Explain your move only from its line and the board: what it does, \
    threatens or prepares, or the problem it sets. Speak to the student as "you" and of your own pieces as "my". Say \
    moves in words, for example "knight to f5", never in notation. Don't reveal the rest of your plan move by move, \
    don't comment on the student's last move, and don't mention Stockfish, the engine or candidates.
    """

    /// What the model reads for this move: the game notes, the student's level and focus, and the candidates.
    public static func message(notes: String, candidates: [Candidate], studentRating: Int, theme: String?) -> String {
        var parts = [notes, "The student is rated about \(studentRating)."]
        if let theme { parts.append("The student is practicing: \(LessonBuilder.themeTitle(theme).lowercased()).") }
        parts.append("Your candidates, best first (scores are for you, + is good for you):")
        for (index, candidate) in candidates.enumerated() {
            parts.append("\(index + 1). \(candidate.san) (\(SpokenNotation.speak(san: candidate.san))), score \(candidate.score.shortDescription), line: \(candidate.line.joined(separator: " "))")
        }
        parts.append("Choose one. Explain it only if it is interesting at the student's level; otherwise leave say empty.")
        return parts.joined(separator: "\n")
    }

    /// Structured output: the move must be one of the candidates.
    public static func jsonSchema(for candidates: [Candidate]) -> [String: Any] {
        [
            "type": "object",
            "properties": [
                "move": ["type": "string", "enum": candidates.map(\.san), "description": "The chosen candidate, exactly as listed."],
                "say": ["type": "string", "description": "What you say out loud before playing it, one or two short sentences, or an empty string for a routine move."],
            ],
            "required": ["move", "say"],
            "additionalProperties": false,
        ]
    }

    /// The candidate the model chose, or nil when its answer isn't one of them.
    public static func chosen(_ choice: Choice, from candidates: [Candidate]) -> Candidate? {
        candidates.first { $0.san == choice.move.trimmingCharacters(in: .whitespaces) }
    }
}
