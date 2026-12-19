import ChessKit
import Foundation

/// A legal move recognised in spoken text.
public struct SpokenMoveCandidate: Sendable, Hashable {
    public var san: String
    public var uci: String
}

/// Finds moves in transcribed speech such as "what about knight to f3" or "can I take on e5 with the bishop".
public enum SpokenMoveParser {
    static let pieceWords: [String: PieceKind] = [
        "king": .king, "queen": .queen, "rook": .rook, "castle": .rook, "bishop": .bishop,
        "knight": .knight, "night": .knight, "horse": .knight, "pawn": .pawn,
    ]

    static let numberWords: [String: Int] = [
        "1": 1, "one": 1, "2": 2, "two": 2, "to": 2, "too": 2, "3": 3, "three": 3, "4": 4, "four": 4, "for": 4,
        "5": 5, "five": 5, "6": 6, "six": 6, "7": 7, "seven": 7, "8": 8, "eight": 8,
    ]

    public static func candidates(in text: String, fen: String) -> [SpokenMoveCandidate] {
        guard let position = Position(fen: fen) else { return [] }
        let board = Board(position: position)
        let cleaned = String(text.lowercased().map { (character: Character) -> Character in
            character.isLetter || character.isNumber || character == "-" ? character : " "
        })
        let words = cleaned.split(separator: " ").map(String.init)

        var result: [SpokenMoveCandidate] = []
        func append(_ candidate: SpokenMoveCandidate?) {
            if let candidate, !result.contains(candidate) { result.append(candidate) }
        }

        let joined = words.joined(separator: " ")
        if joined.contains("castle") || joined.contains("castles") || joined.contains("o-o") {
            let long = joined.contains("queen side") || joined.contains("queenside") || joined.contains("long") || joined.contains("o-o-o")
            append(castling(long: long, board: board, fen: fen))
        }

        var index = 0
        while index < words.count {
            var square: String?
            var consumed = 1
            let word = words[index]
            if word.count == 2, let parsed = squareName(file: word.first, rankText: String(word.last ?? " ")) {
                square = parsed
            } else if word.count == 1, index + 1 < words.count,
                      let parsed = squareName(file: word.first, rankText: words[index + 1]) {
                square = parsed
                consumed = 2
            }
            if let square {
                let context = words[max(0, index - 4)..<index]
                let kind = context.reversed().compactMap { pieceWords[$0] }.first
                for candidate in moves(to: square, kind: kind, board: board, fen: fen) {
                    append(candidate)
                }
            }
            index += consumed
        }
        return result
    }

    /// The first piece kind named in `text`, for questions such as "what about my knight?".
    public static func mentionedPieceKind(in text: String) -> PieceKind? {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        return words.compactMap { pieceWords[$0] }.first
    }

    static func squareName(file: Character?, rankText: String) -> String? {
        guard let file, ("a"..."h").contains(String(file)), let rank = numberWords[rankText] else { return nil }
        return "\(file)\(rank)"
    }

    static func moves(to squareText: String, kind: PieceKind?, board: Board, fen: String) -> [SpokenMoveCandidate] {
        let target = Square(squareText)
        let side = board.position.sideToMove
        let pieces = board.position.pieces.filter { piece in
            guard piece.color == side else { return false }
            guard let kind else { return true }
            return coachKind(piece.kind) == kind
        }
        var found: [SpokenMoveCandidate] = []
        for piece in pieces where board.legalMoves(forPieceAt: piece.square).contains(target) {
            var uci = piece.square.notation + target.notation
            if piece.kind == .pawn, target.rank.value == 8 || target.rank.value == 1 { uci += "q" }
            if let san = SANFormatter.san(for: uci, from: fen) {
                found.append(SpokenMoveCandidate(san: san, uci: uci))
            }
        }
        if kind == nil, found.count > 1 {
            let pawnMoves = found.filter { !"KQRBN".contains($0.san.first ?? " ") }
            if !pawnMoves.isEmpty { return pawnMoves }
        }
        return found
    }

