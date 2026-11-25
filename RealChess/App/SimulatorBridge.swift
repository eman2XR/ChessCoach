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
        let stateFile = folder.appendingPathComponent("state.txt")
        Task { @MainActor in
            var lastState = ""
            while true {
                try? await Task.sleep(for: .milliseconds(400))
                if let text = try? String(contentsOf: inbox, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: inbox)
                    let uci = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if GameSession.appliedMove(uci, from: model.game.fen) == nil {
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
                               "Today, lessons and settings"] + AppModel.welcomeGoals.map(\.title)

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
        case "Undo": return run(model.canTakeBack) { await model.takeBack() }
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
        let said = model.coach.lines.suffix(4).map { "  \($0.source == "You" ? "you" : "coach"): \($0.text)" }
        if !said.isEmpty { lines.append("coach said, latest last:") ; lines += said }
        return lines.joined(separator: "\n") + "\n"
    }
}
#endif
