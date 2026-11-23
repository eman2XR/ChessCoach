import ChessKit
import Foundation

/// Converts engine moves to standard algebraic notation using ChessKit's rules.
public enum SANFormatter {
    /// SAN for each move in `uciMoves` played from `fen`. Stops at the first move that cannot be applied.
    public static func san(for uciMoves: [String], from fen: String) -> [String] {
        guard let position = Position(fen: fen) else { return [] }
        var board = Board(position: position)
        var result: [String] = []
        for uci in uciMoves {
            guard let move = apply(uci: uci, to: &board) else { break }
            result.append(move.san)
        }
        return result
    }

    /// SAN for a single engine move played from `fen`.
    public static func san(for uci: String, from fen: String) -> String? {
        san(for: [uci], from: fen).first
    }

    /// Applies an engine move to `board`, completing promotions. Returns the final move.
    @discardableResult
    public static func apply(uci: String, to board: inout Board) -> Move? {
        let color = board.position.sideToMove
        guard let parsed = EngineLANParser.parse(move: uci, for: color, in: board.position),
              var move = board.move(pieceAt: parsed.start, to: parsed.end)
        else { return nil }
        if case .promotion(let pending) = board.state {
            move = board.completePromotion(of: pending, to: parsed.promotedPiece?.kind ?? .queen)
        }
        return move
    }

    /// The engine notation for a ChessKit move.
    public static func uci(for move: Move) -> String {
        move.lan
    }
}
