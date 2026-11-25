import Testing
@testable import CoachCore

@Suite("Game notes")
struct GameNotesTests {
    @Test func materialIsSaidFromTheSeats() {
        // White (the coach) has a rook for Black's bishop and pawn.
        let snapshot = Snapshot(fen: "4k3/8/8/8/8/8/8/R3K3 w - - 0 1")!
        #expect(GameNotes.material(snapshot, student: .black) == "the coach is up a rook.")
        let trade = Snapshot(fen: "4k3/p7/8/8/8/8/1b6/R3K3 w - - 0 1")!
        #expect(GameNotes.material(trade, student: .black) == "the coach is up 1 point: an extra rook, against an extra bishop and pawn for the student.")
        #expect(GameNotes.material(Snapshot(fen: Snapshot.startingFEN)!, student: .white) == "even.")
    }

    @Test func aSwingThatIsUndoneIsNotATurningPoint() {
        let turns = [
            GameNotes.Turn(moveNumber: 10, side: .white, san: "Qd4", scoreAfter: .centipawns(-500), quality: .blunder),
            GameNotes.Turn(moveNumber: 10, side: .black, san: "a6", scoreAfter: .centipawns(0)),
            GameNotes.Turn(moveNumber: 11, side: .white, san: "Nf3", scoreAfter: .centipawns(0)),
            GameNotes.Turn(moveNumber: 11, side: .black, san: "h6", scoreAfter: .centipawns(10)),
        ]
        #expect(GameNotes.turningPoints(turns, student: .white).isEmpty)
        let lasting = [
            GameNotes.Turn(moveNumber: 10, side: .white, san: "Qd4", scoreAfter: .centipawns(-500), quality: .blunder),
            GameNotes.Turn(moveNumber: 10, side: .black, san: "Nxd4", scoreAfter: .centipawns(-520)),
            GameNotes.Turn(moveNumber: 11, side: .white, san: "Nf3", scoreAfter: .centipawns(-510)),
        ]
        let points = GameNotes.turningPoints(lasting, student: .white)
        #expect(points.count == 1)
        #expect(points.first?.text == "Move 10, the student played queen to d4, a blunder: from about equal to the coach winning.")
    }

    @Test func aChanceLeftAndTakenIsOneTurningPoint() {
        let turns = [
            GameNotes.Turn(moveNumber: 18, side: .black, san: "Qa3", scoreAfter: .centipawns(160), leftAChance: true),
            GameNotes.Turn(moveNumber: 19, side: .white, san: "bxa3", scoreAfter: .centipawns(450)),
            GameNotes.Turn(moveNumber: 19, side: .black, san: "Nf6", scoreAfter: .centipawns(460)),
            GameNotes.Turn(moveNumber: 20, side: .white, san: "Nf3", scoreAfter: .centipawns(455)),
        ]
        let points = GameNotes.turningPoints(turns, student: .white)
        #expect(points.map(\.text) == ["Move 19, the student played pawn takes a3: from about equal to the student winning (taking the chance you left on purpose)."])
    }

    @Test func guideTextIsMadeNeutral() {
        #expect(GameNotes.impersonal("Put your rook behind passed pawns, your own or your opponent's.")
            == "Put the rook behind passed pawns, either side's.")
    }

    @Test func notesNeverUsePronounsForPieces() {
        let fen = "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3"
        let notes = GameNotes.text(GameNotes.Inputs(playerSide: .white, fen: fen, turns: [], opening: "King's Pawn Game",
                                                    lines: [EngineLine(rank: 1, depth: 12, score: .centipawns(30), moves: ["f1b5"])]))
        #expect(notes.contains("Score: Opening; the position is about equal (+0.3 for the student)."))
        #expect(notes.contains("The student's best moves now"))
        #expect(notes.range(of: #"\b(my|your) (king|queen|rook|bishop|knight|pawn)"#, options: .regularExpression) == nil)
    }
}

@Suite("Praise and the score")
struct PraiseAndScoreTests {
    static let builder = MomentBuilder(book: nil, knowledge: .empty)

