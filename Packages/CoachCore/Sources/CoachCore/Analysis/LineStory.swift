import Foundation

/// A motif found at a given ply of a line.
public struct PlyMotif: Codable, Sendable, Hashable {
    public var ply: Int
    public var move: String
    public var motif: Motif
}

/// The facts behind an engine line, ready to be explained.
public struct LineStory: Codable, Sendable, Hashable {
    /// The side that plays the first move of the line.
    public var side: Side
    public var moves: [String]
    public var uci: [String]
    public var motifs: [PlyMotif]
    /// Material won by `side` over the line, in pawns. Negative when material is given up.
    public var materialSwing: Int
    public var endsInMate: Bool
    /// The side that delivers mate when the line ends in checkmate.
    public var mateFor: Side?
    public var score: EngineScore?
    /// One factual sentence such as "Nxe5 dxe5 Qh5+: the queen on h5 attacks the king on e8 and the bishop on c5 at once; wins material (+3)".
    public var summary: String

    public var firstMove: String? { moves.first }

    /// Whether the side playing the line is the one that delivers mate.
    public var deliversMate: Bool { mateFor == side }
}

/// Builds `LineStory` values from engine lines.
public enum LineStoryteller {
    static let reportedKinds: Set<MotifKind> = [
        .fork, .pin, .skewer, .discoveredAttack, .discoveredCheck, .doubleCheck,
        .check, .capture, .promotion, .threat,
    ]

    static let priority: [MotifKind] = [
        .checkmate, .backRankMate, .fork, .doubleCheck, .discoveredCheck, .discoveredAttack,
        .skewer, .pin, .promotion, .threat, .capture, .check,
    ]

    /// Explains `uci` played from `fen`. Looks at `maxPlies` moves and extends while captures continue.
    public static func story(fen: String, uci: [String], score: EngineScore? = nil, maxPlies: Int = 6) -> LineStory? {
        guard var snapshot = Snapshot(fen: fen), !uci.isEmpty else { return nil }
        let limit = min(uci.count, maxPlies + 4)
        let sanMoves = SANFormatter.san(for: Array(uci.prefix(limit)), from: fen)
        guard !sanMoves.isEmpty else { return nil }

        let side = snapshot.sideToMove
        let startBalance = snapshot.material(of: side) - snapshot.material(of: side.opponent)
        var motifs: [PlyMotif] = []
        var played = 0

        for index in 0..<sanMoves.count {
            let move = uci[index]
            let isCapture = Squares.parse(move.dropFirst(2).prefix(2)).flatMap { snapshot[$0] } != nil
            if index >= maxPlies && !isCapture { break }
            for motif in TacticsDetector.motifs(for: move, in: snapshot) where reportedKinds.contains(motif.kind) {
                motifs.append(PlyMotif(ply: index, move: sanMoves[index], motif: motif))
            }
            guard let next = snapshot.applying(uci: move) else { break }
            snapshot = next
            played = index + 1
        }

        let shownMoves = Array(sanMoves.prefix(played))
        let endsInMate = shownMoves.last?.hasSuffix("#") ?? false
        if endsInMate, let last = shownMoves.last {
            let mated = snapshot.sideToMove
            let winner = mated.opponent
            motifs.append(PlyMotif(ply: played - 1, move: last, motif: Motif(
                kind: .checkmate, side: winner, squares: snapshot.kingSquare(of: mated).map { [Squares.name($0)] } ?? [],
                detail: "\(last) is checkmate"
            )))
            if let backRank = backRankMate(in: snapshot, mated: mated) {
                motifs.append(PlyMotif(ply: played - 1, move: last, motif: backRank))
            }
        }

        let swing = (snapshot.material(of: side) - snapshot.material(of: side.opponent)) - startBalance
        return LineStory(
            side: side,
            moves: shownMoves,
            uci: Array(uci.prefix(played)),
            motifs: motifs,
            materialSwing: swing,
            endsInMate: endsInMate,
            mateFor: endsInMate ? snapshot.sideToMove.opponent : nil,
            score: score,
            summary: summarize(moves: shownMoves, motifs: motifs, swing: swing, side: side, score: score, endsInMate: endsInMate)
        )
    }

    /// The most instructive motif for `side` in a list.
    public static func leadMotif(_ motifs: [PlyMotif], for side: Side) -> PlyMotif? {
        for kind in priority {
            if let match = motifs.first(where: { $0.motif.kind == kind && $0.motif.side == side }) {
                return match
            }
        }
        return nil
    }

    static func backRankMate(in snapshot: Snapshot, mated: Side) -> Motif? {
        guard let king = snapshot.kingSquare(of: mated) else { return nil }
        let backRank = mated == .white ? 0 : 7
        guard Squares.rank(king) == backRank else { return nil }
        let checkers = snapshot.attackers(of: king, by: mated.opponent)
        guard let checker = checkers.first,
              let piece = snapshot[checker],
              piece.kind == .rook || piece.kind == .queen,
              Squares.rank(checker) == backRank
        else { return nil }
        let forward = mated == .white ? 1 : -1
        let shelter = [-1, 0, 1].compactMap { Squares.make(file: Squares.file(king) + $0, rank: backRank + forward) }
        let blocked = shelter.allSatisfy { snapshot[$0]?.side == mated || snapshot.isAttacked($0, by: mated.opponent) }
        guard blocked else { return nil }
        return Motif(
            kind: .backRankMate, side: mated.opponent, squares: [Squares.name(checker), Squares.name(king)],
            detail: "back-rank mate: the king on \(Squares.name(king)) is boxed in by its own pieces"
        )
    }

    static func summarize(moves: [String], motifs: [PlyMotif], swing: Int, side: Side, score: EngineScore?, endsInMate: Bool) -> String {
        var parts: [String] = []
        if let lead = leadMotif(motifs, for: side) {
            parts.append(lead.motif.detail)
        }
        if endsInMate {
            parts.append("ends in checkmate")
        } else if case .mate(let count)? = score, count > 0 {
            parts.append("forces mate in \(count)")
        } else if swing >= 1 {
            parts.append("wins material (+\(swing))")
        } else if swing <= -1 {
            parts.append("gives up material (\(swing))")
        }
        let line = moves.joined(separator: " ")
        return parts.isEmpty ? line : "\(line): \(parts.joined(separator: "; "))"
    }
}
