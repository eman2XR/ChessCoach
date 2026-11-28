import Foundation
import Testing
@testable import CoachCore

@Suite("Progress")
struct ProgressTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func game(_ id: String, daysAgo: Double, rating: Int?, result: GameRecord.Result = .win, timeControl: String = "180+2",
                     moves: [MoveRecord] = [], reviewed: Bool = false) -> GameRecord {
        GameRecord(id: id, source: .chessCom, date: now.addingTimeInterval(-daysAgo * 86_400), playerSide: .white, opponentName: "rival-\(id)",
                   opponentRating: 1200, playerRating: rating, result: result, timeControl: timeControl, openingName: nil,
                   moves: moves, isReviewed: reviewed)
    }

    static func points(_ values: [(Double, Int)]) -> [RatingPoint] {
        values.map { RatingPoint(date: now.addingTimeInterval(-$0.0 * 86_400), rating: $0.1) }
    }

    @Test func aRecentClimbPastAHundredIsAMilestone() {
        let history = Self.points([(20, 1150), (10, 1180), (5, 1210), (3, 1190), (1, 1205)])
        let milestone = ProgressReport.newMilestone(history, timeClass: .blitz, celebrated: [], now: Self.now)
        #expect(milestone == RatingMilestone(timeClass: .blitz, rating: 1200))
        #expect(milestone?.id == "blitz-1200")
        #expect(ProgressReport.newMilestone(history, timeClass: .blitz, celebrated: ["blitz-1200"], now: Self.now) == nil)
    }

    @Test func anOldCrossingOrAFallBackIsNotCelebrated() {
        let old = Self.points([(40, 1150), (30, 1230), (5, 1240), (1, 1250)])
        #expect(ProgressReport.newMilestone(old, timeClass: .blitz, celebrated: [], now: Self.now) == nil)
        let fellBack = Self.points([(10, 1180), (5, 1215), (1, 1170)])
        #expect(ProgressReport.newMilestone(fellBack, timeClass: .blitz, celebrated: [], now: Self.now) == nil)
    }

    @Test func aBigJumpCelebratesTheHighestHundred() {
        let history = Self.points([(6, 1180), (2, 1310)])
        #expect(ProgressReport.newMilestone(history, timeClass: .rapid, celebrated: [], now: Self.now)?.rating == 1300)
    }

    @Test func historyIsOneKindOfGameInOrder() {
        let records = [Self.game("b", daysAgo: 1, rating: 1200), Self.game("a", daysAgo: 3, rating: 1150),
                       Self.game("r", daysAgo: 2, rating: 1400, timeControl: "900+10")]
        #expect(ProgressReport.ratingHistory(records, timeClass: .blitz).map(\.rating) == [1150, 1200])
        #expect(ProgressReport.mainTimeClass(records) == .blitz)
    }

    @Test func theWeekCountsGamesResultsAndRating() throws {
        let records = [
            Self.game("old", daysAgo: 9, rating: 1100),
            Self.game("1", daysAgo: 6, rating: 1120, result: .win),
            Self.game("2", daysAgo: 4, rating: 1128, result: .loss),
            Self.game("3", daysAgo: 2, rating: 1121, result: .draw),
            Self.game("4", daysAgo: 1, rating: 1140, result: .win),
        ]
        let recap = try #require(ProgressReport.weeklyRecap(records, now: Self.now))
        #expect(recap.games == 4)
        #expect(recap.wins == 2 && recap.losses == 1 && recap.draws == 1)
        #expect(recap.timeClass == .blitz)
        #expect(recap.ratingChange == 20)
        #expect(ProgressReport.weeklyRecap([Self.game("old", daysAgo: 9, rating: 1100)], now: Self.now) == nil)
    }

    @Test func theWeeksBestMoveIsAPatternFromItsGames() throws {
        let fen = "6rk/6pp/8/6N1/8/8/8/4K3 w - - 0 1"
        var move = MoveRecord(ply: 1, side: .white, san: "Nf7#", uci: "g5f7", fenBefore: fen)
        move.quality = .best
        let records = [Self.game("mate", daysAgo: 2, rating: 1150, moves: [move], reviewed: true)]
        let recap = try #require(ProgressReport.weeklyRecap(records, now: Self.now))
        #expect(recap.bestMove?.san == "Nf7#")
        #expect(recap.bestMove?.pattern == .smotheredMate)
    }

    @Test func improvementComparesTheLatestGamesWithTheOnesBefore() throws {
        func mistakes(_ count: Int) -> [MoveRecord] {
            (0..<count).map { index in
                var move = MoveRecord(ply: index * 2 + 1, side: .white, san: "a3", uci: "a2a3", fenBefore: Snapshot.startingFEN)
                move.quality = .blunder
                move.themes = ["hanging_piece"]
                return move
            }
        }
        let earlier = (0..<20).map { Self.game("e\($0)", daysAgo: 60 - Double($0), rating: 1100, moves: mistakes(2), reviewed: true) }
        let recent = (0..<20).map { Self.game("r\($0)", daysAgo: 20 - Double($0), rating: 1150, moves: $0 < 10 ? mistakes(1) : [], reviewed: true) }
        let note = try #require(ProgressReport.improvement(earlier + recent))
        #expect(note.contains("leaving a piece without protection"))
        #expect(note.contains("2.0 a game"))
        #expect(note.contains("down to 0.5"))
        #expect(ProgressReport.improvement(Array(earlier.prefix(10))) == nil)
    }

    @Test func weeksStartOnMonday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // Thursday 26 November 2026.
        let thursday = Date(timeIntervalSince1970: 1_795_651_200)
        #expect(ProgressReport.weekID(thursday, calendar: calendar) == "2026-11-23")
    }
}

