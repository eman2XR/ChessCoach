import Foundation

/// A lightweight board model used for tactical and positional analysis.
///
/// Legality is not enforced: moves come from the engine or from a game whose rules are
/// validated elsewhere. The model only needs to place pieces correctly and answer
/// attack queries.
public struct Snapshot: Hashable, Sendable {
    public private(set) var board: [PlacedPiece?]
    public private(set) var sideToMove: Side
    /// Remaining castling rights as a subset of "KQkq", empty when none remain.
    public private(set) var castlingRights: String
    public private(set) var enPassantSquare: Int?
    public private(set) var halfmoveClock: Int
    public private(set) var fullmoveNumber: Int

    static let knightOffsets = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
    static let kingOffsets = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
    static let rookDirections = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    static let bishopDirections = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    public static let startingFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

    public init?(fen: String) {
        let fields = fen.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 2 else { return nil }
        var board = [PlacedPiece?](repeating: nil, count: 64)
        let rows = fields[0].split(separator: "/")
        guard rows.count == 8 else { return nil }
        for (rowIndex, row) in rows.enumerated() {
            let rank = 7 - rowIndex
            var file = 0
            for character in row {
                if let empty = character.wholeNumberValue {
                    file += empty
                } else {
                    guard let kind = PieceKind(fenLetter: character), file < 8 else { return nil }
                    let side: Side = character.isUppercase ? .white : .black
                    board[rank * 8 + file] = PlacedPiece(kind, side)
                    file += 1
                }
            }
            guard file == 8 else { return nil }
        }
        self.board = board
        self.sideToMove = fields[1] == "b" ? .black : .white
        let rights = fields.count > 2 ? String(fields[2]) : "-"
        self.castlingRights = rights == "-" ? "" : rights
        self.enPassantSquare = fields.count > 3 ? Squares.parse(fields[3]) : nil
        self.halfmoveClock = fields.count > 4 ? Int(fields[4]) ?? 0 : 0
        self.fullmoveNumber = fields.count > 5 ? Int(fields[5]) ?? 1 : 1
    }

    public var fen: String {
        var rows: [String] = []
        for rank in stride(from: 7, through: 0, by: -1) {
            var row = ""
            var empty = 0
            for file in 0..<8 {
                if let piece = board[rank * 8 + file] {
                    if empty > 0 { row += "\(empty)" }
                    empty = 0
                    row.append(piece.fenLetter)
                } else {
                    empty += 1
                }
            }
            if empty > 0 { row += "\(empty)" }
            rows.append(row)
        }
        let rights = castlingRights.isEmpty ? "-" : castlingRights
        let enPassant = enPassantSquare.map(Squares.name) ?? "-"
        let side = sideToMove == .white ? "w" : "b"
        return "\(rows.joined(separator: "/")) \(side) \(rights) \(enPassant) \(halfmoveClock) \(fullmoveNumber)"
    }

    public subscript(square: Int) -> PlacedPiece? { board[square] }

    /// Squares occupied by pieces of `side`.
    public func squares(of side: Side) -> [Int] {
        (0..<64).filter { board[$0]?.side == side }
    }

    public func kingSquare(of side: Side) -> Int? {
        (0..<64).first { board[$0] == PlacedPiece(.king, side) }
    }

    /// Total material of `side` in pawns.
    public func material(of side: Side) -> Int {
        board.reduce(0) { total, piece in
            guard let piece, piece.side == side else { return total }
            return total + piece.kind.value
        }
    }

    /// Material of `side` excluding pawns.
    public func nonPawnMaterial(of side: Side) -> Int {
        board.reduce(0) { total, piece in
            guard let piece, piece.side == side, piece.kind != .pawn else { return total }
            return total + piece.kind.value
        }
    }

    /// Number of plies played since the start, derived from the move counters.
    public var plyCount: Int {
        (fullmoveNumber - 1) * 2 + (sideToMove == .black ? 1 : 0)
    }

    // MARK: Attacks

    static func directions(for kind: PieceKind) -> [(Int, Int)] {
        switch kind {
        case .bishop: bishopDirections
        case .rook: rookDirections
        case .queen: bishopDirections + rookDirections
        default: []
        }
    }

    /// Squares reached from `square` in `direction` until the board edge, ignoring pieces.
    public func ray(from square: Int, direction: (Int, Int)) -> [Int] {
        var result: [Int] = []
        var file = Squares.file(square) + direction.0
        var rank = Squares.rank(square) + direction.1
        while let next = Squares.make(file: file, rank: rank) {
            result.append(next)
            file += direction.0
            rank += direction.1
        }
        return result
    }