    /// Captures a question asks about without naming a square, such as "why not trade bishops?" or "can I take
    /// the knight?": legal captures by the side to move whose taking or taken piece is a kind the text names.
    /// "Trade" with one kind named means that kind takes that kind.
    public static func namedCaptures(in text: String, fen: String) -> [SpokenMoveCandidate] {
        let lowered = text.lowercased()
        let words = Set(lowered.split { !$0.isLetter }.map(String.init))
        let captureWords: Set<String> = ["take", "takes", "taking", "capture", "captures", "capturing", "trade", "trading",
                                         "trades", "exchange", "exchanging", "swap", "grab", "grabbing", "win"]
        guard !words.isDisjoint(with: captureWords), let position = Position(fen: fen) else { return [] }
        let kinds = Set(words.compactMap { pieceWords[$0.hasSuffix("s") ? String($0.dropLast()) : $0] }).subtracting([.king])
        guard !kinds.isEmpty else { return [] }
        let trade = !words.isDisjoint(with: ["trade", "trading", "trades", "exchange", "exchanging", "swap"])
        let board = Board(position: position)
        let side = position.sideToMove
        var found: [SpokenMoveCandidate] = []
        for piece in position.pieces where piece.color == side {
            for target in board.legalMoves(forPieceAt: piece.square) {
                guard let victim = position.piece(at: target), victim.color != side else { continue }
                let moverKind = coachKind(piece.kind), victimKind = coachKind(victim.kind)
                let matches = trade && kinds.count == 1 ? moverKind == victimKind && kinds.contains(victimKind)
                    : kinds.contains(victimKind) || (kinds.contains(moverKind) && kinds.count > 1)
                guard matches else { continue }
                var uci = piece.square.notation + target.notation
                if piece.kind == .pawn, target.rank.value == 8 || target.rank.value == 1 { uci += "q" }
                if let san = SANFormatter.san(for: uci, from: fen) { found.append(SpokenMoveCandidate(san: san, uci: uci)) }
            }
        }
        return found
    }

    static func castling(long: Bool, board: Board, fen: String) -> SpokenMoveCandidate? {
        let side = board.position.sideToMove
        let rank = side == .white ? "1" : "8"
        let uci = "e\(rank)\(long ? "c" : "g")\(rank)"
        guard board.canMove(pieceAt: Square("e\(rank)"), to: Square("\(long ? "c" : "g")\(rank)")),
              let san = SANFormatter.san(for: uci, from: fen)
        else { return nil }
        return SpokenMoveCandidate(san: san, uci: uci)
    }

    static func coachKind(_ kind: Piece.Kind) -> PieceKind {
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

/// A move named in the coach's speech, such as "knight to f3", "bishop takes e4" or "rook from d1 to g1".
public struct SpokenMoveMention: Sendable, Hashable {
    public var kind: PieceKind?
    public var from: Int?
    public var to: Int
    public var isCapture: Bool
}

extension SpokenMoveParser {
    /// Moves named with a verb in `text`. A square named on its own ("your knight on f3") is not a move.
    public static func mentions(in text: String) -> [SpokenMoveMention] {
        let lowered = text.lowercased()
        let pattern = /(?:\b(king|queen|rook|bishop|knight|pawn)s?(?:\s+(?:on|from)\s+([a-h][1-8]))?|\bfrom\s+([a-h][1-8])|\b([a-h][1-8]))\s+(to|takes on|takes|captures on|captures|into|goes to|jumps to|lands on|x)\s+([a-h][1-8])\b/
        return lowered.matches(of: pattern).compactMap { match in
            guard let to = Squares.parse(match.output.6) else { return nil }
            let kind = match.output.1.flatMap { pieceWords[String($0)] }
            let fromText = match.output.2 ?? match.output.3 ?? match.output.4
            let verb = String(match.output.5)
            return SpokenMoveMention(kind: kind, from: fromText.flatMap { Squares.parse($0) }, to: to,
                                     isCapture: verb.hasPrefix("take") || verb.hasPrefix("capture") || verb == "x")
        }
    }

    /// The legal move in `fen` that a mention describes, if exactly one piece fits it.
    public static func resolve(_ mention: SpokenMoveMention, in fen: String) -> String? {
        guard let snapshot = Snapshot(fen: fen), let position = Position(fen: fen) else { return nil }
        let board = Board(position: position)
        let side = snapshot.sideToMove
        let origins = snapshot.squares(of: side).filter { square in
            guard let piece = snapshot[square] else { return false }
            if let kind = mention.kind, piece.kind != kind { return false }
            if let from = mention.from, from != square { return false }
            return board.legalMoves(forPieceAt: Square(Squares.name(square))).contains { $0.notation == Squares.name(mention.to) }
        }
        guard origins.count == 1, let origin = origins.first else { return nil }
        var uci = Squares.name(origin) + Squares.name(mention.to)
        if snapshot[origin]?.kind == .pawn, Squares.rank(mention.to) == 0 || Squares.rank(mention.to) == 7 { uci += "q" }
        return uci
    }
}
