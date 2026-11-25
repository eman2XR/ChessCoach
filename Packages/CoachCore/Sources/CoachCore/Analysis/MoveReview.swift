import Foundation

/// How one of the student's moves compares with the engine's top choices in the same position.
public struct MoveReview: Sendable, Hashable, Identifiable {
    /// One of the engine's top moves.
    public struct Option: Sendable, Hashable {
        public var san: String
        public var uci: String
        /// From the student's point of view.
        public var score: EngineScore
        public var isPlayed: Bool
    }

    /// The move's number in the game, counting both sides from 1.
    public var ply: Int
    /// The position the move was played from.
    public var fen: String
    public var san: String
    public var uci: String
    public var quality: MoveQuality
    /// Winning chances given up, in percentage points.
    public var loss: Double
    /// The move's place among the engine's top choices, from 1, or nil when it was not among them.
    public var rank: Int?
    /// The evaluation after the move, from the student's point of view.
    public var playedScore: EngineScore?
    /// The engine's top choices, best first.
    public var options: [Option]

    public var id: Int { ply }

    /// For example "Stockfish's top choice" or "Not in Stockfish's top 3".
    public var rankDescription: String {
        switch rank {
        case 1?: "Stockfish's top choice"
        case 2?: "Stockfish's 2nd choice"
        case 3?: "Stockfish's 3rd choice"
        case let rank?: "Stockfish's choice number \(rank)"
        case nil: [.best, .great, .excellent, .good].contains(quality)
            ? "Nearly as good as Stockfish's top \(options.count)"
            : "Not in Stockfish's top \(options.count)"
        }
    }

    /// Accuracy of this move from 0 to 100, using the curve popularized by lichess.
    public var accuracy: Double { MoveReviewer.accuracy(loss: loss) }
}

public enum MoveReviewer {
    /// Compares the played move with the engine's lines in the position before it.
    /// - Parameters:
    ///   - before: Analysis of the position the student moved in, ideally with several lines.
    ///   - after: Analysis of the position after the move, used when the move was not among the lines.
    public static func review(
        ply: Int,
        assessment: MoveAssessment,
        before: EngineAnalysis,
        after: EngineAnalysis?,
        terminal: TerminalOutcome? = nil
    ) -> MoveReview {
        var seen = Set<String>()
        let options = before.lines.filter { $0.moves.first.map { seen.insert($0).inserted } ?? false }.compactMap { line -> MoveReview.Option? in
            guard let uci = line.moves.first, let san = SANFormatter.san(for: uci, from: before.fen) else { return nil }
            return MoveReview.Option(san: san, uci: uci, score: line.score, isPlayed: uci == assessment.playedUCI)
        }
        let rank = options.firstIndex { $0.isPlayed }.map { $0 + 1 }
        let playedScore: EngineScore?
        if terminal == .checkmate {
            playedScore = .mate(1)
        } else if terminal == .draw {
            playedScore = .centipawns(0)
        } else if let rank {
            playedScore = options[rank - 1].score
        } else {
            playedScore = after?.best?.score.negated
        }
        return MoveReview(
            ply: ply,
            fen: before.fen,
            san: assessment.playedSAN ?? SANFormatter.san(for: assessment.playedUCI, from: before.fen) ?? assessment.playedUCI,
            uci: assessment.playedUCI,
            quality: assessment.quality,
            loss: assessment.loss,
            rank: rank,
            playedScore: playedScore,
            options: options
        )
    }

    /// Accuracy from 0 to 100 for a move that gave up `loss` percentage points of winning chances.
    public static func accuracy(loss: Double) -> Double {
        min(100, max(0, 103.1668 * exp(-0.04354 * loss) - 3.1669))
    }

    /// Average accuracy of a game's moves, or nil when there are none.
    public static func accuracy(of reviews: [MoveReview]) -> Double? {
        guard !reviews.isEmpty else { return nil }
        return reviews.map(\.accuracy).reduce(0, +) / Double(reviews.count)
    }
}

extension MoveQuality {
    /// The label shown to the student.
    public var title: String {
        switch self {
        case .book: "Book move"
        case .best: "Best"
        case .great: "Great find"
        case .excellent: "Excellent"
        case .good: "Good"
        case .inaccuracy: "Inaccuracy"
        case .mistake: "Mistake"
        case .blunder: "Blunder"
        }
    }
}

extension EngineScore {
    /// Pawns or mate from the student's point of view, for example "+0.4", "-1.2", "mate in 3" or "checkmate".
    public var studentDescription: String {
        switch self {
        case .mate(1): "mate in 1"
        case .mate(let moves) where moves <= 0: "you get mated"
        default: shortDescription
        }
    }
}
