import Foundation

/// The built-in lessons every player at a level should know: checkmate patterns, tactics, endgames and strategy,
/// each a position to solve. Stored in Knowledge/curriculum.json and checked with the engine by CoachLab.
public enum Curriculum {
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
    }

    /// A lesson written for the student from their recent games and published to GitHub, in the curriculum's format
    /// with one entry per file.
    public static func dailyLesson(from data: Data) throws -> Lesson? {
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        return lesson(from: entry, idPrefix: "daily-")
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
                                    intro: entry.firstIntro, played: entry.played)]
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
                               explanation: $0.explanation, mateIn: $0.mateIn, intro: $0.intro, playedSAN: $0.played)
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
}
