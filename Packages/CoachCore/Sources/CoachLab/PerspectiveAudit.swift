import CoachCore
import Foundation

/// Plays engine games and checks every fact text the live voice would receive for who owns each piece it names.
/// Facts are labeled from the coach's seat ("the coach's queen", "the student's bishop") and must match the board.
func perspectiveAudit(games: Int, engine: UCIEngine, builder: MomentBuilder) {
    var checked = 0
    var failures: [String] = []
    var texts = 0
    var scenarios: [[String: Any]] = []
    var generator = SystemRandomNumberGenerator()
    guard let ownerPattern = try? NSRegularExpression(pattern: #"the (coach|student)'s (king|queen|rook|bishop|knight|pawn) on ([a-h][1-8])"#, options: [.caseInsensitive]),
          let leftoverPronoun = try? NSRegularExpression(pattern: #"\b(my|your) (king|queen|rook|bishop|knight|pawn)\b"#, options: [.caseInsensitive]),
          let leftoverColor = try? NSRegularExpression(pattern: #"\b(white|black)('s)? (king|queen|rook|bishop|knight|pawn)\b"#, options: [.caseInsensitive]) else { return }

    func check(_ raw: String, coach: Side, positions: [String], context: String) {
        let text = PerspectiveRewriter.labeled(raw, coach: coach)
        texts += 1
        let range = NSRange(text.startIndex..., in: text)
        for regex in [leftoverPronoun, leftoverColor] {
            if let match = regex.firstMatch(in: text, range: range), let found = Range(match.range, in: text) {
                failures.append("\(context): unlabeled \"\(text[found])\" in: \(text)")
            }
        }
        for match in ownerPattern.matches(in: text, range: range) {
            guard let ownerRange = Range(match.range(at: 1), in: text), let kindRange = Range(match.range(at: 2), in: text),
                  let squareRange = Range(match.range(at: 3), in: text), let square = Squares.parse(text[squareRange]) else { continue }
            checked += 1
            let owner: Side = text[ownerRange].lowercased() == "coach" ? coach : coach.opponent
            let kind = text[kindRange].lowercased()
            let matches = positions.contains { fen in
                guard let piece = Snapshot(fen: fen)?[square] else { return false }
                return piece.side == owner && piece.kind.rawValue == kind
            }
            if !matches {
                let actual = positions.first.flatMap { Snapshot(fen: $0)?[square] }.map { "\($0.side.rawValue) \($0.kind.rawValue)" } ?? "empty"
                failures.append("\(context): says the \(owner == coach ? "coach" : "student")'s \(kind) on \(text[squareRange]) but it's \(actual): \(text)")
            }
        }
        if scenarios.count < 400, text.contains("the coach's") || text.contains("the student's") {
            scenarios.append(["fen": positions.first ?? "", "coach": coach.rawValue, "facts": text])
        }
    }

    for gameIndex in 0..<games {
        var fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
        var previous: (fen: String, uci: String, analysis: EngineAnalysis)?
        for ply in 0..<70 {
            guard let snapshot = Snapshot(fen: fen) else { break }
            let search = engine.search(fen: fen, multiPV: 4, movetime: 80)
            guard !search.lines.isEmpty else { break }
            let analysis = EngineAnalysis(fen: fen, lines: search.lines)
            let mover = snapshot.sideToMove
            let describer = BriefBuilder(notation: true)
            let context = "game \(gameIndex + 1) ply \(ply)"

            for coach in Side.allCases {
                let student = coach.opponent
                let plain = PlainDescriber(snapshot: snapshot, student: student, notation: true)
                for line in search.lines.prefix(2) {
                    guard let first = line.moves.first, let after = snapshot.applying(uci: first)?.fen else { continue }
                    check(plain.move(first), coach: coach, positions: [fen, after], context: "\(context) move description")
                    for motif in TacticsDetector.motifs(for: first, in: snapshot) {
                        check(motif.detail, coach: coach, positions: [fen, after], context: "\(context) motif")
                    }
                    if let story = LineStoryteller.story(fen: fen, uci: line.moves, score: line.score),
                       let text = describer.explanation(of: story, from: fen, student: student) {
                        check(text, coach: coach, positions: [fen, after], context: "\(context) line")
                    }
                }
                // What the side not to move would threaten if it could move again, as the app explains threats.
                if let passed = snapshot.passingTurn()?.fen {
                    let threat = engine.search(fen: passed, multiPV: 1, movetime: 60)
                    if let line = threat.lines.first, let first = line.moves.first, let after = Snapshot(fen: passed)?.applying(uci: first)?.fen,
                       let story = LineStoryteller.story(fen: passed, uci: line.moves, score: line.score),
                       let text = describer.explanation(of: story, from: passed, student: student) {
                        check(text, coach: coach, positions: [passed, after], context: "\(context) threat")
                    }
                }
                // The coach's comment on the last move, as sent in a [Board] message.
                if let previous {
                    let kind: MomentKind = previous.analysis.fen.split(separator: " ")[1] == (student == .white ? "w" : "b") ? .playerMove : .opponentMove
                    if let moment = builder.build(MomentInputs(kind: kind, playerSide: student, fen: fen, fenBefore: previous.fen,
                                                               lastMoveUCI: previous.uci, analysisBefore: previous.analysis,
                                                               analysisNow: analysis), profile: StudentProfile()) {
                        let brief = BriefBuilder.build(from: moment, recentLines: [], notation: true)
                        // Better moves and missed chances name where a piece would stand after them.
                        var positions = [fen, previous.fen]
                        for line in previous.analysis.lines.prefix(3) + analysis.lines.prefix(3) {
                            guard let first = line.moves.first else { continue }
                            if let after = Snapshot(fen: fen)?.applying(uci: first)?.fen { positions.append(after) }
                            if let after = Snapshot(fen: previous.fen)?.applying(uci: first)?.fen { positions.append(after) }
                        }
                        check(PromptBuilder.userMessage(for: brief), coach: coach, positions: positions, context: "\(context) \(kind == .playerMove ? "student" : "coach") move comment")
                    }
                }
            }

            // Mostly good moves with some variety, so the games reach many kinds of positions.
            let weights = [0.55, 0.25, 0.12, 0.08]
            var pick = Double.random(in: 0..<1, using: &generator)
            var index = 0
            for (offset, weight) in weights.enumerated() where offset < search.lines.count {
                pick -= weight
                index = offset
                if pick < 0 { break }
            }
            guard let move = search.lines[index].moves.first, let next = snapshot.applying(uci: move)?.fen else { break }
            previous = (fen, move, analysis)
            fen = next
        }
        print("Game \(gameIndex + 1): \(texts) texts, \(checked) piece mentions checked, \(failures.count) problems so far")
    }

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let out = root.appendingPathComponent("build/perspective/scenarios.json")
    try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: scenarios, options: [.prettyPrinted]) { try? data.write(to: out) }

    print("\n\(texts) fact texts, \(checked) piece mentions checked, \(failures.count) problems")
    for failure in Array(Set(failures)).sorted().prefix(25) { print("  " + failure) }
    print("Scenarios for the live voice test: \(out.path)")
}
