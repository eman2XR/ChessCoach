import Foundation

/// A strategic idea that fits the current position, with the pieces it is about.
public struct StrategyTip: Sendable, Hashable {
    public struct Mark: Sendable, Hashable {
        public var square: Int
        public var phrase: String
        public var role: HighlightRole
    }

    /// Matches a principle id in the knowledge base where one exists, for example "rooks_open_files".
    public var id: String
    public var text: String
    public var marks: [Mark]
    /// From the first mark to this square, when the idea has a direction.
    public var arrowTo: Int?
}

/// Finds strategic ideas for the student in a quiet position: plans and piece placement rather than tactics.
public struct StrategyAdvisor: Sendable {
    public let snapshot: Snapshot
    public let features: PositionFeatures
    public let student: Side
    public let describer: PlainDescriber

    public init(snapshot: Snapshot, features: PositionFeatures, student: Side, notation: Bool) {
        self.snapshot = snapshot
        self.features = features
        self.student = student
        describer = PlainDescriber(snapshot: snapshot, student: student, notation: notation)
    }

    /// Ideas that apply now, most useful first. Ideas matching `focus` come first.
    public func tips(focus: String? = nil) -> [StrategyTip] {
        let candidates: [StrategyTip?] = [
            kingActivity(), ownPassedPawn(), opponentPassedPawn(), tradeWhenAhead(), rookToOpenFile(),
            knightOnRim(), boxedInBishop(), uncastledEnemyKing(), weakKingShelter(), enemyIsolatedPawn(),
            bishopPair(), connectRooks(), worstPiece(),
        ]
        let tips = candidates.compactMap { $0 }
        guard let focus else { return tips }
        return tips.filter { $0.id == focus } + tips.filter { $0.id != focus }
    }

    // MARK: Ideas

    func kingActivity() -> StrategyTip? {
        guard features.phase == .endgame, !queensOnBoard, let king = snapshot.kingSquare(of: student),
              describer.ownDepth(king, for: student) <= 1 else { return nil }
        let center = nearestCenterSquare(to: king)
        return tip("king_activity", "In the endgame the king is a strong piece. Bring \(describer.piece(at: king)) toward the center.",
                   [(king, .yours)], arrowTo: center)
    }

    func ownPassedPawn() -> StrategyTip? {
        let passed = mine.passedPawns.compactMap(Squares.parse).filter { describer.ownDepth($0, for: student) >= 3 }
        guard features.phase != .opening,
              let pawn = passed.max(by: { describer.ownDepth($0, for: student) < describer.ownDepth($1, for: student) }),
              let front = square(inFrontOf: pawn, for: student)
        else { return nil }
        let id = features.phase == .endgame ? "outside_passer" : "passed_pawns_middlegame"
        if let blocker = snapshot[front] {
            guard blocker.side == student.opponent else { return nil }
            return tip("blockaded_passer",
                       "\(sentence(describer.piece(at: pawn))) is a passed pawn, but \(describer.piece(at: front)) is blocking it. Chasing that piece away frees your pawn to advance.",
                       [(pawn, .idea), (front, .target)])
        }
        return tip(id, "\(sentence(describer.piece(at: pawn))) is a passed pawn: no enemy pawn can stop it. Push it, with your pieces behind it.",
                   [(pawn, .idea)], arrowTo: front)
    }

    func opponentPassedPawn() -> StrategyTip? {
        let passed = theirs.passedPawns.compactMap(Squares.parse).filter {
            describer.ownDepth($0, for: student.opponent) >= 4
                && square(inFrontOf: $0, for: student.opponent).map { snapshot[$0] == nil } == true
        }
        guard let pawn = passed.max(by: { describer.ownDepth($0, for: student.opponent) < describer.ownDepth($1, for: student.opponent) })
        else { return nil }
        return tip("stop_passer", "\(sentence(describer.piece(at: pawn))) is a passed pawn and it's getting close. Put a piece in front of it to stop it.",
                   [(pawn, .danger)])
    }

    /// The square a pawn of `side` on `square` moves to next.
    func square(inFrontOf square: Int, for side: Side) -> Int? {
        Squares.make(file: Squares.file(square), rank: Squares.rank(square) + (side == .white ? 1 : -1))
    }

    func tradeWhenAhead() -> StrategyTip? {
        let lead = student == .white ? features.materialBalance : -features.materialBalance
        guard lead >= 2, features.phase != .opening else { return nil }
        return tip("trade_when_ahead", "You're ahead in material. Trading pieces, not pawns, makes your extra material count for more.", [])
    }

    func rookToOpenFile() -> StrategyTip? {
        guard features.phase != .opening, mine.rooksOnOpenFiles.isEmpty else { return nil }
        let open = features.openFiles.compactMap { name in (0..<8).first { Squares.fileName($0) == name } }
        let rooks = snapshot.squares(of: student).filter { snapshot[$0]?.kind == .rook }
        for rook in rooks {
            guard let file = open.min(by: { abs($0 - Squares.file(rook)) < abs($1 - Squares.file(rook)) }),
                  let target = Squares.make(file: file, rank: Squares.rank(rook)) else { continue }
            let line = describer.notation ? "The \(Squares.fileName(file))-file is open, with no pawns on it." : "There's an open line with no pawns on it."
            return tip("rooks_open_files", "\(line) Rooks love open lines, and \(describer.piece(at: rook)) would be strong there.",
                       [(rook, .idea)], arrowTo: target)
        }
        return nil
    }

