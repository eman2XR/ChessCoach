import Foundation

/// The built-in lessons every player at a level should know: checkmate patterns, tactics, endgames and strategy,
/// each a position to solve. Stored in Knowledge/curriculum.json and checked with the engine by CoachLab.
public enum Curriculum {

    /// A separate tutorial track. Practice answers are alternatives, never an implicit replay.
    public struct Walkthrough: Codable, Hashable, Sendable {
        public var teach: String?
        public var recap: String?
        public var gameLine: [String]?
        public var gameNotes: [String]?
        public var show: [String]?
        public var showNotes: [String]?
        public var mistake: String?

        public func lines(answer: String) -> (game: [String], better: [String]) {
            let authored = show ?? []
            // Older multi-move drills sometimes store only the tail of their solution.
            return (gameLine ?? [], authored.first == answer ? authored : [answer])
        }
    }

    private struct Track: Decodable {
        var examples: [Walkthrough]?
    }

    struct Entry: Codable {
        var id: String
        var title: String
        var category: String
        var minRating: Int
        var maxRating: Int
        /// The idea, said before the position is shown.
        var concept: String
        var goal: String
        var fen: String
        var solution: [String]
        var mateIn: Int?
        var explanation: String
        /// More positions on the same idea, after the first.
        var examples: [ExampleEntry]?
        /// For the first position, when it comes from the student's games.
        var firstIntro: String?
        var played: String?
        /// The line the board plays while the first position's explanation is read.
        var show: [String]?
        /// Facts about the first position for answering the student's questions, each checked with the engine.
        var facts: [String]?
        /// For the first position: the tactic explained before it is solved, what went wrong in the student's game,
        /// and the game's moves from the position that show it.
        var teach: String?
        var mistake: String?
        var gameLine: [String]?
    }

    struct ExampleEntry: Codable {
        var fen: String
        var solution: [String]
        var mateIn: Int?
        var explanation: String
        /// What the coach says when this example starts, for example where it came from in the student's games.
        var intro: String?
        /// For positions from the student's games: the move they played.
        var played: String?
        /// The line the board plays while the explanation is read, when it isn't the engine's own continuation.
        var show: [String]?
        /// Facts about this position for answering the student's questions, each checked with the engine.
        var facts: [String]?
        /// The tactic explained before the position is solved.
        var teach: String?
        /// What went wrong in the student's game, said while the board plays `gameLine`: their move and what followed.
        var mistake: String?
        var gameLine: [String]?
    }

    /// A lesson written for the student from their recent games and published to GitHub, in the curriculum's format
    /// with one entry per file.
    public static func dailyLesson(from data: Data) throws -> Lesson? {
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        guard var result = lesson(from: entry, idPrefix: "daily-") else { return nil }
        // Decode optional annotations independently so a malformed track cannot break practice.
        let decoder = JSONDecoder()
        if let first = try? decoder.decode(Walkthrough.self, from: data),
           let track = try? decoder.decode(Track.self, from: data) {
            let chapters = [first] + (track.examples ?? [])
            var examples = result.examples
            if chapters.count == examples.count {
                for i in examples.indices { examples[i].walkthrough = chapters[i] }
                result.examples = examples
            }
        }
        return result
    }

    public static let categories = ["checkmate", "tactics", "endgame", "strategy"]

    public static func title(of category: String) -> String {
        switch category {
        case "checkmate": "Checkmate patterns"
        case "tactics": "Tactics"
        case "endgame": "Endgames"
        case "strategy": "Strategy"
        default: category.capitalized
        }
    }

