import Testing
@testable import CoachCore

@Suite("Obvious moves")
struct MoveObviousnessTests {
    @Test func takingBackIsObvious() {
        // White took on d5 with the knight; Black takes back with the pawn on e6.
        let beforeWhite = "rnbqkb1r/ppp2ppp/4pn2/3p4/3P4/2N5/PPP1PPPP/R1BQKBNR w KQkq - 0 4"
        let beforeBlack = "rnbqkb1r/ppp2ppp/4pn2/3N4/3P4/8/PPP1PPPP/R1BQKBNR b KQkq - 0 4"
        #expect(MoveObviousness.isObvious(fenBefore: beforeBlack, uci: "e6d5", positionBeforeOpponent: beforeWhite))
    }

    @Test func gettingOutOfCheckIsObvious() {
        let fen = "rnbqkbnr/ppp2ppp/8/1B1pp3/4P3/8/PPPP1PPP/RNBQK1NR b KQkq - 1 3"
        #expect(MoveObviousness.isObvious(fenBefore: fen, uci: "c7c6", positionBeforeOpponent: nil))
    }

    @Test func movingAnAttackedPieceAwayIsObvious() {
        // The pawn on e5 attacks the knight on f6, which steps away.
        let fen = "rnbqkb1r/pppp1ppp/5n2/4P3/8/8/PPPP1PPP/RNBQKBNR b KQkq - 0 3"
        #expect(MoveObviousness.isObvious(fenBefore: fen, uci: "f6d5", positionBeforeOpponent: nil))
    }

    @Test func aDevelopingMoveIsNotObvious() {
        let fen = "rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2"
        #expect(!MoveObviousness.isObvious(fenBefore: fen, uci: "g1f3", positionBeforeOpponent: nil))
        #expect(!MoveObviousness.takesFreePiece(fenBefore: fen, uci: "g1f3"))
    }

    @Test func takingAnUndefendedBishopIsAFreePiece() {
        // Black's bishop on h3 is attacked by the g2 pawn and not defended.
        let fen = "rn1qkb1r/pp2pppp/8/2Pp4/P3n3/5N1b/1PPBPPPP/RN1QKBR1 w Qkq - 1 7"
        #expect(MoveObviousness.takesFreePiece(fenBefore: fen, uci: "g2h3"))
    }

    @Test func takingADefendedQueenWithTheQueenIsATrade() {
        // The black queen on c6 is defended by the rook on c8.
        let fen = "2r1r1k1/3n1p1p/ppq3p1/2b1P3/1B3PP1/P3NQ1P/1PPR4/1K5R w - - 2 27"
        #expect(!MoveObviousness.takesFreePiece(fenBefore: fen, uci: "f3c6"))
    }

    @Test func theOnlyLegalMoveIsObvious() {
        // Black's king on h8 can only go to g8; nothing else can move.
        let fen = "7k/8/6K1/8/8/8/8/1R6 b - - 0 1"
        #expect(MoveObviousness.legalMoveCount(fen) == 1)
        #expect(MoveObviousness.isObvious(fenBefore: fen, uci: "h8g8", positionBeforeOpponent: nil))
    }
}

@Suite("Trapped pieces")
struct TrappedPieceTests {
    @Test func aQueenWithEverySquareCoveredIsTrapped() throws {
        // The knight on f5 attacks the queen on g3: h3 and f3 are covered by the bishop on g4, h4 by the knight,
        // f4 by the pawn on e5, and taking on e5 or g4 loses the queen.
        let snapshot = try #require(Snapshot(fen: "1q1r1rk1/pp2bppp/5n2/4pnN1/6b1/1BNPB1Q1/PPP2PPP/R3R1K1 w - - 10 15"))
        #expect(TacticsDetector.trappedPieces(of: .white, in: snapshot) == [Squares.parse("g3")!])
    }

    @Test func aQueenWithASafeSquareIsNotTrapped() throws {
        // The same idea with the king on h1: the queen can step back to g1.
        let snapshot = try #require(Snapshot(fen: "1q1r1rk1/pp2bppp/5n2/4pnN1/6b1/1BNP2Q1/PPP2PPP/R1B1R2K w - - 9 15"))
        #expect(TacticsDetector.trappedPieces(of: .white, in: snapshot).isEmpty)
    }
}

