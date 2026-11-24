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
}
