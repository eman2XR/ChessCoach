import CoachCore
import Foundation

/// The tournament, rating milestones, the weekly recap, the pattern book and the trophies in the study.
extension AppModel {
    // MARK: Tournament

    var tournament: Tournament? { study.state.tournament }

    /// The week's tournament: a new one each week, and last week's finished, with any trophy it earned.
    func refreshTournament(now: Date = .now) {
        // The tournament is set around the player's level, so it waits until the welcome has found it.
        guard settings.onboarded else { return }
        let week = ProgressReport.weekID(now)
        // Before the player's first game in it, a tournament set at a very different level is set again.
        if let current = study.state.tournament, current.weekID == week,
           !current.games.contains(where: { $0.result != nil && $0.involves(Tournament.playerID) }),
           abs((current.entrant(Tournament.playerID)?.rating ?? 0) - Self.shownRating(playerRating)) >= 100 {
            study.update { $0.tournament = nil }
        }
        if let old = study.state.tournament, old.weekID != week {
            var finished = old
            finished.finishWeek()
            study.update { $0.tournament = finished }
            award(Trophy.forTournament(finished), news: "Last week's tournament is over: you finished \(Self.ordinal(finished.playerPlace)).")
        }
        if study.state.tournament?.weekID != week {
            study.update { $0.tournament = Tournament.make(weekID: week, playerRating: playerRating) }
            gameLog.append("Tournament: a new one for the week of \(week)")
        }
    }

    /// The rival for the player's next tournament game, if there is one.
    var nextRival: Rival? {
        guard let game = tournament?.nextGame else { return nil }
        return Rivals.rival(id: game.white == Tournament.playerID ? game.black : game.white)
    }

    /// Starts the player's next tournament game.
    func playTournamentRound() async {
        refreshTournament()
        guard let rival = nextRival else { return }
        pendingRival = rival
        await startNewGame()
    }

    /// A rival's strength: its rating in this week's tournament.
    func rivalRating(_ rival: Rival) -> Int {
        tournament?.entrant(rival.id)?.rating ?? Self.shownRating(playerRating + rival.ratingOffset)
    }

    /// What the coach says at the start of a tournament game.
    func rivalIntroduction(_ rival: Rival) -> String {
        let round = tournament?.nextGame?.round ?? 1
        return "This is round \(round) of the week's tournament, against \(rival.fullName), about \(rivalRating(rival)) Elo. \(rival.blurb)"
    }

    /// Puts a tournament game's result in the table, plays the round's other game, and returns what the coach says.
    func recordRivalResult(_ result: GameRecord.Result, against rival: Rival) -> [String] {
        let score: Double = switch result {
        case .win: 1
        case .draw: 0.5
        case .loss, .unfinished: 0
        }
        study.update { $0.tournament?.record(playerScore: score, against: rival.id) }
        gameLog.append("Tournament: \(result.rawValue) against \(rival.name)")
        guard let tournament else { return [] }
        let verb = switch result {
        case .win: "you beat \(rival.name)"
        case .draw: "you drew with \(rival.name)"
        case .loss, .unfinished: "\(rival.name) won this one"
        }
        var notes = ["In the tournament, \(verb)."]
        if tournament.isFinished {
            let place = tournament.playerPlace
            notes.append("That was your last round: you finished \(Self.ordinal(place)).")
            if let trophy = Trophy.forTournament(tournament) {
                notes += award(trophy, news: nil)
            }
        } else {
            let points = tournament.standings().first { $0.entrant.id == Tournament.playerID }?.points ?? 0
            notes.append("You're \(Self.ordinal(tournament.playerPlace)) with \(Self.points(points)).")
        }
        return notes
    }

