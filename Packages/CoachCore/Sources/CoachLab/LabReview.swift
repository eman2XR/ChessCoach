import CoachCore
import Foundation

/// Lets the lab's engine process review saved games. The process handles one search at a time.
final class LabAnalyzer: PositionAnalyzing, @unchecked Sendable {
    private let engine: UCIEngine
    private let lock = NSLock()

    init(engine: UCIEngine) {
        self.engine = engine
    }

    func analyze(fen: String, multiPV: Int, movetimeMs: Int) async -> EngineAnalysis? {
        let search = lock.withLock { engine.search(fen: fen, multiPV: multiPV, movetime: movetimeMs) }
        return search.lines.isEmpty ? nil : EngineAnalysis(fen: fen, lines: search.lines)
    }
}

/// Reviews the games in a PGN file from `user`'s side and prints the ratings and the lessons built from them.
func reviewPGN(at path: String, user: String, limit: Int, engine: UCIEngine, builder: MomentBuilder) async {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        print("Could not read \(path)")
        return
    }
    let records = Array(PGNParser.parse(text).compactMap { GameRecord.fromPGN($0, username: user) }.sorted { $0.date < $1.date }.suffix(limit))
    print("Found \(records.count) games played by \(user)")
    let reviewer = GameReviewer(builder: builder, movetimeMs: 200)
    let analyzer = LabAnalyzer(engine: engine)
    var reviewed: [GameRecord] = []
    for record in records {
        let result = await reviewer.review(record, with: analyzer)
        reviewed.append(result)
        print("\n\(result.description) (\(result.playerSide.rawValue), \(result.result.rawValue)), accuracy \(result.accuracy.map { "\(Int($0))%" } ?? "-")")
        for move in result.playerMoves {
            let time = move.thinkSeconds.map { String(format: "%5.1fs", $0) } ?? "    -"
            let best = move.bestSAN.map { $0 == move.san ? "" : " best \($0)" } ?? ""
            print("  \((move.ply + 1) / 2). \(move.san.padding(toLength: 7, withPad: " ", startingAt: 0)) \(time)  \(move.quality?.title ?? "-")\(best) \(move.themes.joined(separator: ","))")
        }
    }
    print("\nThemes: \(LessonBuilder.themeCounts(reviewed).map { "\($0.theme) \($0.count)" }.joined(separator: ", "))")
    print("\n=== Lessons ===")
    for lesson in LessonBuilder.lessons(from: reviewed, opponentRating: 800, notation: true) {
        print("\n[\(lesson.kind.rawValue)] \(lesson.title)\n  \(lesson.summary)\n  Intro: \(lesson.intro)")
        if !lesson.solutionUCIs.isEmpty { print("  Solutions: \(lesson.solutionUCIs.joined(separator: " ")); explanation: \(lesson.explanation ?? "")") }
        if !lesson.lineUCIs.isEmpty { print("  Line: \(lesson.lineUCIs.joined(separator: " "))") }
        if let rating = lesson.opponentRating { print("  Opponent \(rating), focus \(lesson.focus ?? "-")") }
    }
}

/// Checks every curriculum lesson with the engine: mate puzzles must be a forced mate in the stated number of
/// moves starting with a listed move, and other answers must be among the engine's good moves.
func verifyCurriculum(engine: UCIEngine) async {
    guard let lessons = try? Curriculum.loadBundled() else {
        print("Could not load the curriculum")
        return
    }
    _ = verifyLessons(lessons, engine: engine)
}

/// Checks every example of `lessons` and returns how many failed.
func verifyLessons(_ lessons: [Lesson], engine: UCIEngine) -> Int {
    var failures = 0
    let examples = lessons.flatMap { lesson in (0..<lesson.exampleCount).map { lesson.example($0) } }
    for lesson in examples {
        let label = "\(lesson.id)#\(lesson.exampleIndex + 1)"
        guard let fen = lesson.fen, let snapshot = Snapshot(fen: fen) else { continue }
        if snapshot.isInCheck(snapshot.sideToMove.opponent) {
            failures += 1
            print("FAIL \(label): illegal position, the side not to move is in check")
            continue
        }
        if let illegal = lesson.solutionUCIs.first(where: { snapshot.applying(uci: $0) == nil || SANFormatter.san(for: $0, from: fen) == nil }) {
            failures += 1
            print("FAIL \(label): the answer \(illegal) is not a legal move")
            continue
        }
        engine.send("ucinewgame")
        engine.send("isready")
        _ = engine.read(until: "readyok")
        let search = engine.search(fen: fen, multiPV: 6, movetime: 2000)
        let analysis = EngineAnalysis(fen: fen, lines: search.lines)
        let good = Set(GameReviewer.goodMoves(in: analysis))
        let top = search.lines.map { "\(SANFormatter.san(for: $0.moves.first ?? "", from: fen) ?? "?") \($0.score.shortDescription)" }.joined(separator: ", ")
        var ok: Bool
        var reason = ""
        if let mateIn = lesson.mateIn {
            let mating = search.lines.filter { if case .mate(let n) = $0.score { return n > 0 && n <= mateIn } else { return false } }
            ok = mating.contains { lesson.solutionUCIs.contains($0.moves.first ?? "") }
            if !ok { reason = "no listed move mates in \(mateIn)" }
        } else {
            let bestChance = search.lines.first.map { WinProbability.forSideToMove($0.score) } ?? 0
            let clearlyWinning = Set(search.lines.filter { bestChance >= 85 && WinProbability.forSideToMove($0.score) >= 85 }.compactMap(\.moves.first))
            ok = lesson.solutionUCIs.allSatisfy { good.contains($0) || clearlyWinning.contains($0) || search.lines.first?.moves.first == $0 }
            if !ok { reason = "a listed answer is not among the good moves" }
            if case .mate(let moves)? = search.lines.first?.score, moves > 0, moves <= 3,
               let mating = search.lines.first?.moves.first, !lesson.solutionUCIs.contains(mating) {
                ok = false
                reason = "the position has a mate in \(moves) that the lesson doesn't teach"
            }
        }
        if !ok { failures += 1 }
        print("\(ok ? "ok  " : "FAIL") \(label): answer \(lesson.solutionUCIs.joined(separator: "/")); engine \(top) \(reason)")
    }
    print("\(examples.count - failures) of \(examples.count) examples in \(lessons.count) lessons verified")
    return failures
}
