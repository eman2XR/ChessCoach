import Foundation

/// A lesson built from the student's own games.
public struct Lesson: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Find a better move in a position where the student went wrong.
        case drill
        /// Play an opening the student uses up to where they usually go wrong, then find the right move.
        case openingRepair
        /// A full game against a gentler opponent, with the coach focused on the student's weakest habit.
        case themedGame
    }

    public var id: String
    public var kind: Kind
    public var title: String
    /// One line for the lesson list.
    public var summary: String
    /// What the coach says when the lesson starts.
    public var intro: String
    public var playerSide: Side
    /// The mistake theme or strategy idea the lesson is about.
    public var theme: String?

    /// For drills: the position to solve.
    public var fen: String?
    /// For drills and opening repair: the move the student played in the game.
    public var playedSAN: String?
    /// For drills and opening repair: moves that count as a solution.
    public var solutionUCIs: [String] = []
    public var solutionSAN: String?
    /// What the coach says once the student finds the move.
    public var explanation: String?

    /// For opening repair: the moves from the start position, played before the student has to find the move.
    public var lineUCIs: [String] = []

    /// For themed games: the opponent's strength and the strategy idea the coach raises first.
    public var opponentRating: Int?
    public var focus: String?
    /// For practice games: the position the game starts from, when it isn't the start, and the mistake theme the
    /// opponent trains: it leaves chances to find, or sets the kind of trap the student tends to walk into.
    public var startFEN: String?
    public var trainerTheme: String?

    /// For checkmate puzzles: the number of moves to mate; the opponent's replies are played by the engine.
    public var mateIn: Int?
    /// For curriculum lessons: "checkmate", "tactics", "endgame" or "strategy", and the rating range it suits.
    public var category: String?
    public var minRating: Int?
    public var maxRating: Int?

    /// For curriculum lessons: several positions that teach the same idea, solved one after another. The lesson's
    /// own position fields hold the example being solved.
    public struct Example: Codable, Sendable, Hashable {
        public var walkthrough: Curriculum.Walkthrough?
        public var fen: String
        public var solutionUCIs: [String]
        public var solutionSAN: String?
        public var explanation: String
        public var mateIn: Int?
        /// What the coach says when this example starts; a short default is used when there is none.
        public var intro: String?
        /// For positions from the student's games: the move they played.
        public var playedSAN: String?

        public init(fen: String, solutionUCIs: [String], solutionSAN: String?, explanation: String, mateIn: Int?,
                    intro: String? = nil, playedSAN: String? = nil) {
            self.fen = fen
            self.solutionUCIs = solutionUCIs
            self.solutionSAN = solutionSAN
            self.explanation = explanation
            self.mateIn = mateIn
            self.intro = intro
            self.playedSAN = playedSAN
        }
    }

    // Optional in storage so lessons saved before examples existed still decode.
    var storedExamples: [Example]?
    var storedExampleIndex: Int?
    /// The lesson's own introduction, kept so each example can build on it.
    var storedLessonIntro: String?
    public var examples: [Example] {
        get { storedExamples ?? [] }
        set { storedExamples = newValue }
    }
    public var exampleIndex: Int {
        get { storedExampleIndex ?? 0 }
        set { storedExampleIndex = newValue }
    }

    public var exampleCount: Int { max(1, examples.count) }
    public var hasNextExample: Bool { exampleIndex + 1 < examples.count }

    /// The same lesson with only the examples at `indices`, set up on the first of them. The review's spoken
    /// count of moments is updated to match.
    public func keepingExamples(at indices: [Int]) -> Lesson {
        let kept = indices.filter { examples.indices.contains($0) }.map { examples[$0] }
        guard !kept.isEmpty, kept.count != examples.count else { return self }
        var lesson = self
        func recount(_ text: String) -> String {
            text.replacingOccurrences(of: "\(examples.count) moment\(examples.count == 1 ? "" : "s")",
                                      with: "\(kept.count) moment\(kept.count == 1 ? "" : "s")")
        }
        let base = recount(storedLessonIntro ?? intro)
        lesson.storedLessonIntro = base
        lesson.intro = base
        lesson.summary = recount(summary)
        lesson.examples = kept
        return lesson.example(0)
    }

    /// The same lesson set up on example `index`, introduced briefly since the idea has already been explained.
    public func example(_ index: Int) -> Lesson {
        guard examples.indices.contains(index) else { return self }
        var lesson = self
        let example = examples[index]
        let base = storedLessonIntro ?? intro
        lesson.storedLessonIntro = base
        lesson.intro = base
        lesson.playedSAN = example.playedSAN
        lesson.exampleIndex = index
        lesson.fen = example.fen
        lesson.solutionUCIs = example.solutionUCIs
        lesson.solutionSAN = example.solutionSAN
        lesson.explanation = "That's it. \(example.explanation)"
        lesson.mateIn = example.mateIn
        if let side = Snapshot(fen: example.fen)?.sideToMove { lesson.playerSide = side }
        if let own = example.intro {
            lesson.intro = index == 0 ? "\(base) \(own)" : "Example \(index + 1) of \(examples.count). \(own)"
        } else if index > 0 {
            let side = lesson.playerSide == .white ? "White" : "Black"
            let goal = example.mateIn.map { "Find checkmate in \($0 == 1 ? "one" : $0 == 2 ? "two" : "\($0)")." } ?? summary
            lesson.intro = "Example \(index + 1) of \(examples.count). You play \(side). \(goal)"
        }
        return lesson
    }
}

