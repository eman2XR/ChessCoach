import Foundation

/// A review of one finished game: an overview of how it went, not just the blunders (the shape of the game, the
/// turning point, the clock and the phase that went worst), then the key moments to replay as positions.
public enum GameReview {
    public static func lesson(for record: GameRecord, notation: Bool = true) -> Lesson? {
        let moments = keyMoments(record)
        guard let first = moments.first else { return nil }
        let timeClass = TimeClass(timeControl: record.timeControl)
        let opening = record.openingName.map(Repertoire.family(of:))
        let result: String = switch record.result {
        case .win: "won"
        case .loss: "lost"
        case .draw: "drew"
        case .unfinished: "played"
        }

        var lesson = Lesson(
            id: "review-\(record.id)",
            kind: .drill,
            title: "Review: your game against \(record.opponentName)",
            summary: [opening.map { "\($0)," } ?? nil, "you \(result)", record.accuracy.map { "with \(Int($0.rounded()))% accuracy" }]
                .compactMap { $0 }.joined(separator: " ") + ". \(moments.count) moment\(moments.count == 1 ? "" : "s") to go through.",
            intro: overview(of: record, moments: moments, timeClass: timeClass, opening: opening, result: result),
            playerSide: record.playerSide,
            theme: first.themes.first,
            category: "review"
        )
        lesson.examples = moments.map { move in
            var intro = "Move \((move.ply + 1) / 2). You played \(SpokenNotation.speak(san: move.san))"
            if let seconds = move.thinkSeconds { intro += Int(seconds.rounded()) == 1 ? " after one second" : " after \(Int(seconds.rounded())) seconds" }
            intro += ". Find a better move."
            let best = move.bestSAN.map { TrainingPlan.capitalized(SpokenNotation.speak(san: $0)) } ?? "The engine's move"
            return Lesson.Example(
                fen: move.fenBefore,
                solutionUCIs: move.goodUCIs.isEmpty ? [move.bestUCI].compactMap { $0 } : move.goodUCIs,
                solutionSAN: move.bestSAN,
                explanation: "\(best) was the move." + (move.themes.first.map { " " + LessonBuilder.habit(for: $0) } ?? ""),
                mateIn: nil,
                intro: intro,
                playedSAN: move.san
            )
        }
        return lesson.example(0)
    }

    /// The player's costliest moves, at most five, in the order they were played. A mistake with the same answer
    /// a few moves from a costlier one teaches the same thing again, so only the costlier one is kept.
    public static func keyMoments(_ record: GameRecord, limit: Int = 5) -> [MoveRecord] {
        let ranked = record.playerMoves
            .filter { ($0.quality?.severity ?? 0) >= MoveQuality.mistake.severity && $0.bestUCI != nil }
            .sorted { ($0.loss ?? 0) > ($1.loss ?? 0) }
        var kept: [MoveRecord] = []
        for move in ranked where !kept.contains(where: { $0.bestUCI == move.bestUCI && abs($0.ply - move.ply) <= 4 }) {
            kept.append(move)
            if kept.count == limit { break }
        }
        return kept.sorted { $0.ply < $1.ply }
    }

    /// The first big mistake that gave something away. Throwing away a won position later is a missed chance, told
    /// separately, so it isn't the turning point even when it cost the most.
    public static func turningPoint(_ record: GameRecord) -> MoveRecord? {
        let missedThemes: Set<String> = ["missed_tactic", "missed_mate"]
        let losing = keyMoments(record).filter { $0.themes.allSatisfy { !missedThemes.contains($0) } }
        return losing.first { ($0.loss ?? 0) >= 15 } ?? losing.max { ($0.loss ?? 0) < ($1.loss ?? 0) }
    }

    /// The story of the game in a few spoken sentences.
    static func overview(of record: GameRecord, moments: [MoveRecord], timeClass: TimeClass, opening: String?, result: String) -> String {
        var parts = ["Let's go through your \(timeClass == .untimed ? "" : timeClass.title + " ")game against \(record.opponentName)\(opening.map { ", a \($0)" } ?? "")."]

        let castles = record.moves.filter { $0.san.hasPrefix("O-O") }
        let mine = castles.first { $0.side == record.playerSide }?.san
        let theirs = castles.first { $0.side != record.playerSide }?.san
        if let mine, let theirs, (mine == "O-O-O") != (theirs == "O-O-O") {
            parts.append("The kings castled on opposite sides, which turns a game into a race: whoever opens lines against the other king first usually wins.")
        } else if mine == nil, record.moves.count > 40 {
            parts.append("Your king never castled, so it stayed in the middle while the position opened.")
        }

        if let turning = turningPoint(record) {
            var sentence = "The game turned on move \((turning.ply + 1) / 2), \(SpokenNotation.speak(san: turning.san))"
            if let seconds = turning.thinkSeconds, seconds >= 15 { sentence += ", which you thought about for \(Int(seconds.rounded())) seconds" }
            parts.append(sentence + ".")
        }

        let serious = record.playerMoves.filter { ($0.quality?.severity ?? 0) >= 3 }
        if let limit = timeClass.fastMoveSeconds {
            let fast = serious.filter { ($0.thinkSeconds ?? 99) < limit }.count
            if serious.count >= 3, fast * 2 >= serious.count {
                parts.append("\(fast) of your \(serious.count) big mistakes came on moves played in under \(Int(limit)) seconds.")
            }
        }
        let phases = Dictionary(grouping: serious.compactMap(\.phase), by: { $0 }).mapValues(\.count)
        if let worst = phases.max(by: { $0.value < $1.value }), worst.value >= 2, phases.count > 1 || serious.count >= 3 {
            parts.append("Most of the trouble came in the \(worst.key.rawValue).")
        }
        let missed = record.playerMoves.filter { $0.themes.contains("missed_tactic") || $0.themes.contains("missed_mate") }
        if let chance = missed.max(by: { ($0.loss ?? 0) < ($1.loss ?? 0) }), let best = chance.bestSAN {
            parts.append("You also had a chance on move \((chance.ply + 1) / 2): \(SpokenNotation.speak(san: best)).")
        }
        parts.append("\(moments.count) moment\(moments.count == 1 ? "" : "s"), in the order they happened.")
        return parts.joined(separator: " ")
    }
}

