import Testing
@testable import CoachCore

@Suite("Snapshot")
struct SnapshotTests {
    @Test func startingPositionRoundTrips() throws {
        let snapshot = try #require(Snapshot(fen: Snapshot.startingFEN))
        #expect(snapshot.fen == Snapshot.startingFEN)
        #expect(snapshot.material(of: .white) == 39)
        #expect(snapshot.kingSquare(of: .black) == Squares.parse("e8"))
    }

    @Test func castlingMovesTheRookAndClearsRights() throws {
        let snapshot = try #require(Snapshot(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"))
        let after = try #require(snapshot.applying(uci: "e1g1"))
        #expect(after[try #require(Squares.parse("f1"))] == PlacedPiece(.rook, .white))
        #expect(after[try #require(Squares.parse("h1"))] == nil)
        #expect(after.castlingRights == "kq")
        #expect(after.sideToMove == .black)
    }

    @Test func enPassantRemovesTheCapturedPawn() throws {
        let snapshot = try #require(Snapshot(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1"))
        let after = try #require(snapshot.applying(uci: "e5d6"))
        #expect(after[try #require(Squares.parse("d5"))] == nil)
        #expect(after[try #require(Squares.parse("d6"))] == PlacedPiece(.pawn, .white))
    }

    @Test func promotionCreatesTheChosenPiece() throws {
        let snapshot = try #require(Snapshot(fen: "4k3/1P6/8/8/8/8/8/4K3 w - - 0 1"))
        let after = try #require(snapshot.applying(uci: "b7b8n"))
        #expect(after[try #require(Squares.parse("b8"))] == PlacedPiece(.knight, .white))
    }

    @Test func attacksAndChecks() throws {
        let snapshot = try #require(Snapshot(fen: Snapshot.startingFEN))
        let knight = try #require(Squares.parse("g1"))
        let targets = Set(snapshot.attacks(from: knight).map(Squares.name))
        #expect(targets == ["e2", "f3", "h3"])

        let mated = try #require(Snapshot(fen: "r1bqkb1r/pppp1Qpp/2n2n2/4p3/2B1P3/8/PPPP1PPP/RNB1K1NR b KQkq - 0 4"))
        #expect(mated.isInCheck(.black))
        #expect(mated.passingTurn() == nil)
    }
}

@Suite("Evaluation")
struct EvaluationTests {
    @Test func winProbabilityCurve() {
        #expect(WinProbability.forSideToMove(.centipawns(0)) == 50)
        let plusOne = WinProbability.forSideToMove(.centipawns(100))
        #expect(plusOne > 58 && plusOne < 60)
        #expect(WinProbability.forSideToMove(.mate(3)) == 100)
        #expect(WinProbability.forSideToMove(.mate(-2)) == 0)
        #expect(WinProbability.forSide(.black, score: .centipawns(100), sideToMove: .white) < 42)
    }

    @Test func classifiesByWinningChancesLost() {
        let fen = "4k3/8/3p4/8/8/3N4/8/4K3 w - - 0 1"
        let before = EngineAnalysis(fen: fen, lines: [
            EngineLine(rank: 1, depth: 18, score: .centipawns(320), moves: ["d3f4", "e8e7"]),
            EngineLine(rank: 2, depth: 18, score: .centipawns(300), moves: ["d3b4", "e8e7"]),
        ])
        let afterBlunder = EngineAnalysis(fen: "4k3/8/3p4/4N3/8/8/8/4K3 b - - 1 1", lines: [
            EngineLine(rank: 1, depth: 18, score: .centipawns(100), moves: ["d6e5"]),
        ])
        let blunder = MoveClassifier.assess(before: before, after: afterBlunder, playedUCI: "d3e5")
        #expect(blunder.quality == .blunder)
        #expect(blunder.bestSAN == "Nf4")
        #expect(blunder.playedSAN == "Ne5")

        let afterBest = EngineAnalysis(fen: "4k3/8/3p4/8/5N2/8/8/4K3 b - - 1 1", lines: [
            EngineLine(rank: 1, depth: 18, score: .centipawns(-320), moves: ["e8e7"]),
        ])
        #expect(MoveClassifier.assess(before: before, after: afterBest, playedUCI: "d3f4").quality == .best)
    }
}

