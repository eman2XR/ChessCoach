import Foundation

/// A chess.com rating at one game.
public struct RatingPoint: Sendable, Hashable {
    public var date: Date
    public var rating: Int

    public init(date: Date, rating: Int) {
        self.date = date
        self.rating = rating
    }
}

/// A round hundred on the player's chess.com rating in one kind of game, such as 1200 in blitz.
public struct RatingMilestone: Sendable, Hashable {
    public var timeClass: TimeClass
    public var rating: Int

    public init(timeClass: TimeClass, rating: Int) {
        self.timeClass = timeClass
        self.rating = rating
    }

    /// Stable, so a milestone is celebrated once.
    public var id: String { "\(timeClass.rawValue)-\(rating)" }
}

/// The player's week on chess.com: how many games, how they went, the rating change, the best move and what to
/// work on.
public struct WeeklyRecap: Sendable, Hashable {
    /// A move worth finding again, from one of the week's games.
    public struct BestMove: Sendable, Hashable {
        public var gameID: String
        public var opponent: String
        public var date: Date
        public var fenBefore: String
        public var uci: String
        public var san: String
        public var pattern: PatternKind?
    }

    public var games: Int
    public var wins: Int
    public var losses: Int
    public var draws: Int
    public var timeClass: TimeClass?
    public var startRating: Int?
    public var endRating: Int?
    public var bestMove: BestMove?
    /// The mistake theme that came up most this week.
    public var focusTheme: String?

    public var ratingChange: Int? {
        guard let startRating, let endRating else { return nil }
        return endRating - startRating
    }
}

/// How the player is doing on chess.com over time: rating history, milestones crossed, what improved, and the week.
public enum ProgressReport {
    /// chess.com ratings for one kind of game, oldest first.
    public static func ratingHistory(_ records: [GameRecord], timeClass: TimeClass) -> [RatingPoint] {
        records
            .filter { $0.source == .chessCom && TimeClass(timeControl: $0.timeControl) == timeClass }
            .compactMap { record in record.playerRating.map { RatingPoint(date: record.date, rating: $0) } }
            .sorted { $0.date < $1.date }
    }

    /// The kind of game the player plays most on chess.com, counting the most recent games.
    public static func mainTimeClass(_ records: [GameRecord], recent: Int = 40) -> TimeClass? {
        let games = records.filter { $0.source == .chessCom }.sorted { $0.date < $1.date }.suffix(recent)
        let counts = Dictionary(grouping: games) { TimeClass(timeControl: $0.timeControl) }.mapValues(\.count)
        return counts.filter { $0.key != .untimed }.max { $0.value < $1.value }?.key
    }

    /// The highest round hundred the player climbed past within `window` and is still at or above, unless it was
    /// already celebrated. Crossing back and forth over the same mark is celebrated once.
    public static func newMilestone(_ history: [RatingPoint], timeClass: TimeClass, celebrated: Set<String>, now: Date = .now,
                                    window: TimeInterval = 14 * 86_400) -> RatingMilestone? {
        guard let latest = history.last, history.count >= 2 else { return nil }
        var crossed: Set<Int> = []
        for (previous, point) in zip(history, history.dropFirst()) where now.timeIntervalSince(point.date) <= window {
            guard point.rating > previous.rating else { continue }
            let low = previous.rating / 100 + 1
            let high = point.rating / 100
            if low <= high { crossed.formUnion((low...high).map { $0 * 100 }) }
        }
        return crossed
            .filter { $0 <= latest.rating }
            .map { RatingMilestone(timeClass: timeClass, rating: $0) }
            .filter { !celebrated.contains($0.id) }
            .max { $0.rating < $1.rating }
    }

