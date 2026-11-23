import Foundation

public enum GamePhase: String, Codable, Sendable, CaseIterable {
    case opening
    case middlegame
    case endgame
}

/// Material families that decide which endgame knowledge applies.
public enum EndgameType: String, Codable, Sendable, CaseIterable {
    case pawn
    case rook
    case minorPiece
    case oppositeBishops
    case queen
    case rookAndMinor
    case mixed
}

/// Positional facts about one side.
public struct SideFeatures: Codable, Sendable, Hashable {
    public var material: Int
    /// Squares of knights and bishops still on their starting squares.
    public var undevelopedMinors: [String]
    public var kingSquare: String?
    public var hasCastled: Bool
    public var canStillCastle: Bool
    /// Own pawns on the two ranks in front of the king, on its file and the neighbouring files.
    public var kingShelterPawns: Int
    public var doubledPawnFiles: [String]
    public var isolatedPawns: [String]
    public var passedPawns: [String]
    public var rooksOnOpenFiles: [String]
    public var hasBishopPair: Bool
    public var queenHasMoved: Bool
}

/// Positional facts about a position, used to attach the right principles.
public struct PositionFeatures: Codable, Sendable, Hashable {
    public var phase: GamePhase
    /// White material minus Black material, in pawns.
    public var materialBalance: Int
    public var white: SideFeatures
    public var black: SideFeatures
    public var openFiles: [String]
    public var endgameType: EndgameType?

    public func features(for side: Side) -> SideFeatures {
        side == .white ? white : black
    }
}

public enum FeatureExtractor {
    public static func features(of snapshot: Snapshot) -> PositionFeatures {
        let phase = phase(of: snapshot)
        let openFiles = (0..<8).filter { file in
            !(0..<8).contains { rank in snapshot[rank * 8 + file]?.kind == .pawn }
        }
        return PositionFeatures(
            phase: phase,
            materialBalance: snapshot.material(of: .white) - snapshot.material(of: .black),
            white: sideFeatures(.white, in: snapshot, openFiles: openFiles),
            black: sideFeatures(.black, in: snapshot, openFiles: openFiles),
            openFiles: openFiles.map(Squares.fileName),
            endgameType: phase == .endgame ? endgameType(of: snapshot) : nil
        )
    }

    public static func phase(of snapshot: Snapshot) -> GamePhase {
        let nonPawn = snapshot.nonPawnMaterial(of: .white) + snapshot.nonPawnMaterial(of: .black)
        let queens = (0..<64).filter { snapshot[$0]?.kind == .queen }.count
        if nonPawn <= 20 || (queens == 0 && nonPawn <= 26) {
            return .endgame
        }
        let undeveloped = undevelopedMinors(.white, in: snapshot).count + undevelopedMinors(.black, in: snapshot).count
        if snapshot.plyCount <= 24 && nonPawn >= 52 && undeveloped >= 2 {
            return .opening
        }
        if snapshot.plyCount <= 12 && nonPawn >= 56 {
            return .opening
        }
        return .middlegame
    }

    static func undevelopedMinors(_ side: Side, in snapshot: Snapshot) -> [Int] {
        let homes: [(Int, PieceKind)] = side == .white
            ? [(1, .knight), (6, .knight), (2, .bishop), (5, .bishop)]
            : [(57, .knight), (62, .knight), (58, .bishop), (61, .bishop)]
        return homes.compactMap { square, kind in
            snapshot[square] == PlacedPiece(kind, side) ? square : nil
        }
    }

    static func sideFeatures(_ side: Side, in snapshot: Snapshot, openFiles: [Int]) -> SideFeatures {
        let pawns = snapshot.squares(of: side).filter { snapshot[$0]?.kind == .pawn }
        let enemyPawns = snapshot.squares(of: side.opponent).filter { snapshot[$0]?.kind == .pawn }
        let pawnFiles = pawns.map(Squares.file)
        let forward = side == .white ? 1 : -1

        let doubled = Set(pawnFiles.filter { file in pawnFiles.filter { $0 == file }.count > 1 })
        let isolated = pawns.filter { square in
            let file = Squares.file(square)
            return !pawnFiles.contains(file - 1) && !pawnFiles.contains(file + 1)
        }
        let passed = pawns.filter { square in
            let file = Squares.file(square)
            let rank = Squares.rank(square)
            return !enemyPawns.contains { enemy in
                abs(Squares.file(enemy) - file) <= 1 && (Squares.rank(enemy) - rank) * forward > 0
            }
        }

        let king = snapshot.kingSquare(of: side)
        var shelter = 0
        if let king {
            for fileOffset in -1...1 {
                for step in 1...2 {
                    if let square = Squares.make(file: Squares.file(king) + fileOffset, rank: Squares.rank(king) + step * forward),
                       snapshot[square] == PlacedPiece(.pawn, side) {
                        shelter += 1
                    }
                }
            }
        }
        let backRank = side == .white ? 0 : 7
        let castledSquares = [6, 2, 1].compactMap { Squares.make(file: $0, rank: backRank) }
        let hasCastled = king.map { castledSquares.contains($0) } ?? false
        let rights = side == .white ? "KQ" : "kq"
        let canStillCastle = snapshot.castlingRights.contains { rights.contains($0) }

        let rooks = snapshot.squares(of: side).filter { snapshot[$0]?.kind == .rook }
        let bishops = snapshot.squares(of: side).filter { snapshot[$0]?.kind == .bishop }
        let queenHome = side == .white ? 3 : 59
        let queens = snapshot.squares(of: side).filter { snapshot[$0]?.kind == .queen }

        return SideFeatures(
            material: snapshot.material(of: side),
            undevelopedMinors: undevelopedMinors(side, in: snapshot).map(Squares.name),
            kingSquare: king.map(Squares.name),
            hasCastled: hasCastled,
            canStillCastle: canStillCastle,
            kingShelterPawns: shelter,
            doubledPawnFiles: doubled.sorted().map(Squares.fileName),
            isolatedPawns: isolated.map(Squares.name),
            passedPawns: passed.map(Squares.name),
            rooksOnOpenFiles: rooks.filter { openFiles.contains(Squares.file($0)) }.map(Squares.name),
            hasBishopPair: Set(bishops.map(Squares.isLight)).count == 2,
            queenHasMoved: !queens.isEmpty && !queens.contains(queenHome)
        )
    }

    static func endgameType(of snapshot: Snapshot) -> EndgameType {
        var kinds: [Side: [PieceKind]] = [.white: [], .black: []]
        var bishopColors: [Side: [Bool]] = [.white: [], .black: []]
        for square in 0..<64 {
            guard let piece = snapshot[square], piece.kind != .king, piece.kind != .pawn else { continue }
            kinds[piece.side, default: []].append(piece.kind)
            if piece.kind == .bishop { bishopColors[piece.side, default: []].append(Squares.isLight(square)) }
        }
        let all = Set((kinds[.white] ?? []) + (kinds[.black] ?? []))
        if all.isEmpty { return .pawn }
        if all == [.rook] { return .rook }
        if all == [.queen] { return .queen }
        if all.isSubset(of: [.knight, .bishop]) {
            if kinds[.white] == [.bishop], kinds[.black] == [.bishop],
               let white = bishopColors[.white]?.first, let black = bishopColors[.black]?.first, white != black {
                return .oppositeBishops
            }
            return .minorPiece
        }
        if all.isSubset(of: [.rook, .knight, .bishop]) { return .rookAndMinor }
        return .mixed
    }
}