@Suite("Tactics")
struct TacticsTests {
    @Test func knightForkOfKingAndRook() throws {
        let snapshot = try #require(Snapshot(fen: "r3k3/8/8/1N6/8/8/8/4K3 w - - 0 1"))
        let motifs = TacticsDetector.motifs(for: "b5c7", in: snapshot)
        let fork = try #require(motifs.first { $0.kind == .fork })
        #expect(fork.squares.contains("a8"))
        #expect(fork.squares.contains("e8"))
        #expect(motifs.contains { $0.kind == .check })
    }

    @Test func bishopPinsKnightToKing() throws {
        let snapshot = try #require(Snapshot(fen: "4k3/8/2n5/8/8/8/8/4KB2 w - - 0 1"))
        let motifs = TacticsDetector.motifs(for: "f1b5", in: snapshot)
        let pin = try #require(motifs.first { $0.kind == .pin })
        #expect(pin.detail == "the bishop on b5 pins the knight on c6 to the king on e8")
    }

    @Test func rookSkewersKingAndRook() throws {
        let snapshot = try #require(Snapshot(fen: "r3k3/8/8/8/8/8/8/4K2R w - - 0 1"))
        let motifs = TacticsDetector.motifs(for: "h1h8", in: snapshot)
        #expect(motifs.contains { $0.kind == .skewer })
        #expect(motifs.contains { $0.kind == .check })
    }

    @Test func discoveredAttackOnTheQueen() throws {
        let snapshot = try #require(Snapshot(fen: "4q1k1/8/8/8/4B3/8/8/4R1K1 w - - 0 1"))
        let motifs = TacticsDetector.motifs(for: "e4d5", in: snapshot)
        #expect(motifs.contains { $0.kind == .discoveredAttack && $0.squares.contains("e8") })
        #expect(motifs.contains { $0.kind == .check })
    }

    @Test func movingIntoAPawnAttackLeavesThePieceHanging() throws {
        let snapshot = try #require(Snapshot(fen: "4k3/8/3p4/8/8/3N4/8/4K3 w - - 0 1"))
        let hanging = TacticsDetector.motifs(for: "d3e5", in: snapshot).filter { $0.kind == .hangingPiece }
        #expect(hanging.count == 1)
        #expect(hanging.first?.side == .black)
    }

    @Test func lineStoryCountsMaterialAndNamesTheFork() throws {
        let story = try #require(LineStoryteller.story(fen: "r3k3/8/8/1N6/8/8/8/4K3 w - - 0 1", uci: ["b5c7", "e8d7", "c7a8"]))
        #expect(story.moves == ["Nc7+", "Kd7", "Nxa8"])
        #expect(story.materialSwing == 5)
        #expect(LineStoryteller.leadMotif(story.motifs, for: .white)?.motif.kind == .fork)
        #expect(story.summary.contains("wins material"))
    }

    @Test func backRankMateIsRecognised() throws {
        let story = try #require(LineStoryteller.story(fen: "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1", uci: ["a1a8"]))
        #expect(story.endsInMate)
        #expect(story.motifs.contains { $0.motif.kind == .backRankMate })
    }
}

