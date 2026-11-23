import Foundation

/// Describes pieces, places and moves the way a coach talks at the board, with left and right as the student
/// sees them from their seat. With `notation` on, square names are added so the student can learn them.
public struct PlainDescriber: Sendable {
    public let snapshot: Snapshot
    public let student: Side
    /// Whether to name squares, for a student learning notation.
    public let notation: Bool

    public init(snapshot: Snapshot, student: Side, notation: Bool = false) {
        self.snapshot = snapshot
        self.student = student
        self.notation = notation
    }

    /// "your", or "black's" for the opponent.
    public func owner(of side: Side) -> String {
        side == student ? "your" : "\(side.rawValue)'s"
    }

    /// For example "your right knight", "black's queen", or "your knight on f3" with notation on.
    public func piece(at square: Int) -> String {
        piece(at: square, ownerWord: nil)
    }

    /// The piece phrase with another owner word, for example "their bishop on e6" after "Black is threatening".
    public func piece(at square: Int, ownerWord: String?) -> String {
        guard notation, let piece = snapshot[square] else { return basicPiece(at: square, ownerWord: ownerWord) }
        return "\(ownerWord ?? owner(of: piece.side)) \(piece.kind.rawValue) on \(Squares.name(square))"
    }

    /// A place on the board, for example "next to black's king", or the square name with notation on.
    public func place(_ square: Int) -> String {
        if notation { return Squares.name(square) }
        if let king = snapshot.kingSquare(of: student.opponent), distance(square, king) <= 1 {
            return "next to \(student.opponent.rawValue)'s king"
        }
        if let king = snapshot.kingSquare(of: student), distance(square, king) <= 1 {
            return "next to your king"
        }
        if (2...5).contains(Squares.file(square)), (3...4).contains(Squares.rank(square)) {
            return "in the center"
        }
        let left = fromLeft(square)
        let side = left <= 2 ? "on the left" : (left >= 5 ? "on the right" : "in the middle")
        let half = depth(square) <= 3 ? "on your side" : "on \(student.opponent.rawValue)'s side"
        return "\(side), \(half)"
    }

    /// What a move does. The student's moves read as instructions ("bring your right knight out toward the center"),
    /// the opponent's as statements ("black's bishop takes your knight"). With notation on, moves name both squares
    /// ("move your knight from h3 to g5").
    public func move(_ uci: String) -> String {
        guard let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = snapshot[from]
        else { return "that move" }
        let mine = mover.side == student
        let subject = notation ? "\(owner(of: mover.side)) \(mover.kind.rawValue)" : basicPiece(at: from)
        let route = "from \(Squares.name(from)) to \(Squares.name(to))"
        let givesCheck = snapshot.applying(uci: uci)?.isInCheck(mover.side.opponent) ?? false
        let check = givesCheck ? ", with check" : ""

        if mover.kind == .king, abs(Squares.file(to) - Squares.file(from)) == 2 {
            let wing = Squares.file(to) == 6 ? "kingside" : "queenside"
            let action = notation ? "castle \(wing)" : "castle"
            return (mine ? "\(action), tucking your king into safety" : "\(mover.side.rawValue) castles \(notation ? wing : "")".trimmingCharacters(in: .whitespaces)) + check
        }
        if snapshot[to] != nil {
            let target = piece(at: to)
            let attacker = piece(at: from)
            return (mine ? "take \(target) with \(attacker)" : "\(attacker) takes \(target)") + check
        }
        if mover.kind == .pawn {
            if Squares.file(from) != Squares.file(to) {
                let pawn = piece(at: from)
                return (mine ? "take the pawn in passing with \(pawn)" : "\(pawn) takes your pawn in passing") + check
            }
            if Squares.rank(to) == 7 || Squares.rank(to) == 0 {
                if notation {
                    return (mine ? "push \(subject) \(route) to make a new queen" : "\(subject) goes \(route) and becomes a queen") + check
                }
                return (mine ? "push \(subject) to make a new queen on the last row" : "\(subject) becomes a queen on the last row") + check
            }
            let steps = abs(Squares.rank(to) - Squares.rank(from)) == 2 ? "two squares" : "one square"
            let motion = notation ? route : "forward \(steps)"
            return (mine ? "push \(subject) \(motion)" : "\(subject) moves \(motion)") + check
        }

        let direction: String
        if notation {
            direction = route
        } else if let king = snapshot.kingSquare(of: mover.side.opponent), distance(to, king) <= 2 {
            direction = "toward \(owner(of: mover.side.opponent)) king"
        } else if (2...5).contains(Squares.file(to)), (2...5).contains(Squares.rank(to)) {
            direction = "toward the center"
        } else if ownDepth(to, for: mover.side) < ownDepth(from, for: mover.side) {
            direction = "back"
        } else if fromLeft(to) < fromLeft(from) {
            direction = "to the left"
        } else if fromLeft(to) > fromLeft(from) {
            direction = "to the right"
        } else {
            direction = "forward"
        }
        let developing = mover.kind.isMinor && ownDepth(from, for: mover.side) == 0
        if mine {
            return (developing ? "bring \(subject) out \(direction)" : "move \(subject) \(direction)") + check
        }
        return (developing ? "\(subject) comes out \(direction)" : "\(subject) moves \(direction)") + check
    }

