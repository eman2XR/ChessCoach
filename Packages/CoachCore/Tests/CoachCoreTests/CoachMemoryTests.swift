import Foundation
import Testing
@testable import CoachCore

@Suite("Coach memory and planning")
struct CoachMemoryTests {
    /// A short reviewed game: White castles queenside, Black kingside, and White's 10th move is a blunder.
    static func game(id: String = "g1", result: GameRecord.Result = .loss, date: Date = .now, opponent: String = "rival") -> GameRecord {
        let fen = "r1bq1rk1/ppp1bpp1/2np1n1p/8/2B1P3/2N1Q3/PPPBNPPP/R3K2R w KQ - 0 9"
        var moves: [MoveRecord] = []
        let sans = ["e4", "d6", "d4", "Nf6", "O-O-O", "O-O", "a3", "c5", "f4", "b5", "Qd2", "b4"]
        for (index, san) in sans.enumerated() {
            let side: Side = index % 2 == 0 ? .white : .black
            let before = index == 0 ? "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" : fen
            var move = MoveRecord(ply: index + 1, side: side, san: san, uci: "e2e4", fenBefore: before, thinkSeconds: 3)
            if side == .white {
                move.quality = .good
                move.loss = 2
                move.phase = .opening
            }
            moves.append(move)
        }
        moves[10].quality = .blunder
        moves[10].loss = 40
        moves[10].bestUCI = "f2f4"
        moves[10].bestSAN = "f4"
        moves[10].goodUCIs = ["f2f4"]
        moves[10].themes = ["allowed_tactic"]
        moves[10].phase = .middlegame
        moves[10].thinkSeconds = 2
        return GameRecord(id: id, source: .chessCom, date: date, playerSide: .white, opponentName: opponent, opponentRating: 1150,
                          playerRating: 1140, result: result, timeControl: "300", openingName: "Pirc-Defense-Classical-Variation-4...Bg7",
                          moves: moves, isReviewed: true)
    }

    static func lesson(fen: String = "6k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 1") -> Lesson {
        var lesson = Lesson(id: "l1", kind: .drill, title: "Back rank", summary: "", intro: "", playerSide: .white, theme: "back_rank",
                            fen: fen, solutionUCIs: ["e1e8"], explanation: "Rook to e8 is mate.")
        lesson.examples = [Lesson.Example(fen: fen, solutionUCIs: ["e1e8"], solutionSAN: "Re8#", explanation: "Mate.", mateIn: 1)]
        return lesson.example(0)
    }

    @Test func missedPositionsComeBackOnAWideningSchedule() {
        var notebook = CoachNotebook()
        let start = Date(timeIntervalSince1970: 1_000_000)
        notebook.record(Self.lesson(), firstTry: false, revealed: false, at: start)
        #expect(notebook.revisits.count == 1)
        #expect(notebook.due(at: start).isEmpty)
        #expect(notebook.due(at: start.addingTimeInterval(86_401)).count == 1)
        notebook.record(Self.lesson(), firstTry: true, revealed: false, at: start.addingTimeInterval(86_401))
        #expect(notebook.revisits.first?.intervalDays == 3)
        for _ in 0..<4 { notebook.record(Self.lesson(), firstTry: true, revealed: false, at: start) }
        #expect(notebook.revisits.isEmpty)
    }

    @Test func solvedPositionsAreNotScheduled() {
        var notebook = CoachNotebook()
        notebook.record(Self.lesson(), firstTry: true, revealed: false)
        #expect(notebook.revisits.isEmpty)
        #expect(notebook.attempts.count == 1)
    }

    @Test func similarNotesAreMerged() {
        var notebook = CoachNotebook()
        notebook.remember("Wants to reach 1300 in blitz this year.", kind: .goal)
        notebook.remember("Wants to reach 1300 in blitz this year!", kind: .goal)
        notebook.remember("Finds rook endgames hard.", kind: .struggle)
        #expect(notebook.notes.count == 2)
    }

    @Test func openingFamiliesComeFromChessComNames() {
        #expect(Repertoire.family(of: "Pirc-Defense-Classical-Variation-4...Bg7") == "Pirc Defense")
        #expect(Repertoire.family(of: "Italian-Game-Two-Knights-Defense") == "Italian Game")
        #expect(Repertoire.family(of: "Queens-Pawn-Opening-Zukertort-Variation") == "Queens Pawn Opening")
    }

