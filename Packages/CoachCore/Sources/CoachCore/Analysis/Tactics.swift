import Foundation

/// Kinds of tactical patterns the coach can name.
public enum MotifKind: String, Codable, Sendable, CaseIterable {
    case capture
    case check
    case doubleCheck
    case discoveredCheck
    case discoveredAttack
    case fork
    case pin
    case skewer
    case threat
    case hangingPiece
    case promotion
    case checkmate
    case backRankMate
}

/// A tactical fact found on the board.
public struct Motif: Codable, Sendable, Hashable {
    public var kind: MotifKind
    /// The side that benefits from the pattern.
    public var side: Side
    public var squares: [String]
    /// A plain description, for example "the knight on e5 attacks the king on g8 and the rook on f7 at once".
    public var detail: String

    public init(kind: MotifKind, side: Side, squares: [String], detail: String) {
        self.kind = kind
        self.side = side
        self.squares = squares
        self.detail = detail
    }
}

/// Finds tactical patterns created by a move.
public enum TacticsDetector {
    /// Patterns created by playing `uci` in `before`.
    public static func motifs(for uci: String, in before: Snapshot) -> [Motif] {
        guard uci.count >= 4,
              let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = before[from],
              let after = before.applying(uci: uci),
              let moved = after[to]
        else { return [] }

        let side = mover.side
        let enemy = side.opponent
        var found: [Motif] = []

        if let captured = before[to] {
            found.append(Motif(
                kind: .capture, side: side, squares: [Squares.name(to)],
                detail: "the \(moved.kind.rawValue) takes the \(captured.kind.rawValue) on \(Squares.name(to))"
            ))
        } else if mover.kind == .pawn, Squares.file(from) != Squares.file(to) {
            found.append(Motif(
                kind: .capture, side: side, squares: [Squares.name(to)],
                detail: "the pawn takes en passant on \(Squares.name(to))"
            ))
        }

        if mover.kind == .pawn, moved.kind != .pawn {
            found.append(Motif(
                kind: .promotion, side: side, squares: [Squares.name(to)],
                detail: "the pawn promotes to a \(moved.kind.rawValue) on \(Squares.name(to))"
            ))
        }

        var givesCheck = false
        if let king = after.kingSquare(of: enemy) {
            let checkers = after.attackers(of: king, by: side)
            if checkers.count >= 2 {
                givesCheck = true
                found.append(Motif(
                    kind: .doubleCheck, side: side, squares: checkers.map(Squares.name),
                    detail: "double check from the \(describe(checkers, in: after)), so the king must move"
                ))
            } else if let checker = checkers.first, let checking = after[checker] {
                givesCheck = true
                if checker != to {
                    found.append(Motif(
                        kind: .discoveredCheck, side: side, squares: [Squares.name(checker)],
                        detail: "moving the \(moved.kind.rawValue) uncovers check from the \(checking.kind.rawValue) on \(Squares.name(checker))"
                    ))
                } else {
                    found.append(Motif(
                        kind: .check, side: side, squares: [Squares.name(king)],
                        detail: "the \(moved.kind.rawValue) on \(Squares.name(to)) gives check"
                    ))
                }
            }
        }

        let targets = after.attacks(from: to).filter { square in
            guard let target = after[square], target.side == enemy else { return false }
            if target.kind == .king { return true }
            let undefended = after.attackers(of: square, by: enemy).isEmpty
            guard target.kind.value >= 3 || undefended else { return false }
            return target.kind.tradeValue > moved.kind.tradeValue || undefended
        }
        let hasValuableTarget = targets.contains { after[$0]?.kind == .king || (after[$0]?.kind.value ?? 0) >= 3 }
        // A fork or threat only counts when the attacking piece can't simply be taken where it lands.
        let landingAttackers = after.attackers(of: to, by: enemy)
        let landingDefended = !after.attackers(of: to, by: side).isEmpty
        let cheapestAttacker = landingAttackers.compactMap { after[$0]?.kind.tradeValue }.min() ?? Int.max
        let landsSafely = landingAttackers.isEmpty || (landingDefended && cheapestAttacker >= moved.kind.tradeValue)
        if targets.count >= 2 && hasValuableTarget && landsSafely {
            found.append(Motif(
                kind: .fork, side: side, squares: [Squares.name(to)] + targets.map(Squares.name),
                detail: "the \(moved.kind.rawValue) on \(Squares.name(to)) attacks the \(describe(targets, in: after)) at once"
            ))
        } else if landsSafely, let target = targets.first(where: { (after[$0]?.kind.value ?? 0) >= 3 }), !givesCheck, let piece = after[target] {
            found.append(Motif(
                kind: .threat, side: side, squares: [Squares.name(target)],
                detail: "the \(moved.kind.rawValue) on \(Squares.name(to)) attacks the \(piece.kind.rawValue) on \(Squares.name(target))"
            ))
        }

        for square in after.squares(of: side) where square != to {
            guard let piece = after[square], piece.kind.isSlider else { continue }
            let earlier = Set(before.attacks(from: square))
            for target in after.attacks(from: square) where !earlier.contains(target) {
                guard let victim = after[target], victim.side == enemy, victim.kind != .king else { continue }
                let undefended = after.attackers(of: target, by: enemy).isEmpty
                guard victim.kind.tradeValue > piece.kind.tradeValue || (undefended && victim.kind.value >= 3) else { continue }
                found.append(Motif(
                    kind: .discoveredAttack, side: side, squares: [Squares.name(square), Squares.name(target)],
                    detail: "moving the \(moved.kind.rawValue) opens the \(piece.kind.rawValue) on \(Squares.name(square)) against the \(victim.kind.rawValue) on \(Squares.name(target))"
                ))
            }
        }

        let earlierLines = lineTactics(of: side, in: before)
        for tactic in lineTactics(of: side, in: after) {
            let existed = earlierLines.contains { $0.front == tactic.front && $0.back == tactic.back && $0.isPin == tactic.isPin }
            guard !existed,
                  let attacker = after[tactic.attacker],
                  let front = after[tactic.front],
                  let back = after[tactic.back]
            else { continue }
            let attackerName = "\(attacker.kind.rawValue) on \(Squares.name(tactic.attacker))"
            let frontName = "\(front.kind.rawValue) on \(Squares.name(tactic.front))"
            let backName = "\(back.kind.rawValue) on \(Squares.name(tactic.back))"
            if tactic.isPin {
                found.append(Motif(
                    kind: .pin, side: side, squares: [tactic.attacker, tactic.front, tactic.back].map(Squares.name),
                    detail: "the \(attackerName) pins the \(frontName) to the \(backName)"
                ))
            } else {
                found.append(Motif(
                    kind: .skewer, side: side, squares: [tactic.attacker, tactic.front, tactic.back].map(Squares.name),
                    detail: "the \(attackerName) skewers the \(frontName) and the \(backName) behind it"
                ))
            }
        }

        let looseEarlier = Set(loosePieces(of: side, in: before))
        for square in loosePieces(of: side, in: after) where !looseEarlier.contains(square) || square == to {
            guard let piece = after[square], piece.kind.value >= 3 else { continue }
            // A piece that just captured something worth as much is in an exchange, not left hanging.
            if square == to, let captured = before[to], captured.kind.value >= piece.kind.value { continue }
            let defended = !after.attackers(of: square, by: side).isEmpty
            found.append(Motif(
                kind: .hangingPiece, side: enemy, squares: [Squares.name(square)],
                detail: "the \(piece.kind.rawValue) on \(Squares.name(square)) is \(defended ? "attacked by a cheaper piece" : "attacked and undefended")"
            ))
        }

        return found
    }

