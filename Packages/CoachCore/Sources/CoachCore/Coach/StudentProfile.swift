import Foundation

/// What the coach remembers about the student across games.
public struct StudentProfile: Codable, Sendable, Hashable {
    public var gamesPlayed: Int
    /// How often each mistake theme has come up, across all games.
    public var themeCounts: [String: Int]
    /// Errors per game phase, across all games.
    public var phaseErrors: [String: Int]
    /// The most recent mistake themes, oldest first.
    public var recentThemes: [String]

    public static let recentLimit = 40

    public init() {
        gamesPlayed = 0
        themeCounts = [:]
        phaseErrors = [:]
        recentThemes = []
    }

    public mutating func record(themes: [String], phase: GamePhase) {
        guard !themes.isEmpty else { return }
        for theme in themes {
            themeCounts[theme, default: 0] += 1
            recentThemes.append(theme)
        }
        phaseErrors[phase.rawValue, default: 0] += 1
        if recentThemes.count > Self.recentLimit {
            recentThemes.removeFirst(recentThemes.count - Self.recentLimit)
        }
    }

    public mutating func recordGameFinished() {
        gamesPlayed += 1
    }

    /// Themes that appear at least `minimum` times among recent mistakes, most frequent first.
    public func recurringThemes(minimum: Int = 2, limit: Int = 3) -> [String] {
        let counts = Dictionary(recentThemes.map { ($0, 1) }, uniquingKeysWith: +)
        return counts
            .filter { $0.value >= minimum }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map(\.key)
    }
}