    /// Material in words.
    public static func material(_ pawns: Int) -> String {
        switch pawns {
        case ...1: "a pawn"
        case 2: "two pawns"
        case 3...4: "a piece"
        case 5...7: "a rook"
        default: "the queen"
        }
    }

    /// Joins phrases as "a", "a and b" or "a, b and c".
    public static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }

    /// The text with its first letter in upper case.
    public static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// The text with its first letter in lower case.
    public static func clause(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    /// The piece phrase without a square name.
    func basicPiece(at square: Int, ownerWord: String? = nil) -> String {
        guard let piece = snapshot[square] else { return place(square) }
        if piece.kind == .pawn { return pawn(at: square, piece, ownerWord: ownerWord) }
        let siblings = snapshot.squares(of: piece.side).filter { $0 != square && snapshot[$0]?.kind == piece.kind }
        var adjective = ""
        if siblings.count == 1, let other = siblings.first {
            let mine = fromLeft(square)
            let theirs = fromLeft(other)
            if mine < theirs {
                adjective = "left "
            } else if mine > theirs {
                adjective = "right "
            } else {
                adjective = ownDepth(square, for: piece.side) < ownDepth(other, for: piece.side) ? "back " : "front "
            }
        }
        return "\(ownerWord ?? owner(of: piece.side)) \(adjective)\(piece.kind.rawValue)"
    }

    func pawn(at square: Int, _ piece: PlacedPiece, ownerWord: String? = nil) -> String {
        let file = Squares.file(square)
        let owner = ownerWord ?? owner(of: piece.side)
        if let king = snapshot.kingSquare(of: piece.side),
           Squares.file(king) == file, abs(Squares.rank(king) - Squares.rank(square)) <= 2 {
            return "the pawn in front of \(owner) king"
        }
        if file == 3 || file == 4 { return "\(owner) center pawn" }
        let left = fromLeft(square)
        if left == 0 { return "\(owner) pawn on the far left" }
        if left == 7 { return "\(owner) pawn on the far right" }
        return "\(owner) pawn on the \(left < 4 ? "left" : "right")"
    }

    /// Files counted from the student's left, 0 to 7.
    func fromLeft(_ square: Int) -> Int {
        student == .white ? Squares.file(square) : 7 - Squares.file(square)
    }

    /// Rows counted from the student's back row, 0 to 7.
    func depth(_ square: Int) -> Int {
        ownDepth(square, for: student)
    }

    /// Rows counted from `side`'s own back row, 0 to 7.
    func ownDepth(_ square: Int, for side: Side) -> Int {
        side == .white ? Squares.rank(square) : 7 - Squares.rank(square)
    }

    func distance(_ first: Int, _ second: Int) -> Int {
        max(abs(Squares.file(first) - Squares.file(second)), abs(Squares.rank(first) - Squares.rank(second)))
    }
}