    /// Keeps a trophy, puts it on the shelf, and says what it unlocked. Returns the coach's words about it.
    @discardableResult
    func award(_ trophy: Trophy?, news: String?) -> [String] {
        var said = news.map { [$0] } ?? []
        guard let trophy, !study.state.trophies.contains(where: { $0.id == trophy.id }) else {
            if !said.isEmpty { pendingNews += said }
            return said
        }
        let before = ChessSetStyle.allCases.filter(isUnlocked)
        study.update { $0.trophies.append(trophy) }
        boardScene.showTrophies(study.state.trophies)
        gameLog.append("Trophy: \(trophy.title), \(trophy.detail)")
        said.append(trophy.kind == .milestone ? "I've put a plaque for it on your shelf." : "Your trophy is on the shelf beside the board.")
        for style in ChessSetStyle.allCases.filter(isUnlocked) where !before.contains(style) {
            said.append("You've also unlocked the \(style.title.lowercased()) chess set: pick it in Settings, Board and sound.")
        }
        if news != nil { pendingNews += said }
        return said
    }

    static func ordinal(_ place: Int) -> String {
        switch place {
        case 1: "first"
        case 2: "second"
        case 3: "third"
        case 4: "fourth"
        default: "fifth"
        }
    }

    static func points(_ value: Double) -> String {
        let number = value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
        return value == 1 ? "1 point" : "\(number) points"
    }

    // MARK: Progress on chess.com

    /// The kind of chess.com game the player plays most.
    var mainTimeClass: TimeClass? { ProgressReport.mainTimeClass(library.records) }

    /// chess.com ratings over time, in the kind of game the player plays most.
    var ratingHistory: [RatingPoint] {
        guard let timeClass = study.state.goal?.timeClass ?? mainTimeClass else { return [] }
        return ProgressReport.ratingHistory(library.records, timeClass: timeClass)
    }

    /// The player's last seven days on chess.com.
    var weeklyRecap: WeeklyRecap? { ProgressReport.weeklyRecap(library.records) }

    /// The week in a few spoken sentences.
    func recapText(_ recap: WeeklyRecap) -> String {
        var parts = ["\(recap.games) game\(recap.games == 1 ? "" : "s") on chess.com this week: \(recap.wins) won, \(recap.losses) lost and \(recap.draws) drawn."]
        if let change = recap.ratingChange, let start = recap.startRating, let end = recap.endRating, let timeClass = recap.timeClass {
            parts.append(change == 0
                ? "Your \(timeClass.title) rating held at \(end)."
                : "Your \(timeClass.title) rating went \(change > 0 ? "up" : "down") from \(start) to \(end).")
        }
        if let best = recap.bestMove {
            let what = best.pattern.map { "a \($0.title.lowercased())" } ?? "a strong move"
            parts.append("Your best moment was \(what) against \(best.opponent).")
        }
        if let theme = recap.focusTheme {
            parts.append("The thing to work on: \(LessonBuilder.mistakeInWords(theme)).")
        }
        if let goal = goalProgressText { parts.append(goal) }
        return parts.joined(separator: " ")
    }

    /// The week's recap, said once a week at the start of a session when there were a few games.
    func weeklyRecapLine(now: Date = .now) -> String? {
        let week = ProgressReport.weekID(now)
        guard study.state.recapWeek != week, let recap = weeklyRecap, recap.games >= 3 else { return nil }
        study.update { $0.recapWeek = week }
        // A short version at the start of a session; the whole week is on the Today tab.
        var line = "This week on chess.com: \(recap.games) games, \(recap.wins) won"
        if let change = recap.ratingChange, change != 0, let timeClass = recap.timeClass {
            line += ", and your \(timeClass.title) rating is \(change > 0 ? "up" : "down") \(abs(change))"
        }
        line += "."
        if let best = recap.bestMove, let pattern = best.pattern {
            line += " Your best moment was a \(pattern.title.lowercased()) against \(best.opponent)."
        }
        return line
    }

