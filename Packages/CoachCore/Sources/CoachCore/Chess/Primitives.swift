import Foundation

/// The two players.
public enum Side: String, Codable, Sendable, CaseIterable {
    case white
    case black

    public var opponent: Side { self == .white ? .black : .white }
}

/// Piece kinds with conventional material values.
public enum PieceKind: String, Codable, Sendable, CaseIterable {
    case pawn
    case knight
    case bishop
    case rook
    case queen
    case king

    /// Material value in pawns. The king carries no material value.
    public var value: Int {
        switch self {
        case .pawn: 1
        case .knight, .bishop: 3
        case .rook: 5
        case .queen: 9
        case .king: 0
        }
    }

    /// Value used to compare attackers with targets, where the king outranks every piece.
    public var tradeValue: Int { self == .king ? 100 : value }

    /// Whether the piece moves along lines.
    public var isSlider: Bool { self == .bishop || self == .rook || self == .queen }

    /// Whether the piece is a knight or bishop.
    public var isMinor: Bool { self == .knight || self == .bishop }

    init?(fenLetter: Character) {
        switch fenLetter.lowercased() {
        case "p": self = .pawn
        case "n": self = .knight
        case "b": self = .bishop
        case "r": self = .rook
        case "q": self = .queen
        case "k": self = .king
        default: return nil
        }
    }

    var fenLetter: Character {
        switch self {
        case .pawn: "p"
        case .knight: "n"
        case .bishop: "b"
        case .rook: "r"
        case .queen: "q"
        case .king: "k"
        }
    }
}

/// A piece of a given kind and side.
public struct PlacedPiece: Hashable, Codable, Sendable {
    public var kind: PieceKind
    public var side: Side

    public init(_ kind: PieceKind, _ side: Side) {
        self.kind = kind
        self.side = side
    }

    var fenLetter: Character {
        side == .white ? Character(kind.fenLetter.uppercased()) : kind.fenLetter
    }
}

/// Square helpers. Squares are indexed 0...63 with a1 = 0, b1 = 1, ..., h8 = 63.
public enum Squares {
    public static func file(_ square: Int) -> Int { square & 7 }

    public static func rank(_ square: Int) -> Int { square >> 3 }

    public static func make(file: Int, rank: Int) -> Int? {
        guard (0..<8).contains(file), (0..<8).contains(rank) else { return nil }
        return rank * 8 + file
    }

    /// Algebraic name such as "e4".
    public static func name(_ square: Int) -> String {
        let fileLetter = Character(UnicodeScalar(UInt8(97 + file(square))))
        return "\(fileLetter)\(rank(square) + 1)"
    }

    /// Parses an algebraic square name such as "e4".
    public static func parse(_ text: some StringProtocol) -> Int? {
        let characters = Array(text.lowercased())
        guard characters.count == 2,
              let fileValue = characters[0].asciiValue, (97...104).contains(fileValue),
              let rankValue = characters[1].wholeNumberValue, (1...8).contains(rankValue)
        else { return nil }
        return make(file: Int(fileValue) - 97, rank: rankValue - 1)
    }

    /// Whether the square is light. a1 is dark.
    public static func isLight(_ square: Int) -> Bool {
        (file(square) + rank(square)) % 2 == 1
    }

    /// File letter such as "e".
    public static func fileName(_ file: Int) -> String {
        String(Character(UnicodeScalar(UInt8(97 + file))))
    }
}
