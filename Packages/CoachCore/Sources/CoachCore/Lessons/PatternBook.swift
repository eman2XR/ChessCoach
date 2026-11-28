import Foundation

/// A tactical idea the player can collect by playing it in a real game.
public enum PatternKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case smotheredMate
    case backRankMate
    case checkmate
    case doubleCheck
    case skewer
    case discoveredAttack
    case fork
    case pin

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smotheredMate: "Smothered mate"
        case .backRankMate: "Back-rank mate"
        case .checkmate: "Checkmate"
        case .doubleCheck: "Double check"
        case .skewer: "Skewer"
        case .discoveredAttack: "Discovered attack"
        case .fork: "Fork"
        case .pin: "Pin"
        }
    }

    public var blurb: String {
        switch self {
        case .smotheredMate: "A knight mates a king boxed in by its own pieces."
        case .backRankMate: "A rook or queen mates a king trapped behind its own pawns."
        case .checkmate: "Any checkmate you deliver."
        case .doubleCheck: "Two pieces give check at once, so the king has to move."
        case .skewer: "An attack on a big piece that wins the one behind it."
        case .discoveredAttack: "A piece moves out of the way and uncovers an attack."
        case .fork: "One piece attacks two at once."
        case .pin: "A piece that can't move without exposing a bigger one."
        }
    }

    /// The built-in lesson that teaches it, for patterns not found yet.
    public var lessonID: String {
        switch self {
        case .smotheredMate: "curriculum-smothered-1"
        case .backRankMate: "curriculum-back-rank-1"
        case .checkmate: "curriculum-queen-mate"
        case .doubleCheck: "curriculum-discovered-check"
        case .skewer: "curriculum-skewer"
        case .discoveredAttack: "curriculum-discovered-check"
        case .fork: "curriculum-royal-fork"
        case .pin: "curriculum-pin"
        }
    }

    /// Rarer, harder ideas first, for choosing the best move of a week.
    public var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// One time the player played a pattern in a game.
public struct PatternFind: Codable, Sendable, Hashable, Identifiable {
    public var kind: PatternKind
    public var gameID: String
    public var ply: Int
    public var date: Date
    public var opponent: String
    public var fenBefore: String
    public var uci: String
    public var san: String
    public var source: GameRecord.Source

    public var id: String { "\(gameID)#\(ply)" }
}

/// The player's collection of tactics found in their own games.
public enum PatternBook {
    /// Every pattern the player played in their reviewed games: a good move that mates, forks, pins, skewers or
    /// uncovers an attack. Newest first.
    public static func finds(in records: [GameRecord]) -> [PatternFind] {
        var finds: [PatternFind] = []
        for record in records where record.isReviewed {
            for move in record.playerMoves {
                guard let quality = move.quality, [.best, .great, .excellent].contains(quality),
                      let kind = pattern(of: move.uci, in: move.fenBefore, mover: move.side) else { continue }
                finds.append(PatternFind(kind: kind, gameID: record.id, ply: move.ply, date: record.date, opponent: record.opponentName,
                                         fenBefore: move.fenBefore, uci: move.uci, san: move.san, source: record.source))
            }
        }
        return finds.sorted { $0.date > $1.date }
    }

    /// The pattern a move plays, if any: the mate first, then the strongest tactic it creates for the mover.
    public static func pattern(of uci: String, in fen: String, mover: Side) -> PatternKind? {
        guard let before = Snapshot(fen: fen), let after = before.applying(uci: uci),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)), let piece = after[to] else { return nil }
        let defender = mover.opponent
        if after.isInCheck(defender), MoveObviousness.legalMoveCount(after.fen) == 0 {
            return mateKind(after, mated: defender, mater: piece, at: to)
        }
        let motifs = Set(TacticsDetector.motifs(for: uci, in: before).filter { $0.side == mover }.map(\.kind))
        if motifs.contains(.doubleCheck) { return .doubleCheck }
        if motifs.contains(.skewer) { return .skewer }
        if motifs.contains(.discoveredCheck) || motifs.contains(.discoveredAttack) { return .discoveredAttack }
        if motifs.contains(.fork) { return .fork }
        if motifs.contains(.pin) { return .pin }
        return nil
    }

    static func mateKind(_ board: Snapshot, mated: Side, mater: PlacedPiece, at square: Int) -> PatternKind {
        guard let king = board.kingSquare(of: mated) else { return .checkmate }
        let file = Squares.file(king)
        let rank = Squares.rank(king)
        let neighbors = (-1...1).flatMap { df in (-1...1).compactMap { dr in
            df == 0 && dr == 0 ? nil : Squares.make(file: file + df, rank: rank + dr)
        } }
        // Smothered: a knight checks, and every square around the king holds one of its own pieces.
        if mater.kind == .knight, neighbors.allSatisfy({ board[$0]?.side == mated }) {
            return .smotheredMate
        }
        // Back rank: a rook or queen mates along the king's first row, and its own pieces fill the row in front.
        let home = mated == .white ? 0 : 7
        let forward = mated == .white ? 1 : -1
        if rank == home, [.rook, .queen].contains(mater.kind), Squares.rank(square) == home {
            let front = (-1...1).compactMap { Squares.make(file: file + $0, rank: rank + forward) }
            if front.allSatisfy({ board[$0]?.side == mated }) { return .backRankMate }
        }
        return .checkmate
    }
}