    /// What got better, comparing the latest reviewed games with the ones before: the mistake that used to come up
    /// most, and how often it comes up now. Nil when there aren't enough games or nothing improved.
    public static func improvement(_ records: [GameRecord], window: Int = 20) -> String? {
        let reviewed = records.filter(\.isReviewed).sorted { $0.date < $1.date }
        guard reviewed.count >= window + 8 else { return nil }
        let recent = Array(reviewed.suffix(window))
        let earlier = Array(reviewed.dropLast(window).suffix(window))
        func rates(_ games: [GameRecord]) -> [String: Double] {
            var counts: [String: Int] = [:]
            for game in games {
                for move in game.playerMoves where (move.quality?.severity ?? 0) >= 3 {
                    for theme in move.themes { counts[theme, default: 0] += 1 }
                }
            }
            return counts.mapValues { Double($0) / Double(games.count) }
        }
        let before = rates(earlier)
        let now = rates(recent)
        guard let (theme, then) = before.max(by: { $0.value < $1.value }), then > 0 else { return nil }
        let current = now[theme] ?? 0
        guard current <= then * 0.8 else { return nil }
        let phrase = LessonBuilder.mistakeInWords(theme)
        return "A while ago your most common mistake was \(phrase), \(format(then)) a game; in your last \(window) games it's down to \(format(current))."
    }

    private static func format(_ value: Double) -> String {
        value == 0 ? "none" : String(format: "%.1f", value)
    }

    /// The player's last `days` days on chess.com, or nil without any games in them.
    public static func weeklyRecap(_ records: [GameRecord], now: Date = .now, days: Int = 7) -> WeeklyRecap? {
        let start = now.addingTimeInterval(-Double(days) * 86_400)
        let week = records.filter { $0.source == .chessCom && $0.date >= start && $0.date <= now }.sorted { $0.date < $1.date }
        guard !week.isEmpty else { return nil }
        var recap = WeeklyRecap(
            games: week.count,
            wins: week.filter { $0.result == .win }.count,
            losses: week.filter { $0.result == .loss }.count,
            draws: week.filter { $0.result == .draw }.count
        )
        if let main = mainTimeClass(week) {
            recap.timeClass = main
            let ratings = week.filter { TimeClass(timeControl: $0.timeControl) == main }.compactMap(\.playerRating)
            if ratings.count >= 2 {
                recap.startRating = ratings.first
                recap.endRating = ratings.last
            }
        }
        // The best move: a pattern found in one of the week's games, the rarest kind first.
        let finds = PatternBook.finds(in: week)
        if let best = finds.min(by: { $0.kind.rank < $1.kind.rank }) {
            recap.bestMove = .init(gameID: best.gameID, opponent: best.opponent, date: best.date, fenBefore: best.fenBefore,
                                   uci: best.uci, san: best.san, pattern: best.kind)
        }
        var themes: [String: Int] = [:]
        for game in week where game.isReviewed {
            for move in game.playerMoves where (move.quality?.severity ?? 0) >= 3 {
                for theme in move.themes { themes[theme, default: 0] += 1 }
            }
        }
        recap.focusTheme = themes.max { $0.value < $1.value }?.key
        return recap
    }

    /// The start of the week `date` falls in (Monday), for keying things said once a week.
    public static func weekID(_ date: Date, calendar: Calendar = .current) -> String {
        var calendar = calendar
        calendar.firstWeekday = 2
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: start)
    }
}

extension Lesson {
    /// A puzzle from a position in the player's own game: find the move they played there again.
    public static func findAgain(id: String, title: String, intro: String, fen: String, uci: String, san: String,
                                 explanation: String, mateIn: Int? = nil) -> Lesson? {
        guard let snapshot = Snapshot(fen: fen) else { return nil }
        var lesson = Lesson(id: id, kind: .drill, title: title, summary: intro, intro: intro, playerSide: snapshot.sideToMove,
                            theme: nil, fen: fen, solutionUCIs: [uci], explanation: explanation)
        lesson.solutionSAN = san
        lesson.mateIn = mateIn
        lesson.category = "revisit"
        return lesson
    }
}