struct PinnedAttackerTests {
    /// From a real game: the coach said its g7 pawn could take the bishop on h6, but the queen on g3 pins it.
    @Test func aPinnedPieceCannotTake() throws {
        let snapshot = try #require(Snapshot(fen: "r4rk1/pp2qppp/2p1b2B/8/1PPbN3/P2P2Q1/4BPPP/1R4K1 b - - 5 21"))
        let h6 = try #require(Squares.parse("h6"))
        #expect(snapshot.attackers(of: h6, by: .black) == [try #require(Squares.parse("g7"))])
        #expect(snapshot.legalAttackers(of: h6, by: .black).isEmpty)
        #expect(!TacticsDetector.loosePieces(of: .white, in: snapshot).contains(h6))
    }

    @Test func anUnpinnedPieceCanTake() throws {
        let snapshot = try #require(Snapshot(fen: "r4rk1/pp2qppp/2p1b2B/8/1PPbN3/P2P4/4BPPP/1R2Q1K1 b - - 5 21"))
        let h6 = try #require(Squares.parse("h6"))
        #expect(snapshot.legalAttackers(of: h6, by: .black) == [try #require(Squares.parse("g7"))])
    }
}

struct PromotionObviousnessTests {
    @Test func promotingAPawnIsObvious() {
        #expect(MoveObviousness.isObvious(fenBefore: "8/4P1k1/8/8/8/8/6K1/8 w - - 0 1", uci: "e7e8q", positionBeforeOpponent: nil))
    }
}

@Suite("What the coach's own move does")
struct CoachMovePurposeTests {
    @Test func aRookThatGuardsAnAttackedPawnSaysSo() throws {
        // Black's rook goes from h8 to f8 to guard f7, which White's knight on g5 and bishop on c4 attack.
        let before = try #require(Snapshot(fen: "r1bqk2r/pppp1ppp/2n2n2/4p1N1/1bB1P3/2N5/PPPP1PPP/R1BQK2R b KQkq - 7 5"))
        let after = try #require(Snapshot(fen: "r1bqkr2/pppp1ppp/2n2n2/4p1N1/1bB1P3/2N5/PPPP1PPP/R1BQK2R w KQq - 8 6"))
        let describer = PlainDescriber(snapshot: after, student: .white)
        let purpose = try #require(BriefBuilder.purpose(of: Squares.parse("f8")!, from: Squares.parse("h8")!,
                                                        before: before, after: after, student: .white, describer: describer))
        #expect(purpose.hasPrefix("It guards"))
        #expect(purpose.contains("pawn"))
    }

    @Test func aMoveThatDoesNothingNewHasNoPurpose() throws {
        // Black's knight goes back from f6 to g8: it attacks nothing new and guards nothing under attack.
        let before = try #require(Snapshot(fen: "rnbqkb1r/pppp1ppp/5n2/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 2 2"))
        let after = try #require(Snapshot(fen: "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 3 3"))
        let describer = PlainDescriber(snapshot: after, student: .white)
        #expect(BriefBuilder.purpose(of: Squares.parse("g8")!, from: Squares.parse("f6")!,
                                     before: before, after: after, student: .white, describer: describer) == nil)
    }
}

@Suite("Praise for a piece that can be taken")
struct TradePraiseTests {
    @Test func aCaptureThatCanBeTakenBackIsATradeNotACentrePiece() throws {
        // From the student's game: knight takes d5, and Black's pawn on c6 takes back.
        let before = "r1b1kb1r/1pqn1pp1/p1ppp2p/3nP3/3P4/2NBBN2/PPPQ1PPP/R4RK1 w kq - 1 10"
        let after = "r1b1kb1r/1pqn1pp1/p1ppp2p/3NP3/3P4/3BBN2/PPPQ1PPP/R4RK1 b kq - 0 10"
        let inputs = MomentInputs(
            kind: .playerMove, playerSide: .white, fen: after, fenBefore: before, lastMoveUCI: "c3d5",
            analysisBefore: EngineAnalysis(fen: before, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(120), moves: ["c3d5", "c6d5"]),
                EngineLine(rank: 2, depth: 18, score: .centipawns(90), moves: ["f1e1", "d5c3"]),
            ]),
            analysisNow: EngineAnalysis(fen: after, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(-120), moves: ["c6d5"]),
            ]),
            gameFENs: [before, after]
        )
        let moment = try #require(MomentBuilder(book: nil, knowledge: .empty).build(inputs, profile: StudentProfile()))
        let brief = BriefBuilder.build(from: moment, recentLines: [])
        #expect(brief.topic == "praise:trade")
        #expect(brief.facts.contains { $0.contains("trade") })
    }
}