    @Test func repertoireCountsFirstMoves() {
        let records = (0..<4).map { Self.game(id: "g\($0)") }
        let repertoire = Repertoire.from(records)
        #expect(repertoire.whiteFirstMoves.first?.san == "e4")
        #expect(repertoire.whiteFirstMoves.first?.count == 4)
        #expect(repertoire.sentences.contains { $0.contains("pawn to e4") })
        #expect(repertoire.openings.first?.name == "Pirc Defense")
    }

    @Test func reviewSeesTheShapeOfTheGame() throws {
        let review = try #require(GameReview.lesson(for: Self.game()))
        #expect(review.id == "review-g1")
        #expect(review.category == "review")
        #expect(review.exampleCount == 1)
        #expect(review.intro.contains("move 6"), "\(review.intro)")
        // Short and spoken: three sentences at most before the first moment, the opponent named once.
        let overview = review.intro.components(separatedBy: " Move 6.").first ?? review.intro
        #expect(overview.split(separator: ".").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count <= 3, "\(overview)")
        #expect(review.intro.components(separatedBy: Self.game().opponentName).count == 2)
        #expect(review.playedSAN == "Qd2")
    }

    @Test func theTurningPointIsTheFirstBigMistakeNotTheMissedChance() throws {
        var record = Self.game()
        record.moves[4].quality = .mistake
        record.moves[4].loss = 20
        record.moves[4].bestUCI = "e1g1"
        record.moves[4].bestSAN = "O-O"
        record.moves[4].themes = ["allowed_tactic"]
        record.moves[10].themes = ["missed_tactic"]
        record.moves[10].loss = 60
        let review = try #require(GameReview.lesson(for: record))
        #expect(review.intro.contains("move 3,"))
        #expect(!review.intro.contains("move 6,"))
    }

    @Test func aFreshLossIsReviewedFirst() {
        let inputs = Recommender.Inputs(records: [Self.game()], notebook: CoachNotebook(), focus: [], daily: [], curriculum: [],
                                        completed: [], rating: 1140)
        let activities = Recommender.activities(inputs)
        #expect(activities.first?.lesson.id == "review-g1")
    }

    @Test func aStartedReviewIsNotOfferedAgain() {
        var notebook = CoachNotebook()
        var lesson = Self.lesson(fen: "r1bq1rk1/ppp1bpp1/2np1n1p/8/2B1P3/2N1Q3/PPPBNPPP/R3K2R w KQ - 0 9")
        lesson.id = "review-g1"
        notebook.record(lesson, firstTry: true, revealed: false)
        let inputs = Recommender.Inputs(records: [Self.game()], notebook: notebook, focus: [], daily: [], curriculum: [],
                                        completed: [], rating: 1140)
        #expect(Recommender.activities(inputs).first?.lesson.id != "review-g1")
    }

    @Test func aStartedCourseLessonWaitsForTheNextOne() {
        var pin = Self.lesson(fen: "r1bq1rk1/ppp1bpp1/2np1n1p/8/2B1P3/2N1Q3/PPPBNPPP/R3K2R w KQ - 0 9")
        pin.id = "curriculum-pin"
        var fork = pin
        fork.id = "curriculum-fork"
        var notebook = CoachNotebook()
        notebook.noteStarted(pin)
        let inputs = Recommender.Inputs(records: [], notebook: notebook, focus: [], daily: [], curriculum: [pin, fork],
                                        completed: [], rating: 1140)
        let ids = Recommender.activities(inputs).map(\.lesson.id)
        #expect(!ids.contains("curriculum-pin"))
        #expect(ids.contains("curriculum-fork"))
    }

