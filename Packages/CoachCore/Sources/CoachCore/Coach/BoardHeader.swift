import Foundation

/// The first line of every board update the live voice gets: who just moved, how good the move was, and where the
/// game stands, so the voice reacts to the right side's move in a tone that fits the game.
public enum BoardHeader {
    /// A plain first line for a board update: who moved, what, and how Stockfish rates it, so the voice reacts to
    /// the right side's move in the right tone.
    public static func text(for moment: CoachMoment) -> String {
        if moment.kind == .gameOver { return gameOver(moment.result ?? "") }
        guard let san = moment.lastMove else { return "" }
        let words = SpokenNotation.speak(san: san)
        // Every update says where the game stands, so the tone fits it: no praise for the best try in a lost
        // position, and plans that fit the phase.
        let standing = " " + GameStanding.describe(score: moment.playerScore, phase: moment.phase)
        switch moment.kind {
        case .playerMove:
            if GameStanding.studentIsLost(moment.playerScore), moment.assessment?.quality.isError != true {
                return "The student just played \(words).\(standing) They are losing, so even the engine's top move is only the most stubborn defence: don't praise it or call it good or right."
            }
            if moment.isObviousMove {
                return "The student just played \(words), a natural move anyone would make (a recapture, getting out of check, or saving a piece). Don't praise it.\(standing)"
            }
            if moment.tookFreePiece {
                return "The student just played \(words), taking a piece that was free. A few plain words at most; no big praise.\(standing)"
            }
            guard let quality = moment.assessment?.quality else { return "The student just played \(words).\(standing)" }
            let tone: String = switch quality {
            case .great: "A great find, the only good move here: praise it warmly and say what made it strong."
            case .best: "The top move here: a short word of approval, with the reason if it wasn't routine."
            case .excellent, .book: "A sound move: a few words of approval at most."
            case .good: "A decent move."
            default: "It was not a good move: don't praise it or open with \"nice\" or \"good\"; say kindly what it missed."
            }
            return "The student just played \(words). Verdict: \(quality.title.lowercased()). \(tone)\(standing)"
        case .opponentMove:
            return "You, the coach, just played \(words). This is about your own move and the position after it; the student hasn't moved. Don't praise anyone for it, and never call your own move nice or good.\(standing)"
        default:
            return ""
        }
    }

    /// Who won decides the tone of the last words: no cheer when the student has just lost.
    public static func gameOver(_ result: String) -> String {
        if result.contains("you won") {
            return "The game is over and the student beat you. Congratulate them warmly and sincerely, and say in a few words what won it."
        }
        if result.contains("opponent won") {
            return "The game is over: you, the coach, won and the student lost. Don't say \"well done\", don't sound pleased and don't gloat. Be kind and brief: one sentence on where it turned, one on what to take from it."
        }
        return "The game is over and it's a draw. Say so plainly, and add one sentence on how it went."
    }
}
