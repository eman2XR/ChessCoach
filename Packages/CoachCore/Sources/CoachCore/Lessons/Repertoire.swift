import Foundation

/// What the student usually plays, from their games: first moves as White, answers as Black, and how each opening
/// family has gone for them.
public struct Repertoire: Sendable {
    public struct Opening: Sendable, Hashable {
        public var name: String
        public var side: Side
        public var games: Int
        public var wins: Int
        public var losses: Int
        /// Big mistakes in the first 15 moves, per game.
        public var earlyMistakesPerGame: Double
        /// The record with the earliest big mistake in this opening, for practice.
        public var worstRecordID: String?
    }

    public var whiteFirstMoves: [(san: String, count: Int)] = []
    public var blackReplies: [String: [(san: String, count: Int)]] = [:]
    public var openings: [Opening] = []

    public static func from(_ records: [GameRecord]) -> Repertoire {
        var repertoire = Repertoire()
        // Only games from the starting position: practice games that begin mid-game say nothing about openings.
        let recent = Array(records.filter { $0.moves.first?.fenBefore.hasPrefix("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR") == true }.suffix(80))
        let asWhite = recent.filter { $0.playerSide == .white }
        repertoire.whiteFirstMoves = counts(asWhite.compactMap { $0.moves.first?.san })
        for record in recent where record.playerSide == .black {
            guard record.moves.count >= 2 else { continue }
            repertoire.blackReplies[record.moves[0].san, default: []].append((record.moves[1].san, 1))
        }
        repertoire.blackReplies = repertoire.blackReplies.mapValues { counts($0.map(\.san)) }

        let grouped = Dictionary(grouping: recent.filter { $0.openingName != nil }) { "\($0.playerSide.rawValue)|\(family(of: $0.openingName ?? ""))" }
        repertoire.openings = grouped.compactMap { key, games in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let side = Side(rawValue: parts[0]) else { return nil }
            let early = games.map { game in game.playerMoves.filter { $0.ply <= 30 && ($0.quality?.severity ?? 0) >= 3 }.count }
            let worst = games.compactMap { game -> (String, Int)? in
                guard let ply = game.playerMoves.first(where: { $0.ply <= 30 && ($0.quality?.severity ?? 0) >= 3 })?.ply else { return nil }
                return (game.id, ply)
            }.min { $0.1 < $1.1 }
            return Opening(name: parts[1], side: side, games: games.count, wins: games.filter { $0.result == .win }.count,
                           losses: games.filter { $0.result == .loss }.count,
                           earlyMistakesPerGame: Double(early.reduce(0, +)) / Double(max(1, games.count)), worstRecordID: worst?.0)
        }.sorted { $0.games > $1.games }
        return repertoire
    }

    /// The broad opening family from a chess.com name: "Pirc-Defense-Classical-Variation-4...Bg7" becomes "Pirc Defense".
    public static func family(of name: String) -> String {
        let words = name.replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init)
        let endings: Set<String> = ["Defense", "Opening", "Game", "Gambit", "Attack", "System"]
        var kept: [String] = []
        for word in words {
            if word.first?.isNumber == true || word.contains("...") || word == "with" { break }
            kept.append(word)
            if endings.contains(word) { break }
        }
        return kept.isEmpty ? name : kept.joined(separator: " ")
    }

    static func counts(_ values: [String]) -> [(san: String, count: Int)] {
        Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +).map { (san: $0.key, count: $0.value) }.sorted { $0.count > $1.count }
    }

    /// The openings that cost the most: frequent early mistakes and more losses than wins, at least three games.
    public var troubleOpenings: [Opening] {
        openings.filter { $0.games >= 3 && ($0.earlyMistakesPerGame >= 0.8 || $0.losses > $0.wins) }
            .sorted { $0.earlyMistakesPerGame * Double($0.games) > $1.earlyMistakesPerGame * Double($1.games) }
    }

    /// Plain sentences for the coach.
    public var sentences: [String] {
        var lines: [String] = []
        let whiteTotal = whiteFirstMoves.map(\.count).reduce(0, +)
        if let top = whiteFirstMoves.first, whiteTotal >= 3 {
            lines.append("As White they open \(SpokenNotation.speak(san: top.san)) in \(top.count) of \(whiteTotal) games.")
        }
        for first in ["e4", "d4"] {
            if let replies = blackReplies[first], let top = replies.first {
                let total = replies.map(\.count).reduce(0, +)
                if total >= 3 {
                    lines.append("As Black against \(SpokenNotation.speak(san: first)) they answer \(SpokenNotation.speak(san: top.san)) in \(top.count) of \(total) games.")
                }
            }
        }
        let shown = openings.prefix(4).filter { $0.games >= 2 }
        if !shown.isEmpty {
            lines.append("Their most common openings: " + shown.map { "\($0.name) as \($0.side.rawValue) (\($0.games) games, \($0.wins) won, \($0.losses) lost)" }.joined(separator: "; ") + ".")
        }
        if let trouble = troubleOpenings.first {
            lines.append(String(format: "The %@ as %@ gives them trouble: %.1f big mistakes in the first 15 moves per game.", trouble.name, trouble.side.rawValue, trouble.earlyMistakesPerGame))
        }
        return lines
    }
}