    /// Every curriculum lesson, easiest first within each category.
    public static func loadBundled() throws -> [Lesson] {
        guard let url = CoachCoreBundle.bundle.url(forResource: "curriculum", withExtension: "json", subdirectory: "Knowledge")
                ?? CoachCoreBundle.bundle.url(forResource: "curriculum", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try lessons(from: Data(contentsOf: url))
    }

    public static func lessons(from data: Data) throws -> [Lesson] {
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        return entries.sorted { ($0.category, $0.minRating) < ($1.category, $1.minRating) }.compactMap { lesson(from: $0, idPrefix: "curriculum-") }
    }

    static func lesson(from entry: Entry, idPrefix: String) -> Lesson? {
            guard let snapshot = Snapshot(fen: entry.fen) else { return nil }
            let all = [ExampleEntry(fen: entry.fen, solution: entry.solution, mateIn: entry.mateIn, explanation: entry.explanation,
                                    intro: entry.firstIntro, played: entry.played, show: entry.show, facts: entry.facts,
                                    teach: entry.teach, mistake: entry.mistake, gameLine: entry.gameLine)]
                + (entry.examples ?? [])
            var lesson = Lesson(
                id: "\(idPrefix)\(entry.id)",
                kind: .drill,
                title: entry.title,
                summary: entry.goal,
                intro: "\(entry.concept) \(entry.goal)",
                playerSide: snapshot.sideToMove,
                theme: entry.category,
                fen: entry.fen,
                solutionUCIs: entry.solution,
                solutionSAN: entry.solution.first.flatMap { SANFormatter.san(for: $0, from: entry.fen) },
                explanation: "That's it. \(entry.explanation)",
                mateIn: entry.mateIn,
                category: entry.category,
                minRating: entry.minRating,
                maxRating: entry.maxRating
            )
            lesson.examples = all.filter { Snapshot(fen: $0.fen) != nil }.map {
                Lesson.Example(fen: $0.fen, solutionUCIs: $0.solution,
                               solutionSAN: $0.solution.first.flatMap { [fen = $0.fen] in SANFormatter.san(for: $0, from: fen) },
                               explanation: $0.explanation, mateIn: $0.mateIn, intro: $0.intro, playedSAN: $0.played,
                               shownUCIs: $0.show, facts: $0.facts, teach: $0.teach, mistake: $0.mistake,
                               gameLineUCIs: $0.gameLine)
            }
            return lesson.example(0)
    }

    /// Lessons that suit `rating`, the most challenging first, then easier ones for review, then harder ones.
    public static func recommended(_ lessons: [Lesson], for rating: Int) -> [Lesson] {
        let fits = lessons.filter { ($0.minRating ?? 0) <= rating && rating <= ($0.maxRating ?? 3000) }
            .sorted { ($0.minRating ?? 0) > ($1.minRating ?? 0) }
        let easier = lessons.filter { ($0.maxRating ?? 3000) < rating }
        let harder = lessons.filter { ($0.minRating ?? 0) > rating }
        return fits + easier + harder
    }

    /// The Lichess tags of puzzles that practice each course lesson's idea, and a sentence that says why the move
    /// works. Lessons that aren't here, such as endgame technique and strategy, keep their own positions only.
    static let puzzleMotifs: [String: (tags: [String], why: String)] = [
        "back-rank": (["backRankMate"], "the king is shut in behind its own pawns, so a check on the back row is mate."),
        "smothered": (["smotheredMate"], "the king is boxed in by its own pieces, and the knight checks it where nothing can block."),
        "anastasia": (["anastasiaMate"], "the knight takes away the king's escape squares while the rook or queen checks along the edge."),
        "arabian": (["arabianMate"], "the rook and knight work together in the corner, the knight guarding the rook."),
        "epaulette": (["epauletteMate"], "the king's own pieces on both sides take its escape squares."),
        "opera-game": (["operaMate"], "a sacrifice opens the king, and the rook and bishop finish it off."),
        "royal-fork": (["fork"], "one piece attacks two at once, and only one of them can be saved."),
        "queen-fork": (["fork"], "one piece attacks two at once, and only one of them can be saved."),
        "pawn-fork": (["fork"], "one piece attacks two at once, and only one of them can be saved."),
        "skewer": (["skewer"], "the more valuable piece in front has to move, and the one behind it falls."),
        "pin": (["pin"], "the pinned piece can't move without exposing something worth more behind it."),
        "discovered-check": (["discoveredCheck", "discoveredAttack"], "moving one piece uncovers an attack from the piece behind it, so two threats land at once."),
        "hanging-piece": (["hangingPiece"], "something was left without a defender, and it can simply be taken."),
        "remove-defender": (["capturingDefender", "deflection"], "taking or chasing away the defender leaves what it guarded open."),
    ]

    /// `lesson` with up to `count` real puzzles on the same idea after its own positions, rated a little above the
    /// student, so the idea is practiced in busy positions like those in their games. `used` holds puzzle ids already
    /// in other lessons, so the same puzzle isn't given twice.
    public static func withPuzzles(_ lesson: Lesson, from puzzles: [Puzzle], rating: Int, count: Int = 3,
                                   used: inout Set<String>) -> Lesson {
        guard let key = puzzleMotifs.keys.first(where: { lesson.id.contains($0) }), let motif = puzzleMotifs[key] else { return lesson }
        // A little harder than the student's level: the course positions alone are simple illustrations.
        let target = rating + 200
        let matching = puzzles
            .filter { puzzle in !used.contains(puzzle.id) && !(puzzle.lichessThemes ?? []).filter(motif.tags.contains).isEmpty }
            .filter { $0.rating >= rating - 50 && $0.rating <= rating + 450 }
            .sorted { abs($0.rating - target) < abs($1.rating - target) }
            .prefix(count)
        guard !matching.isEmpty else { return lesson }
        var result = lesson
        if result.examples.isEmpty, let fen = result.fen {
            result.examples = [Lesson.Example(fen: fen, solutionUCIs: result.solutionUCIs, solutionSAN: result.solutionSAN,
                                              explanation: result.explanation ?? "", mateIn: result.mateIn)]
        }
        for puzzle in matching {
            guard let first = puzzle.line.first else { continue }
            used.insert(puzzle.id)
            let side = Snapshot(fen: puzzle.fen)?.sideToMove == .black ? "Black" : "White"
            let goal = puzzle.mateIn.map { "Find checkmate in \($0 == 1 ? "one" : $0 == 2 ? "two" : "\($0)")." } ?? "Find the best move."
            result.examples.append(Lesson.Example(
                fen: puzzle.fen, solutionUCIs: [first], solutionSAN: nil,
                explanation: "It works because \(motif.why)",
                mateIn: puzzle.mateIn,
                intro: "Now one from a real game, harder than the last, rated about \((puzzle.rating + 25) / 50 * 50). You play \(side). \(goal)"))
        }
        return result
    }
}

// Optional annotations decode forgivingly: one with the wrong type is left out instead of breaking the whole lesson,
// so a malformed walkthrough or fact list never stops a lesson from being practiced.
extension Curriculum.Entry {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        category = try c.decode(String.self, forKey: .category)
        minRating = try c.decode(Int.self, forKey: .minRating)
        maxRating = try c.decode(Int.self, forKey: .maxRating)
        concept = try c.decode(String.self, forKey: .concept)
        goal = try c.decode(String.self, forKey: .goal)
        fen = try c.decode(String.self, forKey: .fen)
        solution = try c.decode([String].self, forKey: .solution)
        mateIn = try c.decodeIfPresent(Int.self, forKey: .mateIn)
        explanation = try c.decode(String.self, forKey: .explanation)
        examples = try c.decodeIfPresent([Curriculum.ExampleEntry].self, forKey: .examples)
        firstIntro = try? c.decodeIfPresent(String.self, forKey: .firstIntro)
        played = try? c.decodeIfPresent(String.self, forKey: .played)
        show = try? c.decodeIfPresent([String].self, forKey: .show)
        facts = try? c.decodeIfPresent([String].self, forKey: .facts)
        teach = try? c.decodeIfPresent(String.self, forKey: .teach)
        mistake = try? c.decodeIfPresent(String.self, forKey: .mistake)
        gameLine = try? c.decodeIfPresent([String].self, forKey: .gameLine)
    }
}

extension Curriculum.ExampleEntry {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fen = try c.decode(String.self, forKey: .fen)
        solution = try c.decode([String].self, forKey: .solution)
        mateIn = try c.decodeIfPresent(Int.self, forKey: .mateIn)
        explanation = try c.decode(String.self, forKey: .explanation)
        intro = try? c.decodeIfPresent(String.self, forKey: .intro)
        played = try? c.decodeIfPresent(String.self, forKey: .played)
        show = try? c.decodeIfPresent([String].self, forKey: .show)
        facts = try? c.decodeIfPresent([String].self, forKey: .facts)
        teach = try? c.decodeIfPresent(String.self, forKey: .teach)
        mistake = try? c.decodeIfPresent(String.self, forKey: .mistake)
        gameLine = try? c.decodeIfPresent([String].self, forKey: .gameLine)
    }
}