    func knightOnRim() -> StrategyTip? {
        guard features.phase == .middlegame else { return nil }
        let knight = snapshot.squares(of: student).first { square in
            snapshot[square]?.kind == .knight && [0, 7].contains(Squares.file(square)) && describer.ownDepth(square, for: student) > 0
        }
        guard let knight else { return nil }
        return tip("worst_piece", "Knights on the edge reach fewer squares. \(sentence(describer.piece(at: knight))) would do more closer to the center.",
                   [(knight, .yours)], arrowTo: nearestCenterSquare(to: knight))
    }

    func boxedInBishop() -> StrategyTip? {
        guard features.phase == .middlegame else { return nil }
        let bishop = snapshot.squares(of: student).first { square in
            guard snapshot[square]?.kind == .bishop else { return false }
            let blockers = snapshot.attacks(from: square).filter { snapshot[$0] == PlacedPiece(.pawn, student) }
            return mobility(of: square) <= 2 && !blockers.isEmpty
        }
        guard let bishop else { return nil }
        return tip("bad_bishop", "\(sentence(describer.piece(at: bishop))) is boxed in by your own pawns. Look for a way to open a path for it.",
                   [(bishop, .yours)])
    }

    func uncastledEnemyKing() -> StrategyTip? {
        guard features.phase == .middlegame, !theirs.hasCastled, let king = snapshot.kingSquare(of: student.opponent),
              [3, 4].contains(Squares.file(king)), queensOnBoard else { return nil }
        return tip("attack_center_king", "\(sentence(describer.piece(at: king))) is still in the middle. Opening lines toward it, and bringing more pieces, can pay off.",
                   [(king, .target)])
    }

    func weakKingShelter() -> StrategyTip? {
        guard features.phase == .middlegame, mine.hasCastled, mine.kingShelterPawns <= 1, queensOnBoard,
              let king = snapshot.kingSquare(of: student) else { return nil }
        return tip("king_safety", "Few pawns are left in front of \(describer.piece(at: king)). Think twice before moving more of them, and keep defenders nearby.",
                   [(king, .yours)])
    }

    func enemyIsolatedPawn() -> StrategyTip? {
        guard features.phase == .middlegame, let pawn = theirs.isolatedPawns.compactMap(Squares.parse).first else { return nil }
        return tip("isolated_pawn", "\(sentence(describer.piece(at: pawn))) has no pawn neighbors to protect it. Aim your pieces at it.",
                   [(pawn, .target)])
    }

    func bishopPair() -> StrategyTip? {
        guard features.phase == .middlegame, mine.hasBishopPair, !theirs.hasBishopPair else { return nil }
        return tip("bishop_pair", "You have both bishops and your opponent doesn't. They get stronger as the position opens, so look for pawn trades.", [])
    }

    func connectRooks() -> StrategyTip? {
        guard features.phase != .endgame, mine.hasCastled, mine.undevelopedMinors.isEmpty else { return nil }
        let backRank = student == .white ? 0 : 7
        let rooks = snapshot.squares(of: student).filter { snapshot[$0]?.kind == .rook && Squares.rank($0) == backRank }
        guard rooks.count == 2 else { return nil }
        let low = min(Squares.file(rooks[0]), Squares.file(rooks[1]))
        let high = max(Squares.file(rooks[0]), Squares.file(rooks[1]))
        let between = (low + 1..<high).compactMap { Squares.make(file: $0, rank: backRank) }.filter { snapshot[$0] != nil }
        // Only one piece in the way, so moving it really does connect the rooks.
        guard between.count == 1, let blocker = between.first else { return nil }
        return tip("connect_rooks", "Your pieces are out. Lift \(describer.piece(at: blocker)) off the back row, forward and out of the way, and your rooks will see each other.",
                   [(blocker, .idea)])
    }

    func worstPiece() -> StrategyTip? {
        guard features.phase == .middlegame else { return nil }
        let pieces = snapshot.squares(of: student).filter {
            guard let kind = snapshot[$0]?.kind else { return false }
            return kind != .pawn && kind != .king
        }
        guard let worst = pieces.min(by: { mobility(of: $0) < mobility(of: $1) }), mobility(of: worst) <= 2 else { return nil }
        return tip("worst_piece", "\(sentence(describer.piece(at: worst))) isn't doing much. When nothing urgent is happening, improve your least active piece.",
                   [(worst, .yours)])
    }

    // MARK: Helpers

    private var mine: SideFeatures { features.features(for: student) }
    private var theirs: SideFeatures { features.features(for: student.opponent) }

    private var queensOnBoard: Bool {
        (0..<64).contains { snapshot[$0]?.kind == .queen }
    }

    /// Squares the piece attacks that are not occupied by its own side.
    func mobility(of square: Int) -> Int {
        guard let piece = snapshot[square] else { return 0 }
        return snapshot.attacks(from: square).filter { snapshot[$0]?.side != piece.side }.count
    }

    private func nearestCenterSquare(to square: Int) -> Int? {
        let center = [27, 28, 35, 36]
        return center.min { describer.distance($0, square) < describer.distance($1, square) }
    }

    private func sentence(_ text: String) -> String { PlainDescriber.sentence(text) }

    private func tip(_ id: String, _ text: String, _ marks: [(Int, HighlightRole)], arrowTo: Int? = nil) -> StrategyTip {
        StrategyTip(
            id: id,
            text: text,
            marks: marks.map { StrategyTip.Mark(square: $0.0, phrase: describer.piece(at: $0.0), role: $0.1) },
            arrowTo: arrowTo
        )
    }
}
