import Foundation

/// Turns SAN into words for speech, for example "Nxe5+" into "knight takes e5, check".
public enum SpokenNotation {
    public static func speak(san: String) -> String {
        var move = san.trimmingCharacters(in: CharacterSet(charactersIn: "!?"))
        var suffix = ""
        if move.hasSuffix("#") {
            suffix = ", checkmate"
            move.removeLast()
        } else if move.hasSuffix("+") {
            suffix = ", check"
            move.removeLast()
        }
        if move == "O-O-O" || move == "0-0-0" { return "castles queenside" + suffix }
        if move == "O-O" || move == "0-0" { return "castles kingside" + suffix }

        var promotion = ""
        if let equals = move.firstIndex(of: "=") {
            let piece = move[move.index(after: equals)...]
            promotion = " promoting to a \(pieceName(piece.first ?? "Q"))"
            move = String(move[..<equals])
        }

        let isCapture = move.contains("x")
        move.removeAll { $0 == "x" }
        guard move.count >= 2 else { return san }
        let target = String(move.suffix(2))
        let head = String(move.dropLast(2))

        var subject: String
        if let first = head.first, "KQRBN".contains(first) {
            subject = pieceName(first)
            let disambiguation = head.dropFirst()
            if !disambiguation.isEmpty { subject += " \(disambiguation)" }
        } else {
            subject = "pawn"
        }

        let action: String
        if subject.isEmpty {
            action = target
        } else if isCapture {
            action = "\(subject) takes \(target)"
        } else {
            action = "\(subject) to \(target)"
        }
        return action + promotion + suffix
    }

    /// Replaces every SAN move in `text` with its spoken form.
    public static func speakable(_ text: String) -> String {
        let pattern = #/\b(?:O-O-O|O-O|[KQRBN][a-h]?[1-8]?x?[a-h][1-8](?:=[QRBN])?|[a-h]x[a-h][1-8](?:=[QRBN])?|[a-h][18]=[QRBN])[+#]?/#
        return text.replacing(pattern) { match in
            speak(san: String(match.output))
        }
    }

    static func pieceName(_ letter: Character) -> String {
        switch letter {
        case "K": "king"
        case "Q": "queen"
        case "R": "rook"
        case "B": "bishop"
        case "N": "knight"
        default: "piece"
        }
    }
}

/// Checks that a reply only mentions moves the coach knows about.
public enum ReplyVerifier {
    /// Moves written in SAN in `text` that are not in `allowed`. Bare square names are not treated as moves.
    public static func unknownMoves(in text: String, allowed: [String]) -> [String] {
        let pattern = #/\b(?:O-O-O|O-O|[KQRBN][a-h]?[1-8]?x?[a-h][1-8](?:=[QRBN])?|[a-h]x[a-h][1-8](?:=[QRBN])?)[+#]?/#
        let permitted = Set(allowed.map(normalize))
        var unknown: [String] = []
        for match in text.matches(of: pattern) {
            let token = String(match.output)
            if !permitted.contains(normalize(token)) {
                unknown.append(token)
            }
        }
        return unknown
    }

    public static let maximumWords = 45

    /// Reasons a reply cannot be used: notation, length, unknown pieces, or repeating a recent line.
    public static func problems(with reply: CoachReply, for brief: CoachBrief) -> [String] {
        var problems: [String] = []
        let text = reply.say.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { problems.append("empty") }
        if containsNotation(text, allowSquares: brief.notation) { problems.append("notation") }
        if text.split(whereSeparator: \.isWhitespace).count > maximumWords { problems.append("too long") }
        let ids = Set(brief.refs.map(\.id))
        if !reply.highlight.allSatisfy(ids.contains) { problems.append("unknown highlight") }
        if [reply.arrowFrom, reply.arrowTo].contains(where: { !$0.isEmpty && !ids.contains($0) }) {
            problems.append("unknown arrow")
        }
        if brief.recentLines.contains(where: { similarity($0, text) >= 0.6 }) { problems.append("repeats a recent line") }
        if let tactic = inventedTactic(in: text, brief: brief) { problems.append("names a \(tactic) the facts don't give") }
        return problems
    }

    /// A tactic the reply names that none of the brief's facts mention, such as a pin that isn't on the board.
    static func inventedTactic(in text: String, brief: CoachBrief) -> String? {
        let given = ([brief.situation] + brief.facts + [brief.suggestion, brief.habit].compactMap { $0 }).joined(separator: " ").lowercased()
        let said = text.lowercased()
        let tactics: [(name: String, words: [String])] = [
            ("pin", ["pin", "pins", "pinned", "pinning"]),
            ("fork", ["fork", "forks", "forked", "double attack"]),
            ("skewer", ["skewer", "skewers", "skewered"]),
            ("checkmate", ["checkmate", "mate"]),
            ("trap", ["trap", "trapped", "traps"]),
        ]
        func mentions(_ text: String, _ words: [String]) -> Bool {
            words.contains { word in text.range(of: "\\b\(word)\\b", options: .regularExpression) != nil }
        }
        return tactics.first { mentions(said, $0.words) && !mentions(given, $0.words) }?.name
    }

    public static func isAcceptable(_ reply: CoachReply, for brief: CoachBrief) -> Bool {
        problems(with: reply, for: brief).isEmpty
    }

    /// Whether the text contains move notation, or a square name when squares are not allowed.
    public static func containsNotation(_ text: String, allowSquares: Bool = false) -> Bool {
        let moves = #/\b(?:O-O(?:-O)?|[KQRBN][a-h]?[1-8]?x?[a-h][1-8]|[a-h]x[a-h][1-8])\b/#
        if text.contains(moves) { return true }
        return !allowSquares && text.contains(#/\b[a-h][1-8]\b/#)
    }

    /// Overlap of the words in two texts, from 0 to 1.
    public static func similarity(_ first: String, _ second: String) -> Double {
        let left = significantWords(first)
        let right = significantWords(second)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        return Double(left.intersection(right).count) / Double(left.union(right).count)
    }

    static func significantWords(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 })
    }

    static func normalize(_ move: String) -> String {
        move.filter { !"+#!?".contains($0) }
    }
}