    /// Pieces of `side` other than the king that are attacked and either undefended or attacked by a cheaper piece.
    public static func loosePieces(of side: Side, in snapshot: Snapshot) -> [Int] {
        snapshot.squares(of: side).filter { square in
            guard let piece = snapshot[square], piece.kind != .king else { return false }
            // Only attackers that can legally take count: a pinned piece is no threat to it.
            let attackers = snapshot.legalAttackers(of: square, by: side.opponent)
            guard let cheapest = attackers.compactMap({ snapshot[$0]?.kind.tradeValue }).min() else { return false }
            return snapshot.attackers(of: square, by: side).isEmpty || cheapest < piece.kind.tradeValue
        }
    }

    struct LineTactic: Hashable {
        let attacker: Int
        let front: Int
        let back: Int
        let isPin: Bool
    }

    /// Pins and skewers that pieces of `side` exert along lines.
    static func lineTactics(of side: Side, in snapshot: Snapshot) -> [LineTactic] {
        var result: [LineTactic] = []
        for square in snapshot.squares(of: side) {
            guard let piece = snapshot[square], piece.kind.isSlider else { continue }
            for direction in Snapshot.directions(for: piece.kind) {
                var hits: [Int] = []
                for target in snapshot.ray(from: square, direction: direction) where snapshot[target] != nil {
                    hits.append(target)
                    if hits.count == 2 { break }
                }
                guard hits.count == 2,
                      let front = snapshot[hits[0]], let back = snapshot[hits[1]],
                      front.side == side.opponent, back.side == side.opponent
                else { continue }
                if back.kind == .king || (back.kind.value > front.kind.value && back.kind.value > piece.kind.value) {
                    result.append(LineTactic(attacker: square, front: hits[0], back: hits[1], isPin: true))
                } else if front.kind.tradeValue > back.kind.tradeValue,
                          front.kind == .king || front.kind.tradeValue > piece.kind.tradeValue,
                          back.kind.value >= 3 || snapshot.attackers(of: hits[1], by: side.opponent).isEmpty {
                    result.append(LineTactic(attacker: square, front: hits[0], back: hits[1], isPin: false))
                }
            }
        }
        return result
    }

    /// Lists pieces as "king on g8 and the rook on f7".
    static func describe(_ squares: [Int], in snapshot: Snapshot) -> String {
        let names = squares.compactMap { square in
            snapshot[square].map { "\($0.kind.rawValue) on \(Squares.name(square))" }
        }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and the \(names[1])"
        default: return names.dropLast().joined(separator: ", the ") + ", and the " + names[names.count - 1]
        }
    }
}
