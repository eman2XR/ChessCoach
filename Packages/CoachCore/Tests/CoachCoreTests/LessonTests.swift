import Foundation
import Testing
@testable import CoachCore

@Suite("Lessons")
struct LessonTests {
    static let pgn = """
    [Event "Live Chess"]
    [Site "Chess.com"]
    [Date "2026.11.12"]
    [White "eman2xr"]
    [Black "Opponent123"]
    [Result "0-1"]
    [WhiteElo "812"]
    [BlackElo "845"]
    [TimeControl "600+5"]
    [ECOUrl "https://www.chess.com/openings/Italian-Game-Blackburne-Shilling-Gambit"]
    [UTCDate "2026.11.12"]
    [UTCTime "19:04:11"]
    [Link "https://www.chess.com/game/live/123456789"]

    1. e4 {[%clk 0:09:58.1]} 1... e5 {[%clk 0:10:01.2]} 2. Nf3 {[%clk 0:09:55]} 2... Nc6 {[%clk 0:09:59]}
    3. Bc4 {[%clk 0:09:50]} 3... Nd4 {[%clk 0:09:40]} 4. Nxe5 {[%clk 0:09:52]} (4. Nxd4 exd4) 4... Qg5 {[%clk 0:09:30]}
    5. Nxf7 {[%clk 0:09:54]} 5... Qxg2 {[%clk 0:09:20]} 6. Rf1 {[%clk 0:09:40]} 6... Qxe4+ {[%clk 0:09:10]}
    7. Be2 {[%clk 0:09:30]} 7... Nf3# {[%clk 0:09:05]} 0-1

    [Event "Live Chess"]
    [White "SomeoneElse"]
    [Black "Another"]
    [Result "1-0"]

    1. e4 e5 1-0
    """

    @Test func parsesChessComPGNWithClocksAndVariations() {
        let games = PGNParser.parse(Self.pgn)
        #expect(games.count == 2)
        #expect(games[0].sanMoves.count == 14)
        #expect(games[0].sanMoves[6] == "Nxe5")
        #expect(games[0].clocks[0] == 598.1)
        #expect(games[0].headers["White"] == "eman2xr")
    }

    @Test func buildsARecordFromTheStudentsSide() throws {
        let games = PGNParser.parse(Self.pgn)
        let record = try #require(GameRecord.fromPGN(games[0], username: "Eman2XR"))
        #expect(record.playerSide == .white)
        #expect(record.result == .loss)
        #expect(record.opponentName == "Opponent123")
        #expect(record.playerRating == 812)
        #expect(record.moves.count == 14)
        #expect(record.moves[6].uci == "f3e5")
        #expect(record.openingName == "Italian Game Blackburne Shilling Gambit")
        let firstThink = try #require(record.moves[0].thinkSeconds)
        #expect(abs(firstThink - 6.9) < 0.01)
        #expect(GameRecord.fromPGN(games[1], username: "eman2xr") == nil)
    }

    @Test func gentlerOpponentStaysAmongTheEngineLines() {
        let analysis = EngineAnalysis(fen: Snapshot.startingFEN, lines: [
            EngineLine(rank: 1, depth: 10, score: .centipawns(40), moves: ["e2e4"]),
            EngineLine(rank: 2, depth: 10, score: .centipawns(20), moves: ["d2d4"]),
            EngineLine(rank: 3, depth: 10, score: .centipawns(-150), moves: ["g2g4"]),
        ])
        // A fixed seed, so the counts below don't depend on luck.
        var random = SplitMix(state: 42)
        var picks: [String: Int] = [:]
        for _ in 0..<400 {
            let move = OpponentPicker.choose(from: analysis, rating: 600, using: &random) ?? ""
            picks[move, default: 0] += 1
        }
        #expect(Set(picks.keys).isSubset(of: ["e2e4", "d2d4", "g2g4"]))
        #expect((picks["e2e4"] ?? 0) > (picks["g2g4"] ?? 0))
        #expect(OpponentPicker.choose(from: analysis, rating: 1500, using: &random) == "e2e4")
        #expect(OpponentPicker.adjustedRating(800, after: .win, accuracy: 85) == 900)
        #expect(OpponentPicker.adjustedRating(420, after: .loss, accuracy: 40) == 400)
    }

    @Test func gentlerOpponentKeepsItsPiecesWhenAlreadyLosing() {
        // Already lost, so winning chances are near zero in every line, but the third line also hangs the queen.
        let analysis = EngineAnalysis(fen: Snapshot.startingFEN, lines: [
            EngineLine(rank: 1, depth: 10, score: .centipawns(-880), moves: ["a"]),
            EngineLine(rank: 2, depth: 10, score: .centipawns(-940), moves: ["b"]),
            EngineLine(rank: 3, depth: 10, score: .centipawns(-1340), moves: ["queen"]),
        ])
        var random = SplitMix(state: 7)
        let picks = (0..<1000).map { _ in OpponentPicker.choose(from: analysis, rating: 1015, using: &random) }
        // Weighed by winning chances, as before, the queen went about 290 times in 1000.
        #expect(picks.filter { $0 == "queen" }.count < 80)
    }

