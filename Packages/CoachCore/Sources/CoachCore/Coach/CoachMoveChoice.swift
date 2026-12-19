import Foundation

/// The coach's move chosen by a language model from the engine's candidates, which are held to about the
/// student's level. The model picks one that suits the student and says why, so it always knows the reason for its
/// own move, and each candidate says what it costs, so a weaker move is never explained as a good one.
public enum CoachMoveChoice {
    /// One of the engine's moves for the coach, with the line it expects.
    public struct Candidate: Sendable {
        public var uci: String
        public var san: String
        /// The engine's score for the coach after this move.
        public var score: EngineScore
        /// The expected continuation in SAN, starting with this move.
        public var line: [String]
        /// The same continuation replayed on the board, move by move in words with each piece's owner, so the
        /// model never has to work out from notation whose piece stands where.
        public var lineInWords: [String]
        /// How much worse than the engine's best move this one is, in centipawns.
        public var cost: Int
        /// For a capture the student can answer by taking back: that line on the board, and the score after it.
        public var ifTakenBack: (words: [String], score: EngineScore)?

        public init(uci: String, san: String, score: EngineScore, line: [String], lineInWords: [String] = [], cost: Int = 0) {
            self.uci = uci
            self.san = san
            self.score = score
            self.line = line
            self.lineInWords = lineInWords
            self.cost = cost
        }

        /// A move that gives away at least most of a pawn compared with the best one.
        public var isMistake: Bool { cost >= 80 }
    }

    /// The model's answer: one of the candidates, what the coach says before playing it, and, for a trap, what to
    /// explain after the student's reply.
    public struct Choice: Codable, Sendable {
        public var move: String
        public var say: String
        public var trap: String?
    }

    /// The engine's lines in the coach's position, as candidates, each priced against `best`, the score of the
    /// engine's best move.
    public static func candidates(from analysis: EngineAnalysis, student: Side, best: EngineScore? = nil, limit: Int = 5) -> [Candidate] {
        let top = (best ?? analysis.best?.score).map(GameStanding.centipawns)
        var seen = Set<String>()
        return analysis.lines.prefix(limit).compactMap { line in
            guard let first = line.moves.first, seen.insert(first).inserted,
                  let san = SANFormatter.san(for: first, from: analysis.fen) else { return nil }
            let moves = Array(line.moves.prefix(6))
            return Candidate(uci: first, san: san, score: line.score, line: SANFormatter.san(for: moves, from: analysis.fen),
                             lineInWords: inWords(moves, from: analysis.fen, coach: student.opponent),
                             cost: top.map { max(0, $0 - GameStanding.centipawns(line.score)) } ?? 0)
        }
    }

    /// A line replayed on the board: each move in words, with whose piece moves, what it takes, and checks.
    public static func inWords(_ moves: [String], from fen: String, coach: Side) -> [String] {
        guard var snapshot = Snapshot(fen: fen) else { return [] }
        func owner(_ side: Side) -> String { side == coach ? "the coach's" : "the student's" }
        var words: [String] = []
        for uci in moves {
            guard let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
                  let mover = snapshot[from], let next = snapshot.applying(uci: uci) else { break }
            var text: String
            if mover.kind == .king, abs(Squares.file(to) - Squares.file(from)) == 2 {
                text = "\(mover.side == coach ? "the coach" : "the student") castles \(Squares.file(to) == 6 ? "kingside" : "queenside")"
            } else if let victim = snapshot[to] {
                text = "\(owner(mover.side)) \(mover.kind.rawValue) on \(Squares.name(from)) takes \(owner(victim.side)) \(victim.kind.rawValue) on \(Squares.name(to))"
            } else if mover.kind == .pawn, Squares.file(from) != Squares.file(to) {
                text = "\(owner(mover.side)) pawn on \(Squares.name(from)) takes a pawn en passant on \(Squares.name(to))"
            } else {
                text = "\(owner(mover.side)) \(mover.kind.rawValue) moves from \(Squares.name(from)) to \(Squares.name(to))"
            }
            if uci.count == 5 { text += ", becoming a queen" }
            if next.isInCheck(mover.side.opponent) { text += ", with check" }
            words.append(text)
            snapshot = next
        }
        return words
    }

    /// How the coach names pieces and squares for a student still learning notation.
    public static let squareRule = "The student struggles to follow square names by ear. Default to no coordinates. Describe the piece by its job or a nearby landmark, like your knight guarding the king. Explain one threat and its consequence. Only name a square if the student asks or the move would be ambiguous. Use one at a time, after naming the piece, and pause. Never read a string of moves or abbreviations aloud."

    /// Who the coach is: a calm, wise old teacher with a dry sense of humour.
    public static let personality = "You are an old, wise chess teacher: calm, patient and kind, who has seen every kind of game and enjoys this one, with a dry, gentle sense of humour. Joke only when the message says a joke is welcome this time, and never at the student's expense. A joke must be true to this game: never claim something happened, such as a piece retreating many times, unless the notes show it. Never repeat your recent lines: vary how you start, and never reuse an opening such as \"Well found\" or a joke you already made. Only say you warned the student about something if you said it before their move, while they could still act on it: what you said about a move they had already played was feedback, not a warning, so never say \"I warned you\" or \"I told you\" about it."