@Suite("Pattern book")
struct PatternBookTests {
    @Test func findsAForkASmotheredMateAndABackRankMate() {
        #expect(PatternBook.pattern(of: "d5e7", in: "2r3k1/8/8/3N4/8/8/8/4K3 w - - 0 1", mover: .white) == .fork)
        #expect(PatternBook.pattern(of: "g5f7", in: "6rk/6pp/8/6N1/8/8/8/4K3 w - - 0 1", mover: .white) == .smotheredMate)
        #expect(PatternBook.pattern(of: "a1a8", in: "6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1", mover: .white) == .backRankMate)
        #expect(PatternBook.pattern(of: "e1e2", in: "6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1", mover: .white) == nil)
    }

    @Test func onlyGoodMovesInReviewedGamesCount() {
        let fen = "2r3k1/8/8/3N4/8/8/8/4K3 w - - 0 1"
        var good = MoveRecord(ply: 1, side: .white, san: "Ne7+", uci: "d5e7", fenBefore: fen)
        good.quality = .best
        var bad = good
        bad.quality = .mistake
        let found = PatternBook.finds(in: [ProgressTests.game("g", daysAgo: 1, rating: 1100, moves: [good], reviewed: true)])
        #expect(found.map(\.kind) == [.fork])
        #expect(found.first?.opponent == "rival-g")
        #expect(PatternBook.finds(in: [ProgressTests.game("b", daysAgo: 1, rating: 1100, moves: [bad], reviewed: true)]).isEmpty)
        #expect(PatternBook.finds(in: [ProgressTests.game("u", daysAgo: 1, rating: 1100, moves: [good], reviewed: false)]).isEmpty)
    }
}

@Suite("Rivals and the tournament")
struct RivalsTests {
    static let fen = "4k3/8/8/8/8/8/8/R3K3 w - - 0 1"

    @Test func theAttackerLeansToChecksAndNoOnePlaysFarBelowTheirStrength() {
        let analysis = EngineAnalysis(fen: Self.fen, lines: [
            EngineLine(rank: 1, depth: 12, score: .centipawns(500), moves: ["e1e2"]),
            EngineLine(rank: 2, depth: 12, score: .centipawns(480), moves: ["a1a8"]),
            EngineLine(rank: 3, depth: 12, score: .centipawns(100), moves: ["a1a2"]),
        ])
        var random = SeededRandom(seed: 7)
        var checks = 0
        var far = 0
        for _ in 0..<400 {
            let move = Rivals.choose(style: .attacker, rating: 2000, analysis: analysis, using: &random)
            if move == "a1a8" { checks += 1 }
            if move == "a1a2" { far += 1 }
        }
        #expect(checks > 200)
        #expect(far == 0)
        #expect(Rivals.styleScore(.attacker, fen: Self.fen, uci: "a1a8") > Rivals.styleScore(.attacker, fen: Self.fen, uci: "e1e2"))
        #expect(Rivals.styleScore(.wall, fen: Self.fen, uci: "e1e2") > Rivals.styleScore(.wall, fen: Self.fen, uci: "a1a8"))
    }

