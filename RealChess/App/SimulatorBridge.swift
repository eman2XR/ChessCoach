#if DEBUG && targetEnvironment(simulator)
import CoachCore
import Foundation

/// For testing in the simulator, where pieces can't be picked up: plays moves written to a file on the Mac, and
/// writes the state of the game and the coach as text beside it, so a test can follow along without reading the
/// board from screenshots. Compiled only into simulator debug builds.
@MainActor
enum SimulatorBridge {
    static let folder = URL(fileURLWithPath: "/tmp/realchess-sim", isDirectory: true)
    private static var started = false

    static func start(model: AppModel) {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let inbox = folder.appendingPathComponent("move.txt")
        let typed = folder.appendingPathComponent("type.txt")
        let pressed = folder.appendingPathComponent("press.txt")
        let finished = folder.appendingPathComponent("finish.txt")
        let milestone = folder.appendingPathComponent("milestone.txt")
        let stateFile = folder.appendingPathComponent("state.txt")
        Task { @MainActor in
            var lastState = ""
            while true {
                try? await Task.sleep(for: .milliseconds(400))
                if let text = try? String(contentsOf: inbox, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: inbox)
                    let uci = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !model.game.isPlayerTurn {
                        try? "not your turn: \(uci)".write(to: folder.appendingPathComponent("move-result.txt"), atomically: true, encoding: .utf8)
                    } else if GameSession.appliedMove(uci, from: model.game.fen) == nil {
                        try? "illegal: \(uci) in \(model.game.fen)".write(to: folder.appendingPathComponent("move-result.txt"), atomically: true, encoding: .utf8)
                    } else {
                        try? "played: \(uci)".write(to: folder.appendingPathComponent("move-result.txt"), atomically: true, encoding: .utf8)
                        Task { await model.playerMoved(uci: uci) }
                    }
                }
                // Typing in the simulator's text fields doesn't reach a field on the board, so it comes this way.
                if let text = try? String(contentsOf: typed, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: typed)
                    if model.welcomeStep == .goals { model.goalText = text } else { model.usernameDraft = text }
                }
                // Taps don't reach the panel in the board's volume in the simulator, so its buttons are pressed
                // by name, with the same rules for when each is enabled.
                if let label = try? String(contentsOf: pressed, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: pressed)
                    let result = press(label.trimmingCharacters(in: .whitespacesAndNewlines), model: model)
                    try? result.write(to: folder.appendingPathComponent("press-result.txt"), atomically: true, encoding: .utf8)
                }
                // Writes what a spoken question would be told about the position, without asking it.
                if FileManager.default.fileExists(atPath: folder.appendingPathComponent("askcontext.txt").path) {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent("askcontext.txt"))
                    Task {
                        let context = await model.liveAskContext()
                        try? context.write(to: folder.appendingPathComponent("askcontext-result.txt"), atomically: true, encoding: .utf8)
                    }
                }
                // Starts a lesson by its id: a game review ("review-<game id>") or a daily lesson.
                if let text = try? String(contentsOf: folder.appendingPathComponent("lesson.txt"), encoding: .utf8) {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent("lesson.txt"))
                    let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    var lesson: Lesson?
                    if id == "endgame" {
                        lesson = PracticeGame.endgame(from: model.library.records, rating: model.currentOpponentRating)
                    } else if id.hasPrefix("review-") {
                        let gameID = String(id.dropFirst("review-".count))
                        lesson = model.library.records.first { $0.id == gameID }.flatMap { GameReview.lesson(for: $0) }
                    } else {
                        lesson = model.dailyLessons.available.first { $0.lesson.id == id || $0.entry.id == id }?.lesson
                    }
                    let result = lesson.map { "started: \($0.title)" } ?? "no lesson \(id)"
                    try? result.write(to: folder.appendingPathComponent("lesson-result.txt"), atomically: true, encoding: .utf8)
                    if let lesson { Task { await model.startLesson(lesson) } }
                }
                // Ends the current game with a result, as if it had been played out, to test what follows a game.
                if let text = try? String(contentsOf: finished, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: finished)
                    if let result = GameRecord.Result(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        Task { await model.simulatorFinish(result) }
                    }
                }
                // Awards a rating milestone, as if chess.com showed one, to test the plaque and what it unlocks.
                if let text = try? String(contentsOf: milestone, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: milestone)
                    let rating = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1200
                    model.award(Trophy.forMilestone(RatingMilestone(timeClass: .blitz, rating: rating)),
                                news: "You crossed \(rating) in blitz on chess.com. Well done.")
                }
                let state = describe(model)
                if state != lastState {
                    try? state.write(to: stateFile, atomically: true, encoding: .utf8)
                    lastState = state
                }
            }
        }
    }

    /// The buttons on the coach panel and in its More menu.
    static let panelButtons = ["Study my games", "I don't play on chess.com", "Skip for now", "Continue", "Let's start", "Hint", "Undo", "New",
                               "Replay the last move", "Show answer", "Next example", "Next lesson", "Play on", "End lesson", "Next",
                               "Today, lessons and settings", "Resign this game", "Play the next tournament round"] + AppModel.welcomeGoals.map(\.title)

    private static func press(_ label: String, model: AppModel) -> String {
        func run(_ enabled: Bool, _ work: @escaping @MainActor () async -> Void) -> String {
            guard enabled else { return "the \(label) button is disabled right now" }
            Task { await work() }
            return "pressed \(label)"
        }
        let solvedOrShown = model.lessonPhase == .solved || model.lessonPhase == .revealed
        switch label {
        case "Study my games":
            guard model.welcomeStep != nil else { return "there is no welcome card on the panel" }
            return run(!model.usernameDraft.trimmingCharacters(in: .whitespaces).isEmpty && model.welcomeStep != .checking) {
                await model.welcomeWithChessCom(model.usernameDraft)
            }
        case "I don't play on chess.com":
            guard model.welcomeStep != nil else { return "there is no welcome card on the panel" }
            return run(model.welcomeStep != .checking) { await model.welcomeAsBeginner() }
        case "Skip for now": return run(model.welcomeStep == .studying) { await model.skipStudying() }
        case "Continue":
            if case .overview = model.welcomeStep { return run(true) { await model.askGoals() } }
            return "there is no Continue button on the panel"
        case "Let's start": return run(model.welcomeStep == .goals) { await model.finishGoals() }
        case let title where AppModel.welcomeGoals.contains { $0.title == title }:
            guard model.welcomeStep == .goals, let goal = AppModel.welcomeGoals.first(where: { $0.title == title }) else {
                return "the goals aren't on the panel"
            }
            if model.chosenGoals.contains(goal.id) { model.chosenGoals.remove(goal.id) } else { model.chosenGoals.insert(goal.id) }
            return "\(model.chosenGoals.contains(goal.id) ? "chose" : "unchose") \(title)"
        case "Hint": return run(model.canPlayerMove) { await model.requestHint() }
        case "Undo":
            if model.isExploring { return run(model.canUndoExplore) { model.undoExplore() } }
            return run(model.canTakeBack) { await model.takeBack() }
        case "Explore": return run(model.canExplore) { await model.startExploring() }
        case "Reset": return run(model.isExploring) { model.resetExplore() }
        case "Done": return run(model.isExploring) { model.finishExploring() }
        case "New": return run(!model.isReplaying && model.welcomeStep == nil) { await model.startNewGame() }
        case "Replay the last move": return run(model.canReplay) { await model.replayLastMove() }
        case "Show answer":
            return run(model.activeLesson != nil && model.lessonPhase == .solving) { await model.revealLessonAnswer() }
        case "Next example", "Next lesson":
            if model.activeLesson == nil, model.pausedLesson != nil { return run(true) { await model.resumeLesson() } }
            return run(model.activeLesson != nil && solvedOrShown) { await model.nextLesson() }
        case "Play on": return run(model.activeLesson != nil && solvedOrShown) { await model.playOnFromLesson() }
        case "End lesson": return run(model.activeLesson != nil) { await model.endLesson() }
        case "Next": return run(model.pausedLesson != nil && model.activeLesson == nil) { await model.resumeLesson() }
        case "Play the next tournament round":
            // The Play button on the Today tab, which can be out of reach of simulator taps.
            return run(model.nextRival != nil) { await model.playTournamentRound() }
        case "Resign this game":
            return run(model.canResign) { await model.resign() }
        case "Today, lessons and settings":
            model.menuRequested += 1
            return "opened the main window"
        default:
            return "the panel has no button called \(label)"
        }
    }

    private static func describe(_ model: AppModel) -> String {
        let game = model.game
        var lines = [
            "fen: \(game.fen)",
            "you play: \(game.playerSide == .white ? "white" : "black")",
            "to move: \(game.sideToMove == .white ? "white" : "black")\(game.isPlayerTurn ? " (your turn)" : "")",
            "can move now: \(model.canPlayerMove)",
            "moves: \(game.moves.map(\.san).joined(separator: " "))",
            "level: \(model.levelTitle)",
        ]
        if let outcome = game.outcome { lines.append("game over: \(outcome.summary(for: game.playerSide))") }
        if let step = model.welcomeStep { lines.append("welcome: \(step)") }
        if model.welcomeStep == .goals {
            lines.append("goals chosen: \(AppModel.welcomeGoals.filter { model.chosenGoals.contains($0.id) }.map(\.title)), own words: \(model.goalText)")
        }
        if let lesson = model.activeLesson {
            lines.append("lesson: \(lesson.title), \(lesson.exampleIndex + 1) of \(lesson.exampleCount), phase \(model.lessonPhase)")
            lines.append("lesson intro: \(lesson.intro)")
        }
        if let status = model.statusMessage { lines.append("status: \(status)") }
        if let rival = model.currentRival { lines.append("playing: \(rival.fullName), \(model.rivalRating(rival)) Elo") }
        if let tournament = model.tournament {
            let table = tournament.standings().map { "\($0.entrant.name) \($0.points)" }.joined(separator: ", ")
            lines.append("tournament \(tournament.weekID): round \(tournament.currentRound), \(tournament.isFinished ? "finished" : "next: \(model.nextRival?.name ?? "none")"); \(table)")
        }
        let trophies = model.study.state.trophies.map(\.title)
        if !trophies.isEmpty { lines.append("trophies: \(trophies.joined(separator: ", "))") }
        if !model.pendingNews.isEmpty { lines.append("news: \(model.pendingNews.joined(separator: " | "))") }
        let said = model.coach.lines.suffix(4).map { "  \($0.source == "You" ? "you" : "coach"): \($0.text)" }
        if !said.isEmpty { lines.append("coach said, latest last:") ; lines += said }
        return lines.joined(separator: "\n") + "\n"
    }
}
#endif
