import Foundation

/// The coach's running picture of the game: where it stands, how it got there, what each side is playing for, and
/// what was said. The live voice gets fresh notes after every move, so it talks like someone who has been at the
/// board since the first move instead of looking each moment up on its own.
///
/// The notes name owners explicitly ("the coach", "the student") and never use "my" or "your", because they reach
/// the model as system messages, where pronouns are ambiguous.
public enum GameNotes {
    /// One move of the game.
    public struct Turn: Sendable {
        public var moveNumber: Int
        public var side: Side
        public var san: String
        /// Stockfish's score of the position after the move, from the student's side.
        public var scoreAfter: EngineScore?
        public var quality: MoveQuality?
        /// The coach left something to find on purpose with this move.
        public var leftAChance: Bool

        public init(moveNumber: Int, side: Side, san: String, scoreAfter: EngineScore?, quality: MoveQuality? = nil, leftAChance: Bool = false) {
            self.moveNumber = moveNumber
            self.side = side
            self.san = san
            self.scoreAfter = scoreAfter
            self.quality = quality
            self.leftAChance = leftAChance
        }
    }

    /// Something said this game.
    public struct Remark: Sendable {
        public var byStudent: Bool
        public var text: String

        public init(byStudent: Bool, text: String) {
            self.byStudent = byStudent
            self.text = text
        }
    }

    public struct Inputs: Sendable {
        public var playerSide: Side
        public var fen: String
        public var turns: [Turn]
        public var opening: String?
        public var openingIdeas: OpeningIdeas?
        public var endgameGuide: EndgameGuide?
        /// Stockfish's lines in the current position, best first, for the side to move.
        public var lines: [EngineLine]
        /// What either side threatens, already in words.
        public var threats: [String]
        /// The last few things said, oldest first.
        public var remarks: [Remark]

        public init(playerSide: Side, fen: String, turns: [Turn], opening: String? = nil, openingIdeas: OpeningIdeas? = nil,
                    endgameGuide: EndgameGuide? = nil, lines: [EngineLine] = [], threats: [String] = [], remarks: [Remark] = []) {
            self.playerSide = playerSide
            self.fen = fen
            self.turns = turns
            self.opening = opening
            self.openingIdeas = openingIdeas
            self.endgameGuide = endgameGuide
            self.lines = lines
            self.threats = threats
            self.remarks = remarks
        }
    }