/// Builds lessons from the student's reviewed games: drills from their worst mistakes, a repair for the opening
/// where they most often go wrong, and a practice game about their most common mistake.
public enum LessonBuilder {
    public static func lessons(from records: [GameRecord], opponentRating: Int, notation: Bool, drillLimit: Int = 5) -> [Lesson] {
        let reviewed = records.filter(\.isReviewed)
        guard !reviewed.isEmpty else { return [] }
        let themes = themeCounts(reviewed)
        var lessons: [Lesson] = [themedGame(reviewed, themes: themes, opponentRating: opponentRating)]
        if let repair = openingRepair(reviewed, notation: notation) { lessons.append(repair) }
        lessons += drills(reviewed, themes: themes, limit: drillLimit, notation: notation)
        return lessons
    }

    /// How often each mistake theme came up in the student's moves, most common first.
    public static func themeCounts(_ records: [GameRecord]) -> [(theme: String, count: Int)] {
        let all = records.flatMap { $0.playerMoves.filter { $0.quality?.isError == true }.flatMap(\.themes) }
        return Dictionary(all.map { ($0, 1) }, uniquingKeysWith: +)
            .map { (theme: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.theme < $1.theme }
    }

    // MARK: Drills

    static func drills(_ records: [GameRecord], themes: [(theme: String, count: Int)], limit: Int, notation: Bool) -> [Lesson] {
        let rank = Dictionary(uniqueKeysWithValues: themes.enumerated().map { ($0.element.theme, $0.offset) })
        var candidates: [(record: GameRecord, move: MoveRecord)] = []
        for record in records {
            for move in record.playerMoves where (move.quality == .mistake || move.quality == .blunder) && move.bestUCI != nil {
                candidates.append((record, move))
            }
        }
        candidates.sort { first, second in
            let a = first.move.themes.compactMap { rank[$0] }.min() ?? Int.max
            let b = second.move.themes.compactMap { rank[$0] }.min() ?? Int.max
            return a != b ? a < b : (first.move.loss ?? 0) > (second.move.loss ?? 0)
        }
        var seen = Set<String>()
        var lessons: [Lesson] = []
        for (record, move) in candidates where lessons.count < limit && seen.insert(move.fenBefore).inserted {
            let theme = move.themes.first
            let moveNumber = (move.ply + 1) / 2
            var intro = "From \(record.description), move \(moveNumber). You played \(SpokenNotation.speak(san: move.san)) here, and \(consequence(of: theme, quality: move.quality))."
            if let seconds = move.thinkSeconds, seconds < 8 {
                intro += " You took \(Int(seconds.rounded())) seconds over it."
            }
            intro += " Take your time and find a better move."
            let best = move.bestSAN.map { SpokenNotation.speak(san: $0) } ?? "the engine's move"
            lessons.append(Lesson(
                id: "drill-\(record.id)-\(move.ply)",
                kind: .drill,
                title: theme.map(themeTitle) ?? "Find the better move",
                summary: "Move \(moveNumber) vs \(record.opponentName): you played \(move.san)",
                intro: intro,
                playerSide: record.playerSide,
                theme: theme,
                fen: move.fenBefore,
                playedSAN: move.san,
                solutionUCIs: move.goodUCIs.isEmpty ? [move.bestUCI].compactMap { $0 } : move.goodUCIs,
                solutionSAN: move.bestSAN,
                explanation: "That's it: \(best). \(habit(for: theme))"
            ))
        }
        return lessons
    }

    // MARK: Opening repair

    static func openingRepair(_ records: [GameRecord], notation: Bool) -> Lesson? {
        struct Slip {
            let record: GameRecord
            let move: MoveRecord
            let index: Int
        }
        var slips: [Slip] = []
        for record in records {
            guard let index = record.moves.firstIndex(where: {
                $0.side == record.playerSide && $0.ply <= 24 && ($0.quality?.severity ?? 0) >= 2 && $0.bestUCI != nil
            }) else { continue }
            slips.append(Slip(record: record, move: record.moves[index], index: index))
        }
        guard !slips.isEmpty else { return nil }
        let key = { (slip: Slip) in "\(slip.record.playerSide.rawValue) \(slip.record.moves.prefix(4).map(\.uci).joined(separator: " "))" }
        let groups = Dictionary(grouping: slips, by: key)
        guard let group = groups.values.max(by: { $0.count != $1.count ? $0.count < $1.count : $0[0].index > $1[0].index }),
              let slip = group.min(by: { $0.index < $1.index }) else { return nil }
        let name = slip.record.openingName ?? "this opening"
        let moveNumber = (slip.move.ply + 1) / 2
        let often = group.count > 1 ? "You've gone wrong in \(name) in \(group.count) games." : "In \(slip.record.description), \(name) went wrong early."
        let best = slip.move.bestSAN.map { SpokenNotation.speak(san: $0) } ?? "the right move"
        return Lesson(
            id: "opening-\(slip.record.id)",
            kind: .openingRepair,
            title: "Opening repair: \(name)",
            summary: "Your line up to move \(moveNumber), where you played \(slip.move.san)",
            intro: "\(often) Let's go straight to move \(moveNumber). Watch your opponent's move, then find something better than \(SpokenNotation.speak(san: slip.move.san)).",
            playerSide: slip.record.playerSide,
            theme: slip.move.themes.first,
            fen: slip.move.fenBefore,
            playedSAN: slip.move.san,
            solutionUCIs: slip.move.goodUCIs.isEmpty ? [slip.move.bestUCI].compactMap { $0 } : slip.move.goodUCIs,
            solutionSAN: slip.move.bestSAN,
            explanation: "Yes, \(best). Remember this position: next time you reach it, you'll know the move.",
            lineUCIs: slip.record.moves.prefix(slip.index).map(\.uci)
        )
    }

    // MARK: Themed game

    static func themedGame(_ records: [GameRecord], themes: [(theme: String, count: Int)], opponentRating: Int) -> Lesson {
        let theme = themes.first?.theme
        let side: Side = records.filter { $0.playerSide == .white }.count >= records.count / 2 ? .white : .black
        var intro = "This game is about one habit. \(habit(for: theme))"
        let quickErrors = records.flatMap(\.playerMoves).filter { ($0.quality?.severity ?? 0) >= 3 && ($0.thinkSeconds ?? 99) < 6 }
        let errors = records.flatMap(\.playerMoves).filter { ($0.quality?.severity ?? 0) >= 3 }
        if errors.count >= 3, quickErrors.count * 2 >= errors.count {
            intro += " Most of your big mistakes came on moves you played in a few seconds, so slow down whenever pieces can be taken."
        }
        intro += " I'll set your opponent a bit gentler and point out every time this comes up."
        return Lesson(
            id: "themed-\(theme ?? "general")",
            kind: .themedGame,
            title: "Practice game: \(theme.map(themeTitle) ?? "steady play")",
            summary: theme.map { "Your most common mistake: \(themeTitle($0).lowercased())" } ?? "A game with strategy tips",
            intro: intro,
            playerSide: side,
            theme: theme,
            opponentRating: max(400, opponentRating - 100),
            focus: focus(for: theme)
        )
    }

    // MARK: Words for themes

    /// A kind of mistake as a phrase that fits in a spoken sentence.
    public static func mistakeInWords(_ theme: String) -> String {
        switch theme {
        case "hanging_piece": "leaving a piece without protection"
        case "allowed_tactic": "missing what your opponent was setting up"
        case "allowed_mate", "back_rank": "leaving your king open to checkmate"
        case "missed_tactic": "missing a tactic you could have played"
        case "missed_mate": "missing a checkmate"
        case "missed_threat": "not answering a threat"
        case "undeveloped_pieces": "leaving pieces at home in the opening"
        case "early_queen": "bringing the queen out too early"
        case "endgame_technique": "letting a won endgame slip"
        default: themeTitle(theme).lowercased()
        }
    }

    public static func themeTitle(_ theme: String) -> String {
        switch theme {
        case "hanging_piece": "Loose pieces"
        case "allowed_tactic": "Spotting your opponent's tactics"
        case "allowed_mate", "back_rank": "King safety"
        case "missed_tactic": "Finding tactics"
        case "missed_mate": "Finding checkmate"
        case "missed_threat": "Answering threats"
        case "undeveloped_pieces": "Developing pieces"
        case "early_queen": "The queen in the opening"
        case "endgame_technique": "Endgame technique"
        default: "Better moves"
        }
    }

    static func consequence(of theme: String?, quality: MoveQuality?) -> String {
        switch theme {
        case "hanging_piece": "it left a piece without protection"
        case "allowed_tactic": "it let your opponent use a tactic"
        case "allowed_mate", "back_rank": "it let your opponent force checkmate"
        case "missed_tactic": "you missed a tactic"
        case "missed_mate": "you missed a checkmate"
        case "missed_threat": "it didn't answer your opponent's threat"
        case "undeveloped_pieces", "early_queen": "it left your development behind"
        default: quality == .blunder ? "it threw away a lot of your chances" : "it gave away part of your advantage"
        }
    }

    static func habit(for theme: String?) -> String {
        switch theme {
        case "hanging_piece": "Before you let go of a piece, check that it, and everything it was guarding, is protected."
        case "allowed_tactic", "allowed_mate", "back_rank", "missed_threat": "After every move your opponent makes, ask what it attacks before you choose your own."
        case "missed_tactic", "missed_mate": "On every move, look at checks, captures and attacks first."
        case "undeveloped_pieces", "early_queen": "In the opening, bring out knights and bishops and castle before going after anything."
        case "endgame_technique": "In the endgame, bring your king into play and push passed pawns."
        default: "Before each move, find your least active piece and ask how to improve it."
        }
    }

    /// The strategy idea the coach raises first in a themed game.
    static func focus(for theme: String?) -> String? {
        switch theme {
        case "endgame_technique": "king_activity"
        case "undeveloped_pieces", "early_queen": "connect_rooks"
        case nil: "worst_piece"
        default: nil
        }
    }
}

/// A gentler opponent below the engine's lowest rating: it picks among the engine's top lines, more loosely and
/// with more slips the lower the rating.
public enum OpponentPicker {
    /// The engine's own strength limit starts here; below it the picker takes over.
    public static let engineMinimumRating = 1320