/// Games that put the student's weak spots into play, built as themed-game lessons.
public enum PracticeGame {
    /// Replays a lost game from just before its turning point, against an opponent at the student's level.
    public static func replay(_ record: GameRecord, rating: Int) -> Lesson? {
        guard let turning = GameReview.turningPoint(record) else { return nil }
        let moveNumber = (turning.ply + 1) / 2
        var lesson = Lesson(
            id: "replay-\(record.id)-\(turning.ply)",
            kind: .themedGame,
            title: "Replay from move \(moveNumber) against \(record.opponentName)",
            summary: "Take back \(turning.san) and play the game on from there.",
            intro: "Let's go back to move \(moveNumber) of your game against \(record.opponentName), just before \(SpokenNotation.speak(san: turning.san)). This time, look for the better plan, and we'll play it out from there.",
            playerSide: record.playerSide,
            theme: turning.themes.first,
            opponentRating: max(400, rating - 50),
            focus: LessonBuilder.focus(for: turning.themes.first)
        )
        lesson.startFEN = turning.fenBefore
        return lesson
    }

    /// A full game where the opponent trains one mistake theme.
    public static func trainer(theme: String, side: Side, rating: Int, timeClass: TimeClass? = nil) -> Lesson {
        let plan: String = switch theme {
        case "missed_tactic", "missed_mate", "hanging_piece":
            "Now and then I'll leave you a chance: a piece to win or a tactic to find. Before every move, look at checks and captures first."
        case "allowed_tactic", "missed_threat", "allowed_mate", "back_rank":
            "I'll keep setting the kind of trap you've been walking into. Before every move, ask what my last move attacks."
        case "endgame_technique":
            "Steer for an endgame and use your king; I'll point out the technique as we go."
        default:
            "I'll point it out every time it comes up."
        }
        var lesson = Lesson(
            id: "trainer-\(theme)",
            kind: .themedGame,
            title: "Practice game: \(LessonBuilder.themeTitle(theme).lowercased())",
            summary: "A game where I train \(LessonBuilder.themeTitle(theme).lowercased()).",
            intro: "Let's put \(LessonBuilder.themeTitle(theme).lowercased()) into a real game\(timeClass.map { $0 == .untimed ? "" : ", the thing costing you most in \($0.title)" } ?? ""). \(plan)",
            playerSide: side,
            theme: theme,
            opponentRating: max(400, rating - 100),
            focus: LessonBuilder.focus(for: theme)
        )
        lesson.trainerTheme = theme
        return lesson
    }

    /// Plays out an endgame from the student's own game where they went wrong.
    public static func endgame(from records: [GameRecord], rating: Int) -> Lesson? {
        let candidates = records.suffix(30).flatMap { record in
            record.playerMoves.filter { $0.phase == .endgame && ($0.quality?.severity ?? 0) >= 3 }.map { (record, $0) }
        }
        guard let (record, move) = candidates.max(by: { ($0.1.loss ?? 0) < ($1.1.loss ?? 0) }) else { return nil }
        var lesson = Lesson(
            id: "endgame-\(record.id)-\(move.ply)",
            kind: .themedGame,
            title: "Endgame practice from your game against \(record.opponentName)",
            summary: "Play out the endgame where \(move.san) went wrong.",
            intro: "Here's the endgame from your game against \(record.opponentName), move \((move.ply + 1) / 2). You played \(SpokenNotation.speak(san: move.san)) here. Let's play it out properly. Before each move, count the race: whose pawn queens first, and whose king gets there in time.",
            playerSide: record.playerSide,
            theme: "endgame_technique",
            opponentRating: max(400, rating - 50),
            focus: LessonBuilder.focus(for: "endgame_technique")
        )
        lesson.startFEN = move.fenBefore
        return lesson
    }

    /// Plays the opening that gives the student most trouble, following their opponent's moves up to where they
    /// went wrong, then on as a real game.
    public static func opening(_ repertoire: Repertoire, records: [GameRecord], rating: Int) -> Lesson? {
        guard let trouble = repertoire.troubleOpenings.first, let id = trouble.worstRecordID,
              let record = records.first(where: { $0.id == id }),
              let slip = record.playerMoves.first(where: { $0.ply <= 30 && ($0.quality?.severity ?? 0) >= 3 }) else { return nil }
        var lesson = Lesson(
            id: "opening-game-\(record.id)",
            kind: .themedGame,
            title: "Opening practice: the \(trouble.name)",
            summary: "The opening you go wrong in most, played out as a game.",
            intro: "The \(trouble.name) gives you trouble as \(trouble.side.rawValue). We'll follow your game against \(record.opponentName) up to move \((slip.ply + 1) / 2), where you played \(SpokenNotation.speak(san: slip.san)). From there, find the better move and we'll play it out.",
            playerSide: record.playerSide,
            theme: slip.themes.first,
            lineUCIs: record.moves.prefix(slip.ply - 1).map(\.uci),
            opponentRating: max(400, rating - 50),
            focus: LessonBuilder.focus(for: slip.themes.first)
        )
        lesson.trainerTheme = nil
        return lesson
    }
}
