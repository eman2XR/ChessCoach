import Foundation

/// How far along the student is, which sets what the coach talks about and how simply.
public enum PlayerLevel: String, Sendable, CaseIterable {
    case beginner
    case intermediate
    case advanced

    public init(rating: Int) {
        switch rating {
        case ..<800: self = .beginner
        case ..<1400: self = .intermediate
        default: self = .advanced
        }
    }

    /// Opening principles and basic praise are only for beginners.
    public var wantsBasics: Bool { self == .beginner }

    /// Habit tips like "check what your opponent's last move attacks" help until the advanced level.
    public var wantsHabitTips: Bool { self != .advanced }

    public var title: String {
        switch self {
        case .beginner: "Beginner"
        case .intermediate: "Intermediate"
        case .advanced: "Advanced"
        }
    }

    /// What the coach should focus on with this student, for every prompt that writes the coach's words.
    public func guidance(rating: Int) -> String {
        switch self {
        case .beginner:
            "The student is a beginner, rated about \(rating). Keep to the basics: keeping pieces safe, simple captures, pawns in the center, bringing out knights and bishops, and castling early. Use very simple words and one idea at a time."
        case .intermediate:
            "The student is an intermediate player, rated about \(rating). They know the opening principles, so don't explain those. Focus on threats, forks, pins, loose pieces and what the opponent's last move attacks."
        case .advanced:
            "The student is an advanced player, rated about \(rating). Talk about plans, pawn structure, piece activity, weak squares and endgame technique, and point out tactics only when they are really there. Never give beginner advice or habit tips like checking what the last move attacks."
        }
    }
}