    /// A move from `analysis`, which should hold several lines.
    public static func choose(from analysis: EngineAnalysis, rating: Int, using random: inout some RandomNumberGenerator) -> String? {
        let lines = analysis.lines.filter { !$0.moves.isEmpty }
        guard let best = lines.first?.moves.first else { return nil }
        guard rating < engineMinimumRating, lines.count > 1 else { return best }
        let skill = min(1, max(0, Double(rating - 400) / Double(engineMinimumRating - 400)))
        if Double.random(in: 0..<1, using: &random) < (1 - skill) * 0.12 {
            return lines.last?.moves.first
        }
        let temperature = 2 + (1 - skill) * 25
        let chances = lines.map { WinProbability.forSideToMove($0.score) }
        let top = chances.max() ?? 50
        let weights = chances.map { exp(($0 - top) / temperature) }
        var pick = Double.random(in: 0..<weights.reduce(0, +), using: &random)
        for (line, weight) in zip(lines, weights) {
            pick -= weight
            if pick <= 0 { return line.moves.first }
        }
        return best
    }

    /// The next game's opponent rating after a game: up after wins, down after losses, more when the student
    /// played much better or worse than usual.
    public static func adjustedRating(_ rating: Int, after result: GameRecord.Result, accuracy: Double?) -> Int {
        var change: Int
        switch result {
        case .win: change = 60
        case .draw: change = 20
        case .loss: change = -50
        case .unfinished: change = 0
        }
        if let accuracy {
            if result == .win, accuracy >= 80 { change += 40 }
            if result == .loss, accuracy < 55 { change -= 40 }
        }
        return min(2600, max(400, rating + change))
    }
}
