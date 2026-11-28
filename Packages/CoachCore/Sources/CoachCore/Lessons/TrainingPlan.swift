import Foundation

/// How long a game lasts, from its time control. Mistakes mean different things at different speeds: in bullet
/// most come from moving on instinct, in rapid from not looking.
public enum TimeClass: String, Codable, Sendable, CaseIterable {
    case bullet
    case blitz
    case rapid
    case classical
    case daily
    /// Games played in this app, which have no clock.
    case untimed

    /// Reads chess.com time controls such as "60", "180+2", "600" or "1/86400".
    public init(timeControl: String?) {
        guard let timeControl, !timeControl.isEmpty, timeControl != "-" else {
            self = .untimed
            return
        }
        if timeControl.contains("/") {
            self = .daily
            return
        }
        let parts = timeControl.split(separator: "+").compactMap { Double($0) }
        let estimate = (parts.first ?? 0) + 40 * (parts.count > 1 ? parts[1] : 0)
        self = switch estimate {
        case ..<180: .bullet
        case ..<600: .blitz
        case ..<3600: .rapid
        default: .classical
        }
    }

    public var title: String {
        switch self {
        case .bullet: "bullet"
        case .blitz: "blitz"
        case .rapid: "rapid"
        case .classical: "classical"
        case .daily: "daily"
        case .untimed: "games here"
        }
    }

    /// A move played faster than this counts as played on instinct.
    var fastMoveSeconds: Double? {
        switch self {
        case .bullet: 1.5
        case .blitz: 4
        case .rapid: 10
        case .classical: 20
        case .daily, .untimed: nil
        }
    }

    /// The habit worth building at this speed.
    func habit(for theme: String) -> String {
        let defensive = ["allowed_tactic", "allowed_mate", "back_rank", "missed_threat", "hanging_piece"].contains(theme)
        switch self {
        case .bullet:
            return defensive
                ? "In bullet you can't calculate, but you can glance: before each move, look at what your opponent's last move attacks. Never premove when pieces can be taken."
                : "In bullet, look for checks and captures first; the simple shot is usually there."
        case .blitz:
            return defensive
                ? "In blitz, spend two seconds before every move on one question: what does my opponent's last move attack? Those two seconds save more games than any opening."
                : "In blitz, whenever the position changes suddenly, take a few seconds to look for checks, captures and threats before you move."
        case .rapid, .classical:
            return defensive
                ? "You have time in \(title): before each move, check every capture and check your opponent could answer with."
                : "You have time in \(title): when you see a good move, look for a better one, starting with checks and captures."
        case .daily, .untimed:
            return LessonBuilder.habit(for: theme)
        }
    }
}

/// A position from the Lichess puzzle database (CC0), grouped by the mistake theme it trains.
public struct Puzzle: Codable, Sendable, Hashable {
    public var id: String
    public var theme: String
    /// The position the student faces.
    public var fen: String
    /// The solution, starting with the student's move, with the opponent's replies in between.
    public var line: [String]
    public var rating: Int
    public var mateIn: Int?
    /// Lichess's own tags for the puzzle's idea, such as "fork" or "backRankMate".
    public var lichessThemes: [String]?

    /// Every bundled puzzle.
    public static func loadBundled() -> [Puzzle] {
        guard let url = CoachCoreBundle.bundle.url(forResource: "puzzles", withExtension: "json", subdirectory: "Knowledge")
                ?? CoachCoreBundle.bundle.url(forResource: "puzzles", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Puzzle].self, from: data)) ?? []
    }
}

/// One thing to work on, found in the student's games: what it is, how often it happens and at what speed, and a
/// practice lesson for it.
public struct FocusArea: Sendable, Hashable, Identifiable {
    public var id: String { lesson.id }
    public var theme: String
    public var timeClass: TimeClass
    public var title: String
    /// The numbers behind it, in a sentence.
    public var reason: String
    /// The habit to build at this speed.
    public var tip: String
    public var lesson: Lesson
    public var ownPositions: Int
    public var puzzles: Int
}

