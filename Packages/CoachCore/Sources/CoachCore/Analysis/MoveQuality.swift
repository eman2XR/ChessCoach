import Foundation

/// How good a played move was, judged by the winning chances it gave up.
public enum MoveQuality: String, Codable, Sendable, CaseIterable {
    case book
    case best
    /// The best move in a position where the alternatives were much worse.
    case great
    case excellent
    case good
    case inaccuracy
    case mistake
    case blunder

    public var isError: Bool {
        self == .inaccuracy || self == .mistake || self == .blunder
    }

    /// Severity used to compare errors, higher is worse.
    public var severity: Int {
        switch self {
        case .book, .best, .great, .excellent: 0
        case .good: 1
        case .inaccuracy: 2
        case .mistake: 3
        case .blunder: 4
        }
    }
}

/// The game state right after a move, when the game ends with it.
public enum TerminalOutcome: String, Codable, Sendable {
    case checkmate
    case draw
}

/// Assessment of one played move.
public struct MoveAssessment: Codable, Sendable, Hashable {
    public var quality: MoveQuality
    /// The mover's win probability before the move, 0 to 100.
    public var winBefore: Double
    /// The mover's win probability after the move, 0 to 100.
    public var winAfter: Double
    public var playedUCI: String
    public var playedSAN: String?
    public var bestUCI: String?
    public var bestSAN: String?
    /// Whether the best move stood out clearly from the second best.
    public var wasOnlyMove: Bool

    /// Winning chances given up, in percentage points.
    public var loss: Double { max(0, winBefore - winAfter) }
}

public enum MoveClassifier {
    /// Thresholds in percentage points of winning chances lost.
    public static let excellentLimit = 2.0
    public static let goodLimit = 5.0
    public static let inaccuracyLimit = 10.0
    public static let mistakeLimit = 20.0
    /// Gap between the best and second-best line that makes the best move the only good one.
    public static let onlyMoveGap = 15.0

    /// Assesses `playedUCI` using the analysis before the move and the analysis of the resulting position.
    public static func assess(
        before: EngineAnalysis,
        after: EngineAnalysis?,
        playedUCI: String,
        terminal: TerminalOutcome? = nil,
        isBookMove: Bool = false
    ) -> MoveAssessment {
        let winBefore = before.winProbabilityForSideToMove ?? 50
        let winAfter: Double
        switch terminal {
        case .checkmate:
            winAfter = 100
        case .draw:
            winAfter = 50
        case nil:
            if let opponentWin = after?.winProbabilityForSideToMove {
                winAfter = 100 - opponentWin
            } else {
                winAfter = winBefore
            }
        }

        let bestUCI = before.best?.moves.first
        var wasOnlyMove = false
        if before.lines.count >= 2 {
            let second = WinProbability.forSideToMove(before.lines[1].score)
            wasOnlyMove = winBefore - second >= onlyMoveGap && winBefore >= 25
        }

        let loss = max(0, winBefore - winAfter)
        // Winning chances are zero in every lost line, so a move that allows mate at once can look as good as the
        // best defence. Allowing mate in one when the best move didn't is a blunder all the same.
        var allowsMateInOne = false
        if terminal == nil, case .mate(1)? = after?.best?.score {
            if case .mate(-1)? = before.best?.score {} else { allowsMateInOne = true }
        }
        let quality: MoveQuality
        if allowsMateInOne {
            quality = .blunder
        } else if isBookMove && loss < goodLimit {
            quality = .book
        } else if playedUCI == bestUCI || terminal == .checkmate {
            quality = wasOnlyMove ? .great : .best
        } else if loss < excellentLimit {
            quality = .excellent
        } else if loss < goodLimit {
            quality = .good
        } else if loss < inaccuracyLimit {
            quality = .inaccuracy
        } else if loss < mistakeLimit {
            quality = .mistake
        } else {
            quality = .blunder
        }

        return MoveAssessment(
            quality: quality,
            winBefore: winBefore,
            winAfter: winAfter,
            playedUCI: playedUCI,
            playedSAN: SANFormatter.san(for: playedUCI, from: before.fen),
            bestUCI: bestUCI,
            bestSAN: bestUCI.flatMap { SANFormatter.san(for: $0, from: before.fen) },
            wasOnlyMove: wasOnlyMove
        )
    }
}