    /// After new chess.com games: a milestone crossed or a pattern played for the first time becomes news for the
    /// next game.
    func collectProgressNews(now: Date = .now) {
        if let timeClass = mainTimeClass,
           let milestone = ProgressReport.newMilestone(ProgressReport.ratingHistory(library.records, timeClass: timeClass), timeClass: timeClass,
                                                       celebrated: study.state.celebratedMilestones, now: now) {
            study.update { $0.celebratedMilestones.insert(milestone.id) }
            var news = "You crossed \(milestone.rating) in \(timeClass.title) on chess.com. Well done."
            if let improvement = ProgressReport.improvement(library.records) { news += " " + improvement }
            award(Trophy.forMilestone(milestone, date: now), news: news)
        }
        let finds = patternFinds
        if study.state.announcedPatterns.isEmpty {
            // The first time, everything already in the book is simply there; only later finds are news.
            study.update { $0.announcedPatterns = Set(finds.map(\.id)) }
            return
        }
        let fresh = finds.filter { !study.state.announcedPatterns.contains($0.id) }
        guard !fresh.isEmpty else { return }
        study.update { $0.announcedPatterns.formUnion(fresh.map(\.id)) }
        // One mention per kind of pattern and opponent, newest first.
        var seen = Set<String>()
        let newest = fresh.filter { seen.insert("\($0.kind.rawValue)-\($0.opponent)").inserted }.prefix(2)
            .map { "a \($0.kind.title.lowercased()) against \($0.opponent)" }
        pendingNews.append("New in your pattern book: \(newest.joined(separator: " and ")).")
    }

    // MARK: Pattern book

    /// Every pattern the player has played in their games, newest first.
    var patternFinds: [PatternFind] { PatternBook.finds(in: library.records) }

    /// A puzzle from a pattern the player played: find the move again.
    func findAgainLesson(id: String, fen: String, uci: String, san: String, opponent: String, pattern: PatternKind?) -> Lesson? {
        let what = pattern.map { "a \($0.title.lowercased())" } ?? "a strong move"
        let mate = pattern == .checkmate || pattern == .backRankMate || pattern == .smotheredMate
        return Lesson.findAgain(id: "find-again-\(id)", title: pattern?.title ?? "Your best move",
                                intro: "From your game against \(opponent): you found \(what) here. Find it again.",
                                fen: fen, uci: uci, san: san,
                                explanation: "That's the move you played against \(opponent): \(SpokenNotation.speak(san: san)). \(pattern?.blurb ?? "")",
                                mateIn: mate ? 1 : nil)
    }

    // MARK: Season goal

    func setGoal(rating: Int, date: Date) {
        let timeClass = study.state.goal?.timeClass ?? mainTimeClass ?? .blitz
        study.update { $0.goal = StudyStore.Goal(rating: rating, date: date, timeClass: timeClass) }
    }

    func clearGoal() {
        study.update { $0.goal = nil }
    }

    /// How far the player is from their season goal.
    var goalProgressText: String? {
        guard let goal = study.state.goal else { return nil }
        let current = ProgressReport.ratingHistory(library.records, timeClass: goal.timeClass).last?.rating
        let when = goal.date.formatted(.dateTime.month(.wide).day())
        guard let current else { return "Your goal: \(goal.rating) in \(goal.timeClass.title) by \(when)." }
        if current >= goal.rating { return "You've reached your goal of \(goal.rating) in \(goal.timeClass.title). Time to set a new one." }
        return "You're \(goal.rating - current) points from your goal of \(goal.rating) in \(goal.timeClass.title) by \(when)."
    }

    // MARK: The study

    /// Whether a chess set can be chosen: the ebony set is won in a tournament, the gilded set at a rating milestone.
    func isUnlocked(_ style: ChessSetStyle) -> Bool {
        switch style {
        case .marble, .wood: true
        case .ebony: study.state.trophies.contains { $0.kind == .tournamentWin }
        case .gilded: study.state.trophies.contains { $0.kind == .milestone }
        }
    }
}