/// Turns the student's reviewed games into the few things most worth practicing, each with a lesson that mixes
/// positions from their own games with puzzles on the same idea.
public enum TrainingPlan {
    public static func focusAreas(from records: [GameRecord], puzzles: [Puzzle], rating: Int, limit: Int = 3) -> [FocusArea] {
        let reviewed = Array(records.filter(\.isReviewed).suffix(80))
        guard !reviewed.isEmpty else { return [] }
        let byClass = Dictionary(grouping: reviewed) { TimeClass(timeControl: $0.timeControl) }

        struct Candidate {
            let theme: String
            let timeClass: TimeClass
            let games: [GameRecord]
            let moves: [(record: GameRecord, move: MoveRecord)]
            let score: Double
        }
        var candidates: [Candidate] = []
        for (timeClass, games) in byClass where games.count >= 2 {
            var byTheme: [String: [(GameRecord, MoveRecord)]] = [:]
            for game in games {
                for move in game.playerMoves where move.quality?.isError == true && (move.quality?.severity ?? 0) >= 3 {
                    for theme in Set(move.themes) { byTheme[theme, default: []].append((game, move)) }
                }
            }
            for (theme, moves) in byTheme where moves.count >= 2 {
                // How often it happens per game, weighted toward the speed the student plays most.
                let score = Double(moves.count) / Double(games.count) * Double(games.count).squareRoot()
                candidates.append(Candidate(theme: theme, timeClass: timeClass, games: games, moves: moves, score: score))
            }
        }
        candidates.sort { $0.score > $1.score }

        var areas: [FocusArea] = []
        var usedThemes = Set<String>()
        var usedPuzzles = Set<String>()
        var usedPositions = Set<String>()
        for candidate in candidates where areas.count < limit && usedThemes.insert(candidate.theme).inserted {
            let timeClass = candidate.timeClass
            let fast = timeClass.fastMoveSeconds.map { limit in candidate.moves.filter { ($0.move.thinkSeconds ?? 99) < limit }.count }
            var reason = "In your last \(candidate.games.count) \(timeClass.title)\(timeClass == .untimed ? "" : " games") you \(action(for: candidate.theme)) \(times(candidate.moves.count))"
            if let fast, let seconds = timeClass.fastMoveSeconds, fast * 2 >= candidate.moves.count, fast > 0 {
                reason += ", \(fast) of them on moves played in under \(seconds < 2 ? "two" : "\(Int(seconds))") seconds"
            }
            reason += "."
            let tip = timeClass.habit(for: candidate.theme)

            // A position belongs to the set whose idea it shows best: its main theme first, then any theme it has.
            let unused = candidate.moves.filter { !usedPositions.contains($0.move.fenBefore) }
            let primary = unused.filter { $0.move.themes.first == candidate.theme }
            let own = ownExamples(primary.count >= 2 ? primary : unused, timeClass: timeClass, theme: candidate.theme)
            usedPositions.formUnion(own.map(\.fen))
            let playerRating = candidate.games.compactMap(\.playerRating).last ?? rating
            let chosen = pick(puzzles, theme: candidate.theme, rating: playerRating, count: max(3, 6 - own.count), excluding: usedPuzzles)
            usedPuzzles.formUnion(chosen.map(\.id))
            let puzzleExamples = chosen.compactMap(example(from:))
            var examples = own + puzzleExamples
            // The habit for this speed closes the lesson, once the student has practiced it.
            if !examples.isEmpty { examples[examples.count - 1].explanation += " \(tip)" }
            guard let first = examples.first, let side = Snapshot(fen: first.fen)?.sideToMove else { continue }

            let title = "\(LessonBuilder.themeTitle(candidate.theme)) in \(timeClass == .untimed ? "your games here" : timeClass.title)"
            var lesson = Lesson(
                id: "focus-\(candidate.theme)-\(timeClass.rawValue)",
                kind: .drill,
                title: title,
                summary: "Find the best move.",
                intro: "\(reason) Let's practice it\(own.isEmpty ? " with puzzles on the same idea" : ": first positions from your own games, then puzzles on the same idea").",
                playerSide: side,
                theme: candidate.theme,
                category: "focus"
            )
            lesson.examples = examples
            areas.append(FocusArea(theme: candidate.theme, timeClass: timeClass, title: title, reason: reason, tip: tip,
                                   lesson: lesson.example(0), ownPositions: own.count, puzzles: puzzleExamples.count))
        }
        return areas
    }