@Suite("Features")
struct FeatureTests {
    @Test func startingPositionIsAnOpening() throws {
        let features = FeatureExtractor.features(of: try #require(Snapshot(fen: Snapshot.startingFEN)))
        #expect(features.phase == .opening)
        #expect(features.white.undevelopedMinors.count == 4)
        #expect(features.materialBalance == 0)
    }

    @Test func kingAndPawnEndgame() throws {
        let features = FeatureExtractor.features(of: try #require(Snapshot(fen: "8/5k2/8/3P4/8/8/5K2/8 w - - 0 1")))
        #expect(features.phase == .endgame)
        #expect(features.endgameType == .pawn)
        #expect(features.white.passedPawns == ["d5"])
    }
}

@Suite("Move review")
struct MoveReviewTests {
    static let start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

    static let before = EngineAnalysis(fen: start, lines: [
        EngineLine(rank: 1, depth: 20, score: .centipawns(40), moves: ["e2e4", "e7e5"]),
        EngineLine(rank: 2, depth: 20, score: .centipawns(35), moves: ["d2d4", "d7d5"]),
        EngineLine(rank: 3, depth: 20, score: .centipawns(30), moves: ["g1f3", "g8f6"]),
    ])

    @Test func ranksAMoveAmongTheTopChoices() {
        let afterFEN = "rnbqkbnr/pppppppp/8/8/3P4/8/PPP1PPPP/RNBQKBNR b KQkq d3 0 1"
        let after = EngineAnalysis(fen: afterFEN, lines: [EngineLine(rank: 1, depth: 20, score: .centipawns(-35), moves: ["d7d5"])])
        let assessment = MoveClassifier.assess(before: Self.before, after: after, playedUCI: "d2d4")
        let review = MoveReviewer.review(ply: 1, assessment: assessment, before: Self.before, after: after)
        #expect(review.rank == 2)
        #expect(review.rankDescription == "Stockfish's 2nd choice")
        #expect(review.options.map(\.san) == ["e4", "d4", "Nf3"])
        #expect(review.options[1].isPlayed)
        #expect(review.playedScore == .centipawns(35))
        #expect(review.accuracy > 95)
    }

    @Test func scoresAMoveOutsideTheTopChoicesFromTheNextPosition() {
        let afterFEN = "rnbqkbnr/pppppppp/8/8/8/7P/PPPPPPP1/RNBQKBNR b KQkq - 0 1"
        let after = EngineAnalysis(fen: afterFEN, lines: [EngineLine(rank: 1, depth: 20, score: .centipawns(20), moves: ["e7e5"])])
        let assessment = MoveClassifier.assess(before: Self.before, after: after, playedUCI: "h2h3")
        let review = MoveReviewer.review(ply: 1, assessment: assessment, before: Self.before, after: after)
        #expect(review.rank == nil)
        #expect(review.rankDescription == "Not in Stockfish's top 3")
        #expect(review.playedScore == .centipawns(-20))
        #expect(review.san == "h3")
        #expect(MoveReviewer.accuracy(loss: 0) > 99.9)
        #expect(MoveReviewer.accuracy(loss: 40) < 20)
    }
}

@Suite("Lost positions and invented tactics")
struct LostPositionTests {
    @Test func allowingMateInOneIsABlunderEvenWhenLost() {
        // From the student's game: White is lost either way, but rook to f1 allows mate at once.
        let fen = "8/1p2k1p1/p7/3Bp3/4PP2/3PBqPb/PPP4P/R5K1 w - - 1 26"
        let before = EngineAnalysis(fen: fen, lines: [
            EngineLine(rank: 1, depth: 18, score: .mate(-3), moves: ["e3c5", "e7d7"]),
        ])
        let after = EngineAnalysis(fen: "8/1p2k1p1/p7/3Bp3/4PP2/3PBqPb/PPP4P/5RK1 b - - 2 26", lines: [
            EngineLine(rank: 1, depth: 18, score: .mate(1), moves: ["f3f1"]),
        ])
        #expect(MoveClassifier.assess(before: before, after: after, playedUCI: "a1f1").quality == .blunder)
    }

    @Test func aReplyNamingAPinTheFactsDontGiveIsRejected() {
        var brief = CoachBrief(kind: .opponentMove, situation: "The coach moved.")
        brief.facts = ["My queen moves to h6."]
        let invented = CoachReply(say: "My queen is eyeing your bishop, and your pawn gets pinned to your king.")
        #expect(ReplyVerifier.problems(with: invented, for: brief).contains { $0.contains("pin") })
        brief.facts.append("It pins your pawn to your king.")
        #expect(!ReplyVerifier.problems(with: invented, for: brief).contains { $0.contains("pin") })
    }
}