    /// The notes as text for the live voice.
    public static func text(_ inputs: Inputs) -> String {
        guard let snapshot = Snapshot(fen: inputs.fen) else { return "" }
        let student = inputs.playerSide
        let coach = student.opponent
        let features = FeatureExtractor.features(of: snapshot)
        let nowScore = inputs.lines.first.map { snapshot.sideToMove == student ? $0.score : $0.score.negated }
        let score = nowScore ?? inputs.turns.last?.scoreAfter
        let moveNumber = Int(inputs.fen.split(separator: " ").last ?? "1") ?? 1

        var parts = ["[Game] Your notes on this game at move \(moveNumber), \(snapshot.sideToMove == student ? "the student's" : "your") turn. They replace any earlier notes."]
        if let opening = inputs.opening { parts.append("Opening: \(opening).") }

        let points = turningPoints(inputs.turns, student: student)
        var standing = "Score: " + GameStanding.describe(score: score, phase: features.phase)
        if let last = points.last, let score, category(score) == last.to {
            standing += " It has been that way since move \(last.moveNumber)."
        }
        parts.append(standing)
        var materialText = "Material: " + material(snapshot, student: student)
        if let last = inputs.turns.last, last.san.contains("x"), let target = lastTarget(last.san),
           !snapshot.attackers(of: target, by: snapshot.sideToMove).isEmpty {
            materialText += " That is for now: the last capture can be taken back."
        }
        parts.append(materialText)
        parts.append("How it has gone: " + (points.isEmpty ? "no big swings so far." : points.suffix(3).map(\.text).joined(separator: " ")))

        let position = positionFeatures(features, student: student)
        if !position.isEmpty { parts.append("Position: " + position.prefix(4).joined(separator: "; ") + ".") }
        if features.phase == .opening, let ideas = inputs.openingIdeas {
            let coachPlans = coach == .white ? ideas.whitePlans : ideas.blackPlans
            let studentPlans = student == .white ? ideas.whitePlans : ideas.blackPlans
            if let mine = coachPlans.first, let theirs = studentPlans.first {
                let owned = { (text: String) in PerspectiveRewriter.labeled(impersonal(text), coach: coach) }
                parts.append("Opening ideas: for the coach, \(lowercasedFirst(owned(mine))) For the student, \(lowercasedFirst(owned(theirs)))")
            }
        }
        if features.phase == .endgame, let guide = inputs.endgameGuide {
            parts.append("Endgame (\(guide.name.lowercased())): "
                + guide.keyIdeas.prefix(1).map { PerspectiveRewriter.labeled(impersonal($0), coach: coach) }.joined(separator: " "))
        }

        // The coach's plan stays general: it often plays a gentler move than the engine's, so naming the engine's
        // next moves would announce moves it then doesn't play.
        let coachScore = score?.negated
        parts.append("Your plan: " + plan(for: coach, snapshot: snapshot, features: features, score: coachScore, line: nil, guide: inputs.endgameGuide))
        if snapshot.sideToMove == student, !inputs.lines.isEmpty {
            parts.append("What the student should aim for (tell them only if they ask for help): "
                + plan(for: student, snapshot: snapshot, features: features, score: score, line: inputs.lines.first, guide: inputs.endgameGuide))
            parts.append("The student's best moves now (only if they ask): " + bestMoves(inputs.lines, from: inputs.fen))
        }
        if !inputs.threats.isEmpty { parts.append("Threats: " + inputs.threats.joined(separator: " ")) }
        if !inputs.remarks.isEmpty {
            let said = inputs.remarks.suffix(3).map { "\($0.byStudent ? "the student" : "you"): \"\(String($0.text.prefix(100)))\"" }
            parts.append("Said recently, oldest first: " + said.joined(separator: "; ") + ".")
        }
        return parts.joined(separator: "\n")
    }

    // MARK: How the game has gone

    struct TurningPoint {
        var moveNumber: Int
        var text: String
        var to: String
    }

    /// Where the game stands in a few words, from the student's side.
    static func category(_ score: EngineScore) -> String {
        if case .mate(let moves) = score { return moves > 0 ? "the student having a forced mate" : "the coach having a forced mate" }
        switch GameStanding.centipawns(score) {
        case 400...: return "the student winning"
        case 150..<400: return "the student better"
        case -150..<150: return "about equal"
        case -400 ..< -150: return "the coach better"
        default: return "the coach winning"
        }
    }

    /// Where the game turned, oldest first. A turning point is a lasting change of who is better, measured from the
    /// last turning point, so a swing built over two moves (a chance left, then taken) counts too. A swing undone
    /// within two half-moves was a chance that came and went, and is left out.
    static func turningPoints(_ turns: [Turn], student: Side) -> [TurningPoint] {
        let scored = turns.filter { $0.scoreAfter != nil }
        var result: [TurningPoint] = []
        var baseline: EngineScore = .centipawns(0)
        var previous: EngineScore = .centipawns(0)
        for (index, turn) in scored.enumerated() {
            guard let score = turn.scoreAfter else { continue }
            defer { previous = score }
            let from = category(baseline)
            let to = category(score)
            let shift = WinProbability.forSideToMove(score) - WinProbability.forSideToMove(baseline)
            guard from != to, abs(shift) >= 25 else { continue }
            let later = scored[min(index + 2, scored.count - 1)].scoreAfter.map(category)
            guard later == to || index + 2 >= scored.count else { continue }
            let step = WinProbability.forSideToMove(score) - WinProbability.forSideToMove(previous)
            let byStudent = turn.side == student
            var text: String
            if abs(step) >= 15 {
                text = "Move \(turn.moveNumber), \(byStudent ? "the student" : "you") played \(SpokenNotation.speak(san: turn.san))"
                if let quality = turn.quality, quality.severity >= MoveQuality.mistake.severity { text += ", a \(quality.rawValue)" }
                text += ": from \(from) to \(to)"
                if !byStudent, step > 0 {
                    text += turn.leftAChance ? " (you left that chance on purpose)" : " (you were playing at the student's level)"
                } else if byStudent, step > 0, index > 0, scored[index - 1].leftAChance {
                    text += " (taking the chance you left on purpose)"
                }
            } else {
                text = "By move \(turn.moveNumber) the game had drifted from \(from) to \(to)"
            }
            result.append(TurningPoint(moveNumber: turn.moveNumber, text: text + ".", to: to))
            baseline = score
        }
        return result
    }

    // MARK: Material

    /// Material in words, for example "the coach is up 2 points: the coach's rook against the student's bishop and pawn."
    static func material(_ snapshot: Snapshot, student: Side) -> String {
        let coach = student.opponent
        func count(_ side: Side, _ kind: PieceKind) -> Int { snapshot.squares(of: side).filter { snapshot[$0]?.kind == kind }.count }
        var coachExtra: [(Int, PieceKind)] = []
        var studentExtra: [(Int, PieceKind)] = []
        var balance = 0
        for kind in [PieceKind.queen, .rook, .bishop, .knight, .pawn] {
            let difference = count(coach, kind) - count(student, kind)
            if difference > 0 { coachExtra.append((difference, kind)) }
            if difference < 0 { studentExtra.append((-difference, kind)) }
            balance += difference * kind.value
        }
        func list(_ extras: [(Int, PieceKind)], article: Bool) -> String {
            let words = extras.map { amount($0.0, $0.1, article: article) }
            return words.count <= 1 ? words.joined() : words.dropLast().joined(separator: ", ") + " and " + (words.last ?? "")
        }
        if coachExtra.isEmpty, studentExtra.isEmpty { return "even." }
        if studentExtra.isEmpty { return "the coach is up \(list(coachExtra, article: true))." }
        if coachExtra.isEmpty { return "the student is up \(list(studentExtra, article: true))." }
        if balance == 0 {
            return "level in points: the coach's \(list(coachExtra, article: false)) against the student's \(list(studentExtra, article: false))."
        }
        let (leader, ahead, other, behind) = balance > 0
            ? ("the coach", coachExtra, "the student", studentExtra) : ("the student", studentExtra, "the coach", coachExtra)
        return "\(leader) is up \(abs(balance)) point\(abs(balance) == 1 ? "" : "s"): an extra \(list(ahead, article: false)), against an extra \(list(behind, article: false)) for \(other)."
    }

    static func amount(_ count: Int, _ kind: PieceKind, article: Bool) -> String {
        let numbers = ["", "", "two", "three", "four", "five", "six", "seven", "eight"]
        if count == 1 { return article ? "a \(kind.rawValue)" : kind.rawValue }
        return "\(count < numbers.count ? numbers[count] : String(count)) \(kind.rawValue)s"
    }

    // MARK: The position

    static func positionFeatures(_ features: PositionFeatures, student: Side) -> [String] {
        var items: [String] = []
        for side in [student.opponent, student] {
            let name = side == student ? "the student" : "the coach"
            let own = features.features(for: side)
            let other = features.features(for: side.opponent)
            if !own.passedPawns.isEmpty {
                items.append("\(name) has \(own.passedPawns.count == 1 ? "a passed pawn" : "passed pawns") on \(spokenList(own.passedPawns))")
            }
            if features.phase == .middlegame, !own.hasCastled, let king = own.kingSquare, ["d", "e"].contains(king.prefix(1)) {
                items.append("\(name)'s king is still in the center on \(king)")
            } else if features.phase == .middlegame, own.hasCastled, own.kingShelterPawns <= 1 {
                items.append("\(name)'s king has few pawns in front of it")
            }
            if features.phase != .opening, !own.isolatedPawns.isEmpty {
                items.append("\(name) has \(own.isolatedPawns.count == 1 ? "an isolated pawn" : "isolated pawns") on \(spokenList(own.isolatedPawns))")
            }
            if own.hasBishopPair, !other.hasBishopPair { items.append("\(name) has the two bishops") }
            if features.phase != .endgame, own.undevelopedMinors.count >= 2 {
                items.append("\(name) still has pieces at home on \(spokenList(own.undevelopedMinors))")
            }
            if let rook = own.rooksOnOpenFiles.first { items.append("\(name)'s rook on \(rook) is on an open file") }
        }
        if !features.openFiles.isEmpty, features.phase != .endgame {
            items.append("open file\(features.openFiles.count == 1 ? "" : "s"): \(features.openFiles.joined(separator: ", "))")
        }
        return items
    }

    // MARK: Plans

    /// What `side` should be playing for, from the phase, the score and the position, and the engine's next moves
    /// for that side when it is the one to move.
    public static func plan(for side: Side, snapshot: Snapshot, features: PositionFeatures, score: EngineScore?,
                            line: EngineLine?, guide: EndgameGuide?) -> String {
        let advantage = score.map(GameStanding.centipawns) ?? 0
        let own = features.features(for: side)
        let other = features.features(for: side.opponent)
        var aim: String
        switch features.phase {
        case .opening:
            if !own.undevelopedMinors.isEmpty || (!own.hasCastled && own.canStillCastle) {
                let pieces = own.undevelopedMinors.count == 1 ? "the piece on" : "the pieces on"
                let home = own.undevelopedMinors.isEmpty ? "" : " (\(pieces) \(own.undevelopedMinors.joined(separator: ", ")))"
                aim = own.hasCastled ? "finish developing\(home)" : "finish developing\(home) and castle"
            } else {
                aim = "fight for the center and connect the rooks"
            }
        case .middlegame:
            if advantage >= 300 {
                aim = "trade pieces and keep it simple; the extra material decides in the end"
            } else if advantage <= -300 {
                aim = "avoid trades, keep the pieces active and look for chances against the king"
            } else if !own.hasCastled, let king = own.kingSquare, ["d", "e"].contains(king.prefix(1)) {
                aim = own.canStillCastle ? "castle soon: the king on \(king) is still in the center" : "get the king on \(king) to safety; it can no longer castle"
            } else if !other.hasCastled, let king = other.kingSquare, ["d", "e"].contains(king.prefix(1)) {
                aim = "open lines toward the king still in the center on \(king)"
            } else if let pawn = own.passedPawns.first {
                aim = "support the passed pawn on \(pawn) and push it"
            } else if let pawn = other.isolatedPawns.first {
                aim = "put pressure on the isolated pawn on \(pawn)"
            } else if let file = features.openFiles.first, own.rooksOnOpenFiles.isEmpty {
                aim = "put a rook on the open \(file) file"
            } else {
                aim = "improve the least active piece and look for a weak point"
            }
        case .endgame:
            if advantage >= 300 {
                aim = "turn the extra material into a win: bring the king up and push the passed pawns"
            } else if advantage <= -300 {
                aim = "hold on: keep the pieces active, give checks, and aim for a draw"
            } else if let pawn = own.passedPawns.first {
                aim = "push the passed pawn on \(pawn) with the king's help"
            } else {
                aim = "bring the king to the center and make a passed pawn"
            }
        }
        var text = aim + "."
        // The engine's idea, as the side's own next moves.
        if let line, snapshot.sideToMove == side {
            let sans = SANFormatter.san(for: Array(line.moves.prefix(4)), from: snapshot.fen)
            let own = stride(from: 0, to: sans.count, by: 2).map { SpokenNotation.speak(san: sans[$0]) }.prefix(2)
            if !own.isEmpty { text += " Next: " + own.joined(separator: ", then ") + "." }
        }
        return text
    }

    /// The student's top moves with what each leads to, for example "rook to b6 (about equal)".
    static func bestMoves(_ lines: [EngineLine], from fen: String) -> String {
        var seen = Set<String>()
        let moves = lines.prefix(3).compactMap { line -> String? in
            guard let uci = line.moves.first, seen.insert(uci).inserted, let san = SANFormatter.san(for: uci, from: fen) else { return nil }
            let outcome: String = switch line.score {
            case .mate(let moves) where moves > 0: "mates in \(moves)"
            case .mate: "still gets mated"
            default: category(line.score)
            }
            return "\(SpokenNotation.speak(san: san)) (\(outcome))"
        }
        let allLose = lines.prefix(3).allSatisfy { GameStanding.studentIsLost($0.score) }
        return moves.joined(separator: ", ") + (allLose ? "; every move loses, so the first is only the most stubborn defence." : ".")
    }

    /// The square a SAN capture lands on, for example e5 in "Nxe5+".
    static func lastTarget(_ san: String) -> Int? {
        let cleaned = san.replacingOccurrences(of: #"[+#!?]|=[QRBN]"#, with: "", options: .regularExpression)
        return Squares.parse(cleaned.suffix(2))
    }

    /// "c4", "c4 and h4", "c4, h4 and f5".
    static func spokenList(_ items: [String]) -> String {
        items.count <= 2 ? items.joined(separator: " and ") : items.dropLast().joined(separator: ", ") + " and " + (items.last ?? "")
    }

    static func lowercasedFirst(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
    }

    /// Guide text written to the reader ("put your rook behind passed pawns") made neutral, so owner labels added
    /// later can't attach it to the wrong side.
    static func impersonal(_ text: String) -> String {
        let rules: [(String, String)] = [
            (#"\byour own or your opponent's\b"#, "either side's"),
            (#"\b[Yy]our opponent's\b"#, "the other side's"),
            (#"\b[Yy]our opponent\b"#, "the other side"),
            (#"\bYour\b"#, "The"),
            (#"\byour\b"#, "the"),
        ]
        var result = text
        for (pattern, replacement) in rules {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return result
    }
}
