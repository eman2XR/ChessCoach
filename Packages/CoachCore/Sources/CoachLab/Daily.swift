import CoachCore
import Foundation

/// Reviews the games in a PGN file from `user`'s side and writes a report of every mistake and blunder: the
/// position, the move played and how long it took, the better moves, what goes wrong after the move played, and
/// the same in the coach's words. Games already in the cache are not reviewed again.
func writeMistakesReport(pgnPath: String, user: String, limit: Int, cachePath: String, outPath: String, engine: UCIEngine, builder: MomentBuilder) async {
    guard let text = try? String(contentsOfFile: pgnPath, encoding: .utf8) else {
        print("Could not read \(pgnPath)")
        return
    }
    var cache: [String: GameRecord] = [:]
    if let data = FileManager.default.contents(atPath: cachePath),
       let stored = try? JSONDecoder().decode([GameRecord].self, from: data) {
        for record in stored where record.reviewVersion == GameReviewer.version { cache[record.id] = record }
    }
    let records = Array(PGNParser.parse(text).compactMap { GameRecord.fromPGN($0, username: user) }.sorted { $0.date < $1.date }.suffix(limit))
    let reviewer = GameReviewer(builder: builder, movetimeMs: 250)
    let analyzer = LabAnalyzer(engine: engine)
    var reviewed: [GameRecord] = []
    for record in records {
        if let known = cache[record.id] {
            reviewed.append(known)
            continue
        }
        print("Reviewing \(record.description)")
        let result = await reviewer.review(record, with: analyzer)
        cache[record.id] = result
        reviewed.append(result)
        if let data = try? JSONEncoder().encode(Array(cache.values)) { FileManager.default.createFile(atPath: cachePath, contents: data) }
    }

    let describer = BriefBuilder(notation: true)
    var games: [[String: Any]] = []
    var mistakes: [[String: Any]] = []
    for record in reviewed {
        let timeClass = TimeClass(timeControl: record.timeControl)
        games.append([
            "id": record.id, "date": ISO8601DateFormatter().string(from: record.date), "opponent": record.opponentName,
            "opponentRating": record.opponentRating ?? 0, "playerRating": record.playerRating ?? 0,
            "side": record.playerSide.rawValue, "result": record.result.rawValue, "timeClass": timeClass.rawValue,
            "timeControl": record.timeControl ?? "", "opening": record.openingName ?? "",
            "accuracy": record.accuracy.map { Int($0.rounded()) } ?? -1,
        ])
        for move in record.playerMoves where (move.quality?.severity ?? 0) >= MoveQuality.mistake.severity {
            var entry: [String: Any] = [
                "game": record.id, "opponent": record.opponentName, "timeClass": timeClass.rawValue,
                "date": ISO8601DateFormatter().string(from: record.date), "moveNumber": (move.ply + 1) / 2, "ply": move.ply,
                "side": record.playerSide.rawValue, "fen": move.fenBefore, "played": move.san, "playedUCI": move.uci,
                "quality": move.quality?.rawValue ?? "", "loss": Int((move.loss ?? 0).rounded()), "themes": move.themes,
                "phase": move.phase?.rawValue ?? "", "thinkSeconds": move.thinkSeconds ?? -1,
                "best": move.bestSAN ?? "", "bestUCI": move.bestUCI ?? "", "goodUCIs": move.goodUCIs,
            ]
            let before = engine.search(fen: move.fenBefore, multiPV: 3, movetime: 800)
            entry["topLines"] = before.lines.map { line in
                "\(SANFormatter.san(for: Array(line.moves.prefix(6)), from: move.fenBefore).joined(separator: " ")) (\(line.score.shortDescription))"
            }
            if let best = before.lines.first, let story = LineStoryteller.story(fen: move.fenBefore, uci: best.moves, score: best.score),
               let words = describer.explanation(of: story, from: move.fenBefore, student: record.playerSide) {
                entry["bestInWords"] = words
            }
            if let after = Snapshot(fen: move.fenBefore)?.applying(uci: move.uci)?.fen {
                let reply = engine.search(fen: after, multiPV: 1, movetime: 800)
                if let line = reply.lines.first {
                    entry["refutation"] = "\(SANFormatter.san(for: Array(line.moves.prefix(6)), from: after).joined(separator: " ")) (\(line.score.negated.shortDescription) for the student)"
                    if let story = LineStoryteller.story(fen: after, uci: line.moves, score: line.score),
                       let words = describer.explanation(ofReply: story, to: move.uci, before: move.fenBefore, student: record.playerSide) {
                        entry["refutationInWords"] = words
                    }
                }
            }
            mistakes.append(entry)
        }
    }
    let report: [String: Any] = [
        "user": user, "games": games, "mistakes": mistakes,
        "themeCounts": LessonBuilder.themeCounts(reviewed).map { ["theme": $0.theme, "count": $0.count] },
    ]
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
        FileManager.default.createFile(atPath: outPath, contents: data)
    }
    print("Wrote \(mistakes.count) mistakes from \(reviewed.count) games to \(outPath)")
}

/// Checks a lesson file in the daily format with the same rules as the curriculum. Returns the number of failures.
func verifyLessonFile(_ path: String, engine: UCIEngine) -> Int {
    guard let data = FileManager.default.contents(atPath: path) else {
        print("Could not read \(path)")
        return 1
    }
    do {
        guard let lesson = try Curriculum.dailyLesson(from: data) else {
            print("FAIL: the first position is not a valid FEN")
            return 1
        }
        print("Lesson \(lesson.id): \(lesson.title), \(lesson.exampleCount) examples")
        return verifyLessons([lesson], engine: engine)
    } catch {
        print("FAIL: \(error)")
        return 1
    }
}
