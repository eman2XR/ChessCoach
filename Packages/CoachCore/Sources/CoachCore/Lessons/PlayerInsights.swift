import Foundation

/// What the student's reviewed games say about their play.
public struct PlayerInsights: Sendable, Hashable {
    public struct ThemeCount: Sendable, Hashable {
        public var theme: String
        public var title: String
        public var count: Int
    }

    public var gamesReviewed: Int
    public var averageAccuracy: Double?
    public var topThemes: [ThemeCount]
    /// Share of mistakes and blunders played in under six seconds, when timing is known.
    public var quickMistakeShare: Double?
    public var averageThinkSeconds: Double?
    /// Mistakes and blunders per game phase.
    public var errorsByPhase: [GamePhase: Int]

    public static func from(_ records: [GameRecord]) -> PlayerInsights {
        let reviewed = records.filter(\.isReviewed)
        let moves = reviewed.flatMap(\.playerMoves)
        let serious = moves.filter { ($0.quality?.severity ?? 0) >= 3 }
        let timedSerious = serious.filter { $0.thinkSeconds != nil }
        let times = moves.compactMap(\.thinkSeconds)
        let accuracies = reviewed.compactMap(\.accuracy)
        var phases: [GamePhase: Int] = [:]
        for move in serious {
            if let phase = move.phase { phases[phase, default: 0] += 1 }
        }
        return PlayerInsights(
            gamesReviewed: reviewed.count,
            averageAccuracy: accuracies.isEmpty ? nil : accuracies.reduce(0, +) / Double(accuracies.count),
            topThemes: LessonBuilder.themeCounts(reviewed).prefix(3).map {
                ThemeCount(theme: $0.theme, title: LessonBuilder.themeTitle($0.theme), count: $0.count)
            },
            quickMistakeShare: timedSerious.isEmpty ? nil
                : Double(timedSerious.filter { ($0.thinkSeconds ?? 99) < 6 }.count) / Double(timedSerious.count),
            averageThinkSeconds: times.isEmpty ? nil : times.reduce(0, +) / Double(times.count),
            errorsByPhase: phases
        )
    }

    /// The phase with the most mistakes and blunders.
    public var weakestPhase: GamePhase? {
        errorsByPhase.max { $0.value < $1.value }?.key
    }
}