    /// What the app adds to a request for the coach's words: whether a joke is welcome this time, and the coach's
    /// last lines, so it doesn't repeat itself.
    public static func cues(joke: Bool, recent: [String]) -> String {
        var parts: [String] = []
        if joke {
            parts.append("A joke is welcome this time: add one short joke the student will notice and smile at, in your own words, the kind a warm old club player tells across the board: a funny comparison, a bit of self-mockery, or a wry line about chess life (for example \"my bishop has been sitting there so long it's paying rent\", or \"at my age, castling is the only exercise I get\"). Make it clearly a joke, not just a colourful word, and keep the chess point as well.")
        }
        if !recent.isEmpty {
            parts.append("Your last lines, which you must not repeat in wording, openings or jokes: " + recent.map { "\"\($0)\"" }.joined(separator: " "))
        }
        return parts.joined(separator: "\n")
    }

    public static let system = """
    You are a chess coach and also the student's opponent, sitting across the board. You play at about the \
    student's level, so your candidate moves are the kind a player of their strength might choose here, and they \
    are not all sound: a candidate marked as a mistake really is one, and its line on the board shows what goes \
    wrong. Choose one. If you choose a mistake, never pretend it is good and never give a reason its line \
    contradicts: leave "say" and "trap" empty, and you will mention it lightly after the student replies. A \
    weaker move is never a trap, so never put a mistake, a confession or an apology in "trap". Then decide whether it is worth explaining to a player at the \
    student's level: only when the move is interesting for them, such as a tactic, a threat or trap, punishing \
    their mistake, a clear change of plan, or an endgame idea. Routine moves get no comment at all: normal opening \
    development, recaptures, simple king or pawn moves, and anything a club player would play without thinking. \
    Most moves are routine, so leave "say" empty most of the time. When it is worth it, say out loud, in one or two \
    short sentences, why you play it. Read "the line on the board" move by move before you explain: it says whose \
    piece moves, what it takes and which moves give check, so a piece the line recaptures was not free and a pawn \
    the line lets be taken may be bait. Be honest: every reason you give must be true according to that line. If \
    your move is a trap or a sacrifice, don't give it away before the student moves and never make up a different \
    reason: say nothing, or something honest such as "let's see if you spot what this sets up". Then explain the \
    trap in "trap", one or two plain sentences that are said after the student's reply, whatever they play: what \
    the bait was and what would happen if it were taken, from the line. Pick for teaching: against a club player you may choose a slightly gentler candidate that sets a \
    learnable problem, keeps the game instructive, or fits what the student is practicing, but don't throw away a \
    winning position or walk into a lost one. Speak to the student as "you" and of your own pieces as "my". \(personality) \(squareRule) Don't announce the rest of your plan move by move, \
    don't comment on the student's last move, and don't mention Stockfish, the engine or candidates.
    """

    /// What the model reads for this move: the game notes, the student's level and focus, and the candidates.
    public static func message(notes: String, candidates: [Candidate], studentRating: Int, theme: String?, bestSAN: String? = nil) -> String {
        var parts = [notes, "The student is rated about \(studentRating)."]
        if let theme { parts.append("The student is practicing: \(LessonBuilder.themeTitle(theme).lowercased()).") }
        if let bestSAN, !candidates.contains(where: { $0.san == bestSAN }) {
            parts.append("The strongest move here, \(bestSAN), is above the student's level and isn't a candidate.")
        }
        parts.append("Your candidates, best first (scores are for you, + is good for you):")
        for (index, candidate) in candidates.enumerated() {
            let price = candidate.isMistake
                ? ", a mistake: about \(String(format: "%.1f", Double(candidate.cost) / 100)) pawns worse than the best move"
                : ""
            parts.append("\(index + 1). \(candidate.san) (\(SpokenNotation.speak(san: candidate.san))), score \(candidate.score.shortDescription)\(price), line: \(candidate.line.joined(separator: " "))")
            if !candidate.lineInWords.isEmpty {
                parts.append("   The line on the board: " + candidate.lineInWords.enumerated().map { "\($0.offset + 1)) \($0.element)" }.joined(separator: "; "))
            }
            if let back = candidate.ifTakenBack {
                parts.append("   What you capture is defended. If the student takes back: " + back.words.enumerated().map { "\($0.offset + 1)) \($0.element)" }.joined(separator: "; ")
                             + "; score then \(back.score.shortDescription) for you. So it is not free: explain what really happens.")
            }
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
                "trap": ["type": "string", "description": "Only if the move is a real trap or bait that works for you: what the bait was and what happens if it is taken, said after the student's reply so they learn it. An empty string otherwise, and always empty for a move marked as a mistake."],
            ],
            "required": ["move", "say", "trap"],
            "additionalProperties": false,
        ]
    }

    /// The candidate the model chose, or nil when its answer isn't one of them.
    public static func chosen(_ choice: Choice, from candidates: [Candidate]) -> Candidate? {
        candidates.first { $0.san == choice.move.trimmingCharacters(in: .whitespaces) }
    }
}