    /// The student's top move, d3 to f4, in a position Stockfish scores at `scoreAfter` for the student.
    func bestMove(scoreAfter: Int) throws -> CoachBrief {
        let fenBefore = "4k3/8/3p4/8/8/3N4/8/4K3 w - - 0 1"
        let fenAfter = "4k3/8/3p4/8/5N2/8/8/4K3 b - - 1 1"
        let inputs = MomentInputs(
            kind: .playerMove, playerSide: .white, fen: fenAfter, fenBefore: fenBefore, lastMoveUCI: "d3f4",
            analysisBefore: EngineAnalysis(fen: fenBefore, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(scoreAfter), moves: ["d3f4", "e8e7"]),
                EngineLine(rank: 2, depth: 18, score: .centipawns(scoreAfter - 150), moves: ["d3b4", "e8e7"]),
            ]),
            analysisNow: EngineAnalysis(fen: fenAfter, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(-scoreAfter), moves: ["e8e7", "e1e2"]),
            ]),
            gameFENs: [fenBefore, fenAfter]
        )
        let moment = try #require(Self.builder.build(inputs, profile: StudentProfile()))
        return BriefBuilder.build(from: moment, recentLines: [])
    }

    @Test func aGoodMoveInAPlayableGameIsPraised() throws {
        let brief = try bestMove(scoreAfter: 40)
        #expect(brief.topic?.hasPrefix("praise") == true)
    }

    @Test func theBestTryInALostGameIsNotPraised() throws {
        let brief = try bestMove(scoreAfter: -900)
        #expect(brief.topic == nil)
        #expect(brief.situation.contains("lost position"))
    }
}

@Suite("Choosing the coach's move")
struct CoachMoveChoiceTests {
    @Test func candidatesComeFromTheEngineLinesAndTheChoiceMustBeOne() {
        let analysis = EngineAnalysis(fen: Snapshot.startingFEN, lines: [
            EngineLine(rank: 1, depth: 12, score: .centipawns(30), moves: ["e2e4", "e7e5"]),
            EngineLine(rank: 2, depth: 12, score: .centipawns(25), moves: ["d2d4", "d7d5"]),
        ])
        let candidates = CoachMoveChoice.candidates(from: analysis, student: .black)
        #expect(candidates.map(\.san) == ["e4", "d4"])
        #expect(candidates.first?.line == ["e4", "e5"])
        #expect(candidates.first?.lineInWords == ["the coach's pawn moves from e2 to e4", "the student's pawn moves from e7 to e5"])
        #expect(CoachMoveChoice.chosen(.init(move: "d4", say: "x", trap: nil), from: candidates)?.uci == "d2d4")
        #expect(CoachMoveChoice.chosen(.init(move: "Nf3", say: "x", trap: nil), from: candidates) == nil)
        let message = CoachMoveChoice.message(notes: "[Game] notes", candidates: candidates, studentRating: 1130, theme: "endgame_technique")
        #expect(message.contains("1. e4 (pawn to e4), score +0.3, line: e4 e5"))
    }

    @Test func weakerCandidatesArePricedAgainstTheBestMove() {
        let analysis = EngineAnalysis(fen: Snapshot.startingFEN, lines: [
            EngineLine(rank: 3, depth: 12, score: .centipawns(10), moves: ["g1f3"]),
            EngineLine(rank: 4, depth: 12, score: .centipawns(-150), moves: ["f2f3"]),
        ])
        let candidates = CoachMoveChoice.candidates(from: analysis, student: .black, best: .centipawns(40))
        #expect(candidates.map(\.cost) == [30, 190])
        #expect(candidates.map(\.isMistake) == [false, true])
        let message = CoachMoveChoice.message(notes: "", candidates: candidates, studentRating: 1130, theme: nil, bestSAN: "e4")
        #expect(message.contains("The strongest move here, e4, is above the student's level"))
        #expect(message.contains("2. f3 (pawn to f3), score -1.5, a mistake: about 1.9 pawns worse than the best move"))
        #expect(!message.contains("Nf3 (knight to f3), score +0.1, a mistake"))
    }
}

struct PlayerLevelTests {
    @Test func levelsFollowTheRating() {
        #expect(PlayerLevel(rating: 600) == .beginner)
        #expect(PlayerLevel(rating: 799) == .beginner)
        #expect(PlayerLevel(rating: 800) == .intermediate)
        #expect(PlayerLevel(rating: 1399) == .intermediate)
        #expect(PlayerLevel(rating: 1400) == .advanced)
        #expect(PlayerLevel.beginner.wantsBasics && !PlayerLevel.intermediate.wantsBasics)
        #expect(PlayerLevel.intermediate.wantsHabitTips && !PlayerLevel.advanced.wantsHabitTips)
        #expect(PlayerLevel.advanced.guidance(rating: 1800).contains("rated about 1800"))
    }
}
