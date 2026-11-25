import Foundation

/// The built-in coach: short plain sentences built from the brief, with varied wording.
public enum PlainCoach {
    public static func reply(for brief: CoachBrief, variant: Int) -> CoachReply {
        let say: String
        switch brief.kind {
        case .gameStart:
            let opener = pick(["Let's play.", "Here we go.", "New game.", "Ready when you are.", "Let's see what you've got today.", "Good luck."], variant)
            say = ([opener] + brief.facts).joined(separator: " ")
        case .gameOver:
            say = ([brief.situation + "."] + brief.facts + (brief.facts.isEmpty ? ["Good game."] : [])).joined(separator: " ")
        case .playerMove:
            say = playerMove(brief, variant: variant)
        case .opponentMove:
            say = opponentMove(brief, variant: variant)
        case .hint:
            say = brief.facts.first ?? "Look at checks, captures and attacks first."
        case .question:
            say = question(brief)
        }
        return CoachReply(
            say: say,
            highlight: brief.highlights,
            arrowFrom: brief.arrow?.fromID ?? "",
            arrowTo: brief.arrow?.toID ?? ""
        )
    }

    static func playerMove(_ brief: CoachBrief, variant: Int) -> String {
        if brief.topic == "praise:only_move" {
            let praise = pick(["Excellent. That was the only good move.", "Well found. Nothing else worked there.", "That's the one. Strong move."], variant)
            return ([praise] + brief.facts.prefix(1)).joined(separator: " ")
        }
        if brief.topic?.hasPrefix("praise") == true {
            return brief.facts.first ?? pick(["Good move.", "Nice."], variant)
        }
        guard let fact = brief.facts.first else { return "" }
        if brief.isReminder {
            return pick(["Again: ", "Same thing again: ", "Watch out again: "], variant) + PlainDescriber.clause(fact)
        }
        let opener: String
        switch brief.quality {
        case .blunder?: opener = pick(["Careful.", "Hold on.", "Wait."], variant)
        case .mistake?: opener = pick(["Hmm.", "Not quite.", "Let's look at that."], variant)
        default: opener = pick(["One small thing.", "A detail."], variant)
        }
        var parts = [opener, fact]
        if let suggestion = brief.suggestion {
            parts.append("Better was to \(suggestion).")
        } else if let habit = brief.habit {
            parts.append(habit)
        }
        return parts.joined(separator: " ")
    }

    static func opponentMove(_ brief: CoachBrief, variant: Int) -> String {
        guard let fact = brief.facts.first else { return "" }
        if brief.topic?.hasPrefix("threat") == true {
            let opener = pick(["Watch out.", "Careful here.", "Look at this."], variant)
            let prompt = pick(["What will you do about it?", "How will you deal with it?", "Can you stop it?"], variant)
            return [opener, fact, prompt].joined(separator: " ")
        }
        // What the opponent's move does is said plainly. A question is asked only when the student's next move
        // answers it, as after a check or a capture; a question about the opponent's reasons would never be answered.
        if brief.topic?.hasPrefix("opponent_idea") == true {
            if fact.contains("with check") {
                return "\(fact) " + pick(["How will you answer the check?", "What are your ways out of check?"], variant)
            }
            if brief.topic == "opponent_idea:recapture" {
                return "\(fact) " + pick(["Can you take back safely?", "Should you take back, or is there something better?"], variant)
            }
        }
        return fact
    }

    static func question(_ brief: CoachBrief) -> String {
        guard let fact = brief.facts.first else {
            return "Ask me about one of your pieces, for example: what about my knight?"
        }
        if let suggestion = brief.suggestion {
            return "\(fact) Better is to \(suggestion)."
        }
        return fact
    }

    static func pick(_ options: [String], _ variant: Int) -> String {
        options[abs(variant) % options.count]
    }
}
