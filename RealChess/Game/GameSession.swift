import ChessKit
import CoachCore
import Foundation
import Observation

/// The rook part of a castling move.
struct RookMove: Equatable, Sendable {
    let from: Int
    let to: Int
}

/// A move that was played, with everything the board needs to animate it.
struct AppliedMove: Equatable, Sendable {
    let uci: String
    let san: String
    let side: Side
    let from: Int
    let to: Int
    let capturedSquare: Int?
    let rookMove: RookMove?
    let promotion: PieceKind?
    let fenBefore: String
    let fenAfter: String
}

enum GameOutcome: Equatable, Sendable {
    case checkmate(winner: Side)
    case draw(reason: String)

    var terminal: TerminalOutcome {
        switch self {
        case .checkmate: .checkmate
        case .draw: .draw
        }
    }

    func summary(for player: Side) -> String {
        switch self {
        case .checkmate(let winner):
            winner == player ? "Checkmate, you won" : "Checkmate, your opponent won"
        case .draw(let reason):
            "Draw by \(reason)"
        }
    }
}

/// The game state and rules, backed by ChessKit.
@MainActor
@Observable
final class GameSession {
    private(set) var board = Board()
    private(set) var moves: [AppliedMove] = []
    private(set) var fens: [String]
    private(set) var playerSide: Side = .white
    private(set) var outcome: GameOutcome?

    init() {
        fens = [Board().position.fen]
    }

    var fen: String { board.position.fen }

    var sideToMove: Side { board.position.sideToMove == .white ? .white : .black }

    var isPlayerTurn: Bool { outcome == nil && sideToMove == playerSide }

    /// Pieces by square index.
    var placement: [Int: PlacedPiece] {
        var result: [Int: PlacedPiece] = [:]
        for piece in board.position.pieces {
            guard let square = Squares.parse(piece.square.notation) else { continue }
            result[square] = PlacedPiece(Self.kind(of: piece.kind), piece.color == .white ? .white : .black)
        }
        return result
    }

    /// A move from any position, with what the board needs to animate it, without touching the game.
    static func appliedMove(_ uci: String, from fen: String) -> AppliedMove? {
        let scratch = GameSession()
        guard scratch.start(from: fen, playerSide: .white) else { return nil }
        return scratch.play(uci: uci)
    }

    /// Engine notation for a move written in SAN in the position `fen`.
    static func uci(forSAN san: String, from fen: String) -> String? {
        guard let position = Position(fen: fen) else { return nil }
        return Move(san: san, position: position)?.lan
    }

    /// Pieces by square index in any position.
    static func placement(of fen: String) -> [Int: PlacedPiece] {
        guard let snapshot = Snapshot(fen: fen) else { return [:] }
        var result: [Int: PlacedPiece] = [:]
        for square in 0..<64 {
            if let piece = snapshot[square] { result[square] = piece }
        }
        return result
    }

    /// Starts from a position, for lessons. Returns false if the position is not valid.
    @discardableResult
    func start(from fen: String, playerSide: Side) -> Bool {
        guard let position = Position(fen: fen) else { return false }
        board = Board(position: position)
        moves = []
        fens = [board.position.fen]
        self.playerSide = playerSide
        outcome = nil
        return true
    }

    func newGame(playerSide: Side) {
        board = Board()
        moves = []
        fens = [board.position.fen]
        self.playerSide = playerSide
        outcome = nil
    }

    func piece(at square: Int) -> PlacedPiece? {
        placement[square]
    }

    func legalTargets(from square: Int) -> [Int] {
        board.legalMoves(forPieceAt: Square(Squares.name(square))).compactMap { Squares.parse($0.notation) }
    }

    func isLegal(from: Int, to: Int) -> Bool {
        board.canMove(pieceAt: Square(Squares.name(from)), to: Square(Squares.name(to)))
    }

    /// Legal moves in engine notation for the player's pieces of `kind`.
    func legalMoves(for kind: PieceKind) -> [String] {
        placement.flatMap { square, piece -> [String] in
            guard piece.side == playerSide, piece.kind == kind else { return [] }
            return legalTargets(from: square).map { target in
                var uci = Squares.name(square) + Squares.name(target)
                if kind == .pawn, Squares.rank(target) == 7 || Squares.rank(target) == 0 { uci += "q" }
                return uci
            }
        }
    }

    /// Every legal move of the player's pieces in engine notation.
    var legalMoveUCIs: [String] {
        PieceKind.allCases.flatMap { legalMoves(for: $0) }
    }

    /// Plays a move in engine notation. Returns nil if it is not legal.
    @discardableResult
    func play(uci: String) -> AppliedMove? {
        guard outcome == nil,
              let before = Snapshot(fen: fen),
              let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = before[from]
        else { return nil }

        let fenBefore = fen
        var working = board
        guard let move = SANFormatter.apply(uci: uci, to: &working) else { return nil }
        board = working

        var captured: Int? = before[to] != nil ? to : nil
        if mover.kind == .pawn, before[to] == nil, Squares.file(from) != Squares.file(to) {
            captured = to + (mover.side == .white ? -8 : 8)
        }
        var rookMove: RookMove?
        if mover.kind == .king, abs(Squares.file(to) - Squares.file(from)) == 2 {
            let rankStart = Squares.rank(from) * 8
            let kingside = Squares.file(to) == 6
            rookMove = RookMove(from: rankStart + (kingside ? 7 : 0), to: rankStart + (kingside ? 5 : 3))
        }
        var promotion: PieceKind?
        if mover.kind == .pawn, Squares.rank(to) == 7 || Squares.rank(to) == 0 {
            promotion = Snapshot(fen: fen)?[to]?.kind ?? .queen
        }

        let applied = AppliedMove(
            uci: uci, san: move.san, side: mover.side, from: from, to: to,
            capturedSquare: captured, rookMove: rookMove, promotion: promotion,
            fenBefore: fenBefore, fenAfter: fen
        )
        moves.append(applied)
        fens.append(fen)
        updateOutcome()
        return applied
    }

    /// Undoes the last `plies` half-moves.
    @discardableResult
    func takeBack(plies: Int) -> Bool {
        guard plies > 0, moves.count >= plies, let position = Position(fen: fens[fens.count - 1 - plies]) else { return false }
        board = Board(position: position)
        moves.removeLast(plies)
        fens.removeLast(plies)
        outcome = nil
        return true
    }

    private func updateOutcome() {
        switch board.state {
        case .checkmate(let color):
            outcome = .checkmate(winner: color == .white ? .black : .white)
        case .draw(let reason):
            outcome = .draw(reason: Self.describe(reason))
        default:
            outcome = nil
        }
    }

    private static func describe(_ reason: Board.State.DrawReason) -> String {
        switch reason {
        case .agreement: "agreement"
        case .fiftyMoves: "the fifty-move rule"
        case .insufficientMaterial: "insufficient material"
        case .repetition: "repetition"
        case .stalemate: "stalemate"
        }
    }

    private static func kind(of kind: Piece.Kind) -> PieceKind {
        switch kind {
        case .pawn: .pawn
        case .knight: .knight
        case .bishop: .bishop
        case .rook: .rook
        case .queen: .queen
        case .king: .king
        }
    }
}