    @Test func courseLessonsGetHarderPuzzlesOnTheSameIdea() throws {
        let course = try Curriculum.loadBundled()
        let pin = try #require(course.first { $0.id.contains("pin") && !$0.id.contains("smothered") })
        let puzzles = Puzzle.loadBundled()
        var used = Set<String>()
        let lesson = Curriculum.withPuzzles(pin, from: puzzles, rating: 1150, used: &used)
        #expect(lesson.examples.count > pin.examples.count)
        let added = lesson.examples.dropFirst(max(1, pin.examples.count))
        #expect(!added.isEmpty)
        for example in added {
            let puzzle = try #require(puzzles.first { $0.fen == example.fen })
            #expect(puzzle.lichessThemes?.contains("pin") == true)
            #expect(puzzle.rating >= 1100 && puzzle.rating <= 1600)
        }
        #expect(used.count == added.count)
    }

    @Test func aReviewedLossLeadsToAReplay() {
        var notebook = CoachNotebook()
        notebook.reviewedGameIDs = ["g1"]
        let inputs = Recommender.Inputs(records: [Self.game()], notebook: notebook, focus: [], daily: [], curriculum: [],
                                        completed: [], rating: 1140)
        let activities = Recommender.activities(inputs)
        #expect(activities.first?.kind == .game)
        #expect(activities.first?.lesson.startFEN != nil)
    }

    @Test func anOlderNotebookStillDecodes() throws {
        let old = #"{"notes":[{"id":"8C1D1F4E-3A43-4E19-9F57-2B1D7C1B5E10","date":0,"kind":"goal","text":"Wants to reach 1300."}],"attempts":[],"revisits":[],"reviewedGameIDs":["g1"]}"#
        let notebook = try JSONDecoder().decode(CoachNotebook.self, from: Data(old.utf8))
        #expect(notebook.notes.count == 1)
        #expect(notebook.reviewedGameIDs == ["g1"])
        #expect(notebook.tipsGiven.isEmpty)
    }

    @Test func recentTipsAreLeftOutForAFewDays() {
        var notebook = CoachNotebook()
        let now = Date(timeIntervalSince1970: 10_000_000)
        notebook.noteTip("strategy:connect_rooks", at: now.addingTimeInterval(-86_400))
        notebook.noteTip("strategy:open_file", at: now.addingTimeInterval(-5 * 86_400))
        #expect(notebook.recentTips(now: now) == ["strategy:connect_rooks"])
    }

    @Test func aGreatFindIsAlwaysPraised() {
        var memory = CoachMemory()
        memory.record(topic: "threat:e4", ply: 20, unprompted: true)
        var brief = CoachBrief(kind: .playerMove, situation: "The student found the only good move.")
        brief.topic = "praise:only_move"
        brief.isConcrete = true
        #expect(CoachPolicy(verbosity: .normal).decide(brief, memory: memory, ply: 21) == .speak)
        memory.record(topic: "praise:only_move", ply: 21, unprompted: true)
        #expect(CoachPolicy(verbosity: .normal).decide(brief, memory: memory, ply: 22) == .silent)
    }

    @Test func memorySummaryMentionsWhatTheStudentSaid() {
        var notebook = CoachNotebook()
        notebook.remember("Wants to stop losing on time.", kind: .goal)
        let summary = notebook.summary(records: [Self.game()], focus: [])
        #expect(summary.contains("Wants to stop losing on time"))
        #expect(summary.contains("blitz"))
    }
}

@Suite("Not offering what's been done")
struct NotRepeatingTests {
    @Test func aStartedReplayIsNotOfferedAgain() throws {
        var notebook = CoachNotebook()
        notebook.reviewedGameIDs = ["g1"]
        let inputs = Recommender.Inputs(records: [CoachMemoryTests.game()], notebook: notebook, focus: [], daily: [], curriculum: [],
                                        completed: [], rating: 1140)
        let replay = try #require(Recommender.activities(inputs).first { $0.kind == .game })
        notebook.noteStarted(replay.lesson, at: Date.now.addingTimeInterval(-2 * 86_400))
        let later = Recommender.Inputs(records: [CoachMemoryTests.game()], notebook: notebook, focus: [], daily: [], curriculum: [],
                                       completed: [], rating: 1140)
        #expect(!Recommender.activities(later).contains { $0.id == replay.id })
    }

    @Test func startingTwiceInADayIsNotedOnce() {
        var notebook = CoachNotebook()
        let lesson = CoachMemoryTests.lesson()
        notebook.noteStarted(lesson)
        notebook.noteStarted(lesson)
        #expect(notebook.attempts.count == 1)
    }
}