    /// Squares attacked by the piece on `square`, ignoring pins.
    public func attacks(from square: Int) -> [Int] {
        guard let piece = board[square] else { return [] }
        let file = Squares.file(square)
        let rank = Squares.rank(square)
        switch piece.kind {
        case .pawn:
            let forward = piece.side == .white ? 1 : -1
            return [-1, 1].compactMap { Squares.make(file: file + $0, rank: rank + forward) }
        case .knight:
            return Self.knightOffsets.compactMap { Squares.make(file: file + $0.0, rank: rank + $0.1) }
        case .king:
            return Self.kingOffsets.compactMap { Squares.make(file: file + $0.0, rank: rank + $0.1) }
        case .bishop, .rook, .queen:
            var result: [Int] = []
            for direction in Self.directions(for: piece.kind) {
                for target in ray(from: square, direction: direction) {
                    result.append(target)
                    if board[target] != nil { break }
                }
            }
            return result
        }
    }

    /// Squares holding pieces of `side` that attack `target`.
    public func attackers(of target: Int, by side: Side) -> [Int] {
        squares(of: side).filter { attacks(from: $0).contains(target) }
    }

    /// The attackers of `target` that could really take it: a pinned piece, or a king stepping into check, can't.
    public func legalAttackers(of target: Int, by side: Side) -> [Int] {
        attackers(of: target, by: side).filter { from in
            var probe = self
            probe.sideToMove = side
            probe.enPassantSquare = nil
            let lastRank = side == .white ? 7 : 0
            let promotes = board[from]?.kind == .pawn && Squares.rank(target) == lastRank
            guard let next = probe.applying(uci: Squares.name(from) + Squares.name(target) + (promotes ? "q" : "")) else { return false }
            return !next.isInCheck(side)
        }
    }

    public func isAttacked(_ target: Int, by side: Side) -> Bool {
        squares(of: side).contains { attacks(from: $0).contains(target) }
    }

    public func isInCheck(_ side: Side) -> Bool {
        guard let king = kingSquare(of: side) else { return false }
        return isAttacked(king, by: side.opponent)
    }

    // MARK: Moves

    /// Applies a move in engine notation such as "e2e4", "e1g1" or "e7e8q".
    public func applying(uci: String) -> Snapshot? {
        let characters = Array(uci)
        guard characters.count >= 4,
              let from = Squares.parse(String(characters[0...1])),
              let to = Squares.parse(String(characters[2...3])),
              let piece = board[from], piece.side == sideToMove
        else { return nil }

        var next = self
        var isCapture = board[to] != nil
        next.board[from] = nil

        if piece.kind == .pawn, to == enPassantSquare, board[to] == nil, Squares.file(from) != Squares.file(to) {
            next.board[to + (piece.side == .white ? -8 : 8)] = nil
            isCapture = true
        }

        if piece.kind == .king, abs(Squares.file(to) - Squares.file(from)) == 2 {
            let rankStart = Squares.rank(from) * 8
            let kingside = Squares.file(to) == 6
            let rookFrom = rankStart + (kingside ? 7 : 0)
            let rookTo = rankStart + (kingside ? 5 : 3)
            next.board[rookTo] = next.board[rookFrom]
            next.board[rookFrom] = nil
        }

        var placed = piece
        if piece.kind == .pawn, Squares.rank(to) == 7 || Squares.rank(to) == 0 {
            let promotion = characters.count >= 5 ? PieceKind(fenLetter: characters[4]) : nil
            placed = PlacedPiece(promotion ?? .queen, piece.side)
        }
        next.board[to] = placed

        var rights = castlingRights
        if piece.kind == .king {
            rights.removeAll { piece.side == .white ? ($0 == "K" || $0 == "Q") : ($0 == "k" || $0 == "q") }
        }
        for corner in [from, to] {
            switch corner {
            case 0: rights.removeAll { $0 == "Q" }
            case 7: rights.removeAll { $0 == "K" }
            case 56: rights.removeAll { $0 == "q" }
            case 63: rights.removeAll { $0 == "k" }
            default: break
            }
        }
        next.castlingRights = rights
        next.enPassantSquare = piece.kind == .pawn && abs(to - from) == 16 ? (from + to) / 2 : nil
        next.halfmoveClock = piece.kind == .pawn || isCapture ? 0 : halfmoveClock + 1
        if sideToMove == .black { next.fullmoveNumber += 1 }
        next.sideToMove = sideToMove.opponent
        return next
    }

    /// The same position with the other side to move, used to ask what the opponent threatens.
    /// Returns nil when the side to move is in check, because passing would be illegal.
    public func passingTurn() -> Snapshot? {
        guard !isInCheck(sideToMove) else { return nil }
        var next = self
        next.sideToMove = sideToMove.opponent
        next.enPassantSquare = nil
        return next
    }
}
