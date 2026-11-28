import ChessKit
import Foundation

/// Moves any club player makes without having to find them: taking back a piece that was just captured, getting
/// out of check, or moving a piece that was attacked out of the way. Stockfish can rate these "best" or even the
/// only good move, but they deserve no praise.
public enum MoveObviousness {
    public static func isObvious(fenBefore: String, uci: String, positionBeforeOpponent: String?) -> Bool {
        guard let before = Snapshot(fen: fenBefore), let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)), let mover = before[from] else { return false }
        let side = mover.side
        if before.isInCheck(side) { return true }
        // The only legal move is no find at all.
        if legalMoveCount(fenBefore) == 1 { return true }
        // Taking back on the square where the opponent just took one of our pieces.
        if let victim = before[to], victim.side != side,
           let earlier = positionBeforeOpponent.flatMap({ Snapshot(fen: $0) }), let was = earlier[to], was.side == side {
            return true
        }
        // Making a queen: every player sees a pawn about to promote.
        if mover.kind == .pawn, uci.count == 5 || Squares.rank(to) == 0 || Squares.rank(to) == 7 { return true }
        // Moving a piece that was in danger out of the way, without capturing anything.
        if before[to] == nil, mover.kind != .pawn, TacticsDetector.loosePieces(of: side, in: before).contains(from) {
            return true
        }
        return false
    }

    /// How many legal moves the side to move has.
    static func legalMoveCount(_ fen: String) -> Int {
        guard let position = Position(fen: fen) else { return 0 }
        let board = Board(position: position)
        return position.pieces.filter { $0.color == position.sideToMove }.reduce(0) { $0 + board.legalMoves(forPieceAt: $1.square).count }
    }

    /// Taking a piece that was simply free: undefended, or attacked by something cheaper. Worth a word, not a fuss.
    /// Whether the move takes a pawn nothing defends: right, but not worth praise.
    public static func takesFreePawn(fenBefore: String, uci: String) -> Bool {
        guard let before = Snapshot(fen: fenBefore), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let victim = before[to], victim.kind == .pawn else { return false }
        return TacticsDetector.loosePieces(of: victim.side, in: before).contains(to)
    }

    public static func takesFreePiece(fenBefore: String, uci: String) -> Bool {
        guard let before = Snapshot(fen: fenBefore), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let victim = before[to], victim.kind != .pawn else { return false }
        return TacticsDetector.loosePieces(of: victim.side, in: before).contains(to)
    }
}