    /// Positions from the student's own games where this mistake happened, the costliest first.
    static func ownExamples(_ moves: [(record: GameRecord, move: MoveRecord)], timeClass: TimeClass, theme: String) -> [Lesson.Example] {
        var seen = Set<String>()
        return moves
            .filter { $0.move.bestUCI != nil }
            .sorted { ($0.move.loss ?? 0) > ($1.move.loss ?? 0) }
            .filter { seen.insert($0.move.fenBefore).inserted }
            .prefix(3)
            .map { record, move in
                let moveNumber = (move.ply + 1) / 2
                var intro = "From your \(timeClass == .untimed ? "" : "\(timeClass.title) ")game against \(record.opponentName), move \(moveNumber). You played \(SpokenNotation.speak(san: move.san)) here"
                if let seconds = move.thinkSeconds { intro += Int(seconds.rounded()) == 1 ? " after one second" : " after \(Int(seconds.rounded())) seconds" }
                intro += ". Find a better move."
                let best = move.bestSAN.map { capitalized(SpokenNotation.speak(san: $0)) } ?? "The engine's move"
                return Lesson.Example(
                    fen: move.fenBefore,
                    solutionUCIs: move.goodUCIs.isEmpty ? [move.bestUCI].compactMap { $0 } : move.goodUCIs,
                    solutionSAN: move.bestSAN,
                    explanation: "\(best) was the move. \(LessonBuilder.habit(for: theme))",
                    mateIn: nil,
                    intro: intro,
                    playedSAN: move.san
                )
            }
    }

    /// Puzzles on a theme around the student's rating, a little below to a little above, easiest first.
    static func pick(_ puzzles: [Puzzle], theme: String, rating: Int, count: Int, excluding: Set<String>) -> [Puzzle] {
        let pool = puzzles.filter { $0.theme == theme && !excluding.contains($0.id) }
        let near = pool.filter { abs($0.rating - (rating - 50)) <= 250 }
        let source = near.count >= count ? near : pool.sorted { abs($0.rating - rating) < abs($1.rating - rating) }
        return Array(source.prefix(count * 3)).enumerated().filter { $0.offset % 3 == 0 }.map(\.element).prefix(count).sorted { $0.rating < $1.rating }
    }

    static func example(from puzzle: Puzzle) -> Lesson.Example? {
        guard let first = puzzle.line.first, let san = SANFormatter.san(for: first, from: puzzle.fen) else { return nil }
        let words = capitalized(SpokenNotation.speak(san: san))
        let explanation = puzzle.mateIn.map { "\(words) is the start, and it's mate in \($0)." } ?? "\(words) was the move. \(LessonBuilder.habit(for: puzzle.theme))"
        return Lesson.Example(fen: puzzle.fen, solutionUCIs: [first], solutionSAN: san, explanation: explanation, mateIn: puzzle.mateIn)
    }

    static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    static func action(for theme: String) -> String {
        switch theme {
        case "hanging_piece": "left a piece unprotected"
        case "allowed_tactic": "walked into a tactic"
        case "allowed_mate": "allowed a checkmate attack"
        case "back_rank": "left your back row weak"
        case "missed_tactic": "missed a tactic"
        case "missed_mate": "missed a checkmate"
        case "missed_threat": "missed your opponent's threat"
        case "undeveloped_pieces": "left pieces undeveloped"
        case "early_queen": "brought your queen out too early"
        case "endgame_technique": "went wrong in the endgame"
        default: "made a big mistake"
        }
    }

    static func times(_ count: Int) -> String {
        count == 1 ? "once" : count == 2 ? "twice" : "\(count) times"
    }
}
