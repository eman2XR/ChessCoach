import Foundation

/// Engine evaluation from the point of view of the side to move.
public enum EngineScore: Codable, Sendable, Hashable {
    case centipawns(Int)
    /// Moves until mate. Positive when the side to move delivers mate, zero or negative when it is mated.
    case mate(Int)

    public var negated: EngineScore {
        switch self {
        case .centipawns(let value): .centipawns(-value)
        case .mate(let moves): .mate(-moves)
        }
    }

    /// Short form such as "+1.4" or "mate in 3", from the side to move's view.
    public var shortDescription: String {
        switch self {
        case .centipawns(let value):
            String(format: "%+.1f", Double(value) / 100.0)
        case .mate(let moves) where moves > 0:
            "mate in \(moves)"
        case .mate(let moves):
            "mated in \(abs(moves))"
        }
    }
}

/// One principal variation reported by the engine.
public struct EngineLine: Codable, Sendable, Hashable {
    /// 1 for the best line, 2 for the second best, and so on.
    public var rank: Int
    public var depth: Int
    public var score: EngineScore
    /// Moves in engine notation, starting with the candidate move.
    public var moves: [String]

    public init(rank: Int, depth: Int, score: EngineScore, moves: [String]) {
        self.rank = rank
        self.depth = depth
        self.score = score
        self.moves = moves
    }
}

/// The result of searching one position.
public struct EngineAnalysis: Codable, Sendable, Hashable {
    public var fen: String
    /// Lines sorted by rank.
    public var lines: [EngineLine]

    public init(fen: String, lines: [EngineLine]) {
        self.fen = fen
        self.lines = lines.sorted { $0.rank < $1.rank }
    }

    public var best: EngineLine? { lines.first }

    public var sideToMove: Side {
        fen.split(separator: " ").dropFirst().first == "b" ? .black : .white
    }

    /// Win probability of the side to move, from the best line.
    public var winProbabilityForSideToMove: Double? {
        best.map { WinProbability.forSideToMove($0.score) }
    }
}

/// Converts engine scores to winning chances, using the logistic model popularised by lichess.
public enum WinProbability {
    /// Win probability in percent (0 to 100) for the side to move.
    public static func forSideToMove(_ score: EngineScore) -> Double {
        switch score {
        case .centipawns(let value):
            let clamped = Double(max(-1500, min(1500, value)))
            return 50 + 50 * (2 / (1 + exp(-0.00368208 * clamped)) - 1)
        case .mate(let moves):
            return moves > 0 ? 100 : 0
        }
    }

    /// Win probability in percent for `side`, given a score for `sideToMove`.
    public static func forSide(_ side: Side, score: EngineScore, sideToMove: Side) -> Double {
        let value = forSideToMove(score)
        return side == sideToMove ? value : 100 - value
    }
}