    @Test func toleranceShrinksWithStrength() {
        #expect(Rivals.tolerance(rating: 600) > Rivals.tolerance(rating: 1200))
        #expect(Rivals.tolerance(rating: 1200) > Rivals.tolerance(rating: 2000))
        #expect(Rivals.tolerance(rating: 3000) >= 12)
    }

    @Test func everyoneMeetsOnceAndThePlayerSitsOutOneRound() {
        let tournament = Tournament.make(weekID: "2026-11-23", playerRating: 1130)
        #expect(tournament.games.count == 10)
        let pairs = Set(tournament.games.map { [$0.white, $0.black].sorted().joined(separator: "-") })
        #expect(pairs.count == 10)
        let mine = tournament.games.filter { $0.involves(Tournament.playerID) }
        #expect(mine.count == 4)
        #expect(Set(mine.map(\.round)).count == 4)
        for round in 1...Tournament.roundCount {
            #expect(tournament.games.filter { $0.round == round }.count == 2)
        }
        #expect(tournament.entrant("viktor")?.rating == 1250)
        #expect(tournament.entrant(Tournament.playerID)?.rating == 1150)
    }

    @Test func playingEveryRoundFinishesTheTournamentTheSameWayEachTime() throws {
        func play(_ score: Double) -> Tournament {
            var tournament = Tournament.make(weekID: "2026-11-23", playerRating: 1130)
            while let game = tournament.nextGame {
                let rival = game.white == Tournament.playerID ? game.black : game.white
                tournament.record(playerScore: score, against: rival)
            }
            return tournament
        }
        let winner = play(1)
        #expect(winner.isFinished)
        #expect(winner.standings().map(\.points).reduce(0, +) == 10)
        #expect(winner.playerPlace == 1)
        #expect(try #require(Trophy.forTournament(winner)).kind == .tournamentWin)
        #expect(play(1) == winner)
        let loser = play(0)
        #expect(loser.playerPlace == 5)
        #expect(Trophy.forTournament(loser) == nil)
    }

    @Test func theWeekEndingCountsUnplayedGamesAsLosses() {
        var tournament = Tournament.make(weekID: "2026-11-23", playerRating: 1130)
        tournament.finishWeek()
        #expect(tournament.isFinished)
        #expect(tournament.standings().first { $0.entrant.id == Tournament.playerID }?.points == 0)
    }
}

@Suite("Find it again")
struct FindAgainTests {
    @Test func aMoveFromAGameBecomesAPuzzleForTheSideThatPlayedIt() throws {
        let lesson = try #require(Lesson.findAgain(id: "x", title: "Your fork", intro: "Find it", fen: "2r3k1/8/8/3N4/8/8/8/4K3 w - - 0 1",
                                                   uci: "d5e7", san: "Ne7+", explanation: "A fork."))
        #expect(lesson.playerSide == .white)
        #expect(lesson.solutionUCIs == ["d5e7"])
        #expect(lesson.category == "revisit")
    }
}

@Suite("Tournament rounds")
struct TournamentRoundTests {
    @Test func thePlayerPlaysTheFirstFourRoundsAndRestsInTheLast() {
        let tournament = Tournament.make(weekID: "2026-11-23", playerRating: 1130)
        let rounds = tournament.games.filter { $0.involves(Tournament.playerID) }.map(\.round).sorted()
        #expect(rounds == [1, 2, 3, 4])
        #expect(tournament.nextGame?.round == 1)
    }
}

@Suite("Naming the rival")
struct RivalNamingTests {
    @Test func yourOpponentBecomesTheRivalsName() {
        #expect(PerspectiveRewriter.named("You have the black pieces, so your opponent moves first.", opponent: "Viktor")
            == "You have the black pieces, so Viktor moves first.")
        #expect(PerspectiveRewriter.named("Your opponent's knight attacks your queen.", opponent: "Margot") == "Margot's knight attacks your queen.")
    }
}
