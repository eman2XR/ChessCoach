import Foundation

/// Who is winning and by how much, in words, so the coach's tone fits the game: no praise for the best try in a
/// lost position, no cheer when the student has just been mated.
public enum GameStanding {
    /// The evaluation from the student's side, in centipawns; a forced mate counts as decisive.
    public static func centipawns(_ score: EngineScore) -> Int {
        switch score {
        case .centipawns(let value): value
        case .mate(let moves): moves > 0 ? 10_000 : -10_000
        }
    }

    /// The student is lost: clearly behind, or getting mated.
    public static func studentIsLost(_ score: EngineScore?) -> Bool {
        score.map { centipawns($0) <= -400 } ?? false
    }

    /// The student is winning comfortably.
    public static func studentIsWinning(_ score: EngineScore?) -> Bool {
        score.map { centipawns($0) >= 400 } ?? false
    }

    /// For example "Endgame; the coach is clearly better (-2.4 for the student)."
    public static func describe(score: EngineScore?, phase: GamePhase) -> String {
        let stage = switch phase {
        case .opening: "Opening"
        case .middlegame: "Middlegame"
        case .endgame: "Endgame"
        }
        guard let score else { return "\(stage)." }
        let verdict: String
        switch score {
        case .mate(let moves) where moves > 0:
            verdict = "the student can force checkmate in \(moves)"
        case .mate(let moves):
            verdict = moves == 0 ? "the student is checkmated" : "the coach can force checkmate in \(-moves); the student's game is lost"
        case .centipawns(let value):
            let pawns = String(format: "%+.1f for the student", Double(value) / 100)
            let words = switch value {
            case 400...: "the student is winning"
            case 150..<400: "the student is clearly better"
            case 50..<150: "the student is a little better"
            case -50..<50: "the position is about equal"
            case -150 ..< -50: "the coach is a little better"
            case -400 ..< -150: "the coach is clearly better"
            default: "the coach is winning; the student's game is close to lost"
            }
            verdict = "\(words) (\(pawns))"
        }
        return "\(stage); \(verdict)."
    }
}