    @Test func lessonsComeFromTheStudentsMistakes() throws {
        var record = try #require(GameRecord.fromPGN(PGNParser.parse(Self.pgn)[0], username: "eman2xr"))
        for index in record.moves.indices where record.moves[index].side == .white {
            record.moves[index].quality = .good
            record.moves[index].loss = 1
        }
        record.moves[8].quality = .blunder
        record.moves[8].loss = 45
        record.moves[8].bestUCI = "e5f3"
        record.moves[8].bestSAN = "Nf3"
        record.moves[8].themes = ["allowed_tactic"]
        record.moves[8].thinkSeconds = 3
        record.isReviewed = true

        let lessons = LessonBuilder.lessons(from: [record], opponentRating: 800, notation: true)
        let drill = try #require(lessons.first { $0.kind == .drill })
        #expect(drill.fen == record.moves[8].fenBefore)
        #expect(drill.solutionUCIs == ["e5f3"])
        #expect(drill.intro.contains("move 5"))
        #expect(drill.intro.contains("3 seconds"))
        let repair = try #require(lessons.first { $0.kind == .openingRepair })
        #expect(repair.lineUCIs.count == 8)
        #expect(repair.title.contains("Italian Game"))
        let themed = try #require(lessons.first { $0.kind == .themedGame })
        #expect(themed.opponentRating == 700)
        #expect(themed.theme == "allowed_tactic")
    }
}

@Suite("Curriculum")
struct CurriculumTests {
    @Test func everyLessonIsALegalPositionWithLegalAnswers() throws {
        let lessons = try Curriculum.loadBundled()
        #expect(lessons.count >= 20)
        for lesson in lessons {
            let fen = try #require(lesson.fen)
            let snapshot = try #require(Snapshot(fen: fen), "\(lesson.id) has a bad FEN")
            #expect(!snapshot.isInCheck(snapshot.sideToMove.opponent), "\(lesson.id): the side not to move is in check")
            for answer in lesson.solutionUCIs {
                #expect(SANFormatter.san(for: answer, from: fen) != nil, "\(lesson.id): \(answer) is not legal")
            }
            #expect(Curriculum.categories.contains(lesson.category ?? ""))
        }
    }

    @Test func recommendsLessonsForTheRatingFirst() throws {
        let lessons = try Curriculum.loadBundled()
        let ordered = Curriculum.recommended(lessons, for: 1150)
        let first = try #require(ordered.first)
        #expect((first.minRating ?? 0) <= 1150 && 1150 <= (first.maxRating ?? 3000))
        #expect(ordered.count == lessons.count)
    }
}

/// A small seeded random number generator for repeatable tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@Suite("Revisit intros")
struct RevisitIntroTests {
    @Test func aSavedRevisitLessonNoLongerNamesTheTactic() {
        var lesson = Lesson(id: "revisit-1", kind: .drill, title: "Positions to revisit", summary: "",
                            intro: "These are positions you missed in earlier lessons, on forks. Let's see if they've stuck.",
                            playerSide: .white, theme: nil, category: "revisit")
        lesson.examples = [
            Lesson.Example(fen: "4k3/8/8/8/8/8/8/4K2R w K - 0 1", solutionUCIs: ["h1h8"], solutionSAN: "Rh8+",
                           explanation: "", mateIn: nil, intro: "From the knight fork. Find the best move."),
            Lesson.Example(fen: "4k3/8/8/8/8/8/8/4K2R w K - 0 1", solutionUCIs: ["h1h8"], solutionSAN: "Rh8+",
                           explanation: "", mateIn: nil, intro: "From the knight fork. Find the best move."),
        ]
        let resumed = lesson.example(1).withoutNamedSources()
        #expect(resumed.exampleIndex == 1)
        #expect(!resumed.intro.contains("fork"))
        #expect(!resumed.example(0).intro.contains("fork"))
    }
}

@Suite("Habit tips")
struct HabitTipTests {
    @Test func everyWordingReadsWellInTheCoachsVoice() {
        for theme in ["hanging_piece", "allowed_tactic", "allowed_mate", "missed_threat", "missed_tactic", "undeveloped_pieces", "endgame_technique", nil] {
            for tip in LessonBuilder.habitVariants(for: theme) {
                let spoken = PerspectiveRewriter.firstPerson(tip, coach: .black)
                #expect(!spoken.contains(" me can") && !spoken.contains(" me gets") && !spoken.contains("I plays"), "\(spoken)")
                if let theme { #expect(LessonBuilder.theme(ofHabit: tip) != nil, "\(theme): \(tip)") }
            }
        }
    }
}
