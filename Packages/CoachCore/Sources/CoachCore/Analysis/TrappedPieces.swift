import ChessKit
import Foundation

extension TacticsDetector {
    /// Pieces of `side` (not pawns or the king) that are under attack and have nowhere safe to go: the attacker
    /// can't be taken, and every legal move lands where a cheaper piece takes it or where it is attacked with no
    /// defender. A queen with every square covered is the classic case.
    public static func trappedPieces(of side: Side, in snapshot: Snapshot) -> [Int] {
        guard let position = Position(fen: snapshot.fen) else { return [] }
        let board = Board(position: position)
        let loose = Set(loosePieces(of: side, in: snapshot))
        return snapshot.squares(of: side).filter { square in
            guard let piece = snapshot[square], piece.kind.value >= 3, loose.contains(square) else { return false }
            // Taking the attacker solves it, so a piece whose attacker can be captured isn't trapped.
            let attackers = snapshot.attackers(of: square, by: side.opponent)
            if attackers.contains(where: { !snapshot.attackers(of: $0, by: side).isEmpty }) { return false }
            return board.legalMoves(forPieceAt: Square(Squares.name(square))).allSatisfy { target in
                guard let to = Squares.parse(target.notation),
                      let moved = snapshot.applying(uci: Squares.name(square) + Squares.name(to)) else { return true }
                return !isSafe(to, for: side, in: moved)
            }
        }
    }

    /// Whether the piece on `square` can stay there: nothing cheaper attacks it, and if it is attacked it is defended.
    static func isSafe(_ square: Int, for side: Side, in snapshot: Snapshot) -> Bool {
        guard let piece = snapshot[square] else { return true }
        let attackers = snapshot.attackers(of: square, by: side.opponent)
        guard let cheapest = attackers.compactMap({ snapshot[$0]?.kind.tradeValue }).min() else { return true }
        if cheapest < piece.kind.tradeValue { return false }
        return !snapshot.attackers(of: square, by: side).isEmpty
    }
}
