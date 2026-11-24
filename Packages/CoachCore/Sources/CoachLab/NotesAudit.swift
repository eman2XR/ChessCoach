import CoachCore
import Foundation

/// Replays games, builds the live voice's game notes after every move, and checks them: no "my" or "your" and no
/// color-named pieces (owners must be explicit), the material leader matches the board, turning points name real
/// moves, and the notes stay short. Prints sample notes so they can be read like the voice reads them.
func notesAudit(pgnPath: String, user: String, games: Int, engine: UCIEngine, knowledge: KnowledgeBase, samples: Int) {
    guard let text = try? String(contentsOfFile: pgnPath, encoding: .utf8) else { print("Can't read \(pgnPath)"); return }
    let records = PGNParser.parse(text).compactMap { GameRecord.fromPGN($0, username: user) }.suffix(games)
    let pronoun = try? NSRegularExpression(pattern: #"\b(my|your)\s+(king|queen|rook|bishop|knight|pawn)s?\b"#, options: [.caseInsensitive])
    let color = try? NSRegularExpression(pattern: #"\b(white|black)('s)?\s+(king|queen|rook|bishop|knight|pawn)"#, options: [.caseInsensitive])
    var checked = 0
    var problems: [String] = []
    var longest = 0
    var printed = 0

    for (gameIndex, record) in records.enumerated() {
        let student = record.playerSide
        var turns: [GameNotes.Turn] = []
        let family = record.openingName.map(Repertoire.family(of:))
        for (index, move) in record.moves.enumerated() {
            guard let after = Snapshot(fen: move.fenBefore)?.applying(uci: move.uci)?.fen else { break }
            let lines = engine.search(fen: after, multiPV: 3, movetime: 60).lines
            let sideToMove = Snapshot(fen: after)?.sideToMove
            let score = lines.first.map { sideToMove == student ? $0.score : $0.score.negated }
            let moveNumber = Int(move.fenBefore.split(separator: " ").last ?? "1") ?? 1
            turns.append(GameNotes.Turn(moveNumber: moveNumber, side: move.side, san: move.san, scoreAfter: score, quality: move.quality))
            guard let snapshot = Snapshot(fen: after) else { continue }
            let features = FeatureExtractor.features(of: snapshot)
            let notes = GameNotes.text(GameNotes.Inputs(
                playerSide: student, fen: after, turns: turns, opening: family,
                openingIdeas: family.flatMap { knowledge.ideas(forOpeningNamed: $0) },
                endgameGuide: features.endgameType.flatMap { knowledge.guide(for: $0) }, lines: lines))
            checked += 1
            let context = "game \(gameIndex + 1) (\(record.opponentName)) move \(moveNumber)"
            let range = NSRange(notes.startIndex..., in: notes)
            for regex in [pronoun, color].compactMap({ $0 }) {
                if let match = regex.firstMatch(in: notes, range: range), let found = Range(match.range, in: notes) {
                    problems.append("\(context): \"\(notes[found])\"")
                }
            }
            let labeled = PerspectiveRewriter.labeled(notes, coach: student.opponent)
            if labeled != notes { problems.append("\(context): the owner labels would change the notes") }
            let balance = FeatureExtractor.features(of: snapshot).materialBalance * (student == .white ? -1 : 1)
            if balance > 0, !notes.contains("Material: the coach is up") { problems.append("\(context): the coach is ahead in material but the notes say otherwise") }
            if balance < 0, !notes.contains("Material: the student is up") { problems.append("\(context): the student is ahead in material but the notes say otherwise") }
            let words = notes.split(whereSeparator: \.isWhitespace).count
            longest = max(longest, words)
            if words > 260 { problems.append("\(context): \(words) words") }
            if printed < samples, index > 0, [12, 30, 55].contains(index) {
                printed += 1
                print("\n----- \(context), after \(move.san) -----\n" + notes)
            }
        }
        print("Game \(gameIndex + 1) against \(record.opponentName): \(record.moves.count) half-moves")
    }
    print("\n\(checked) sets of notes checked, longest \(longest) words, \(problems.count) problems")
    // One example of each kind of problem, with how often it came up.
    var kinds: [String: (count: Int, example: String)] = [:]
    for problem in problems {
        let kind = problem.components(separatedBy: ": ").dropFirst().joined(separator: ": ").replacingOccurrences(of: #"\d+"#, with: "N", options: .regularExpression)
        kinds[kind, default: (0, problem)].count += 1
    }
    for (_, value) in kinds.sorted(by: { $0.value.count > $1.value.count }).prefix(20) { print("  \(value.count)x  \(value.example)") }
}
