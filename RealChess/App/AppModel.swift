import ChessKit
import CoachCore
import Foundation
import Observation
import os
import RealityKit
import SwiftUI

/// A piece the player is holding.
struct PieceDrag {
    let entity: Entity
    let from: Int
    let grabOffset: SIMD3<Float>
    let targets: Set<Int>
}

/// A plain-text record of the moves and the coach's lines in Application Support, which can be copied off the device.
/// It holds everything said, so it is written only with the developer's tools on, and it is kept to a few megabytes.
struct GameLog {
    @MainActor static var isEnabled = false
    private static let limit: UInt64 = 4_000_000

    private let url: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("RealChess", isDirectory: true)
        .appendingPathComponent("game-log.txt")

    @MainActor func append(_ line: String) {
        #if DEBUG
        GeminiSpeech.record("LOG \(line)")
        #endif
        guard Self.isEnabled, let url else { return }
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        let data = Data("\(stamp) \(line)\n".utf8)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.write(contentsOf: data)
            try? handle.close()
            // Past the limit, the older half is dropped.
            if size > Self.limit, let all = try? Data(contentsOf: url) {
                try? all.suffix(Int(Self.limit / 2)).write(to: url, options: .atomic)
            }
        } else {
            try? data.write(to: url)
        }
    }
}

/// An analysis together with the number of lines it was searched for.
struct CachedAnalysis {
    let analysis: EngineAnalysis
    let multiPV: Int
}

/// Runs the training game: the player's moves, the engine opponent, analysis, and the coach.
@MainActor
@Observable
final class AppModel {
    static let mainWindowID = "main"
    static let boardWindowID = "board"
    /// Size of the board volume in meters: room for the board, captured pieces on both sides, and the coach panel
    /// behind the board. The board sits on the floor of the volume.
    static let volumeSize: SIMD3<Double> = [0.92, 0.6, 0.82]
    /// Where the board's center sits in the volume: near the front face, so a seated player's head stays outside
    /// the volume while their hands reach in, with the coach panel filling the space behind the board.
    static let boardCenter: SIMD3<Float> = [0, -Float(volumeSize.y) / 2 + 0.003, Float(volumeSize.z) / 2 - BoardGeometry.boardWidth / 2 - 0.03]

    /// The volume's size and where the board's center sits in it, for a board scaled by `scale` and tilted toward
    /// the player by `tilt` radians around its near edge. The volume grows so the raised far edge and the coach
    /// panel behind it still fit.
    static func layout(scale: Float, tilt: Float) -> (volume: SIMD3<Double>, center: SIMD3<Float>) {
        let width = BoardGeometry.boardWidth * scale
        // Room for the steepest tilt, so changing the tilt never has to resize the volume.
        let rise = width * sin(maxTilt)
        let volume = SIMD3<Double>(
            max(0.62, volumeSize.x * Double(scale)),
            volumeSize.y + Double(rise),
            Double(width * cos(tilt)) + volumeSize.z - Double(BoardGeometry.boardWidth)
        )
        let center: SIMD3<Float> = [0, -Float(volume.y) / 2 + 0.003, Float(volume.z) / 2 - width / 2 - 0.03]
        return (volume, center)
    }

    /// The board scale that fits a volume of `volume` meters at `tilt` radians: the inverse of `layout`, limited
    /// by both the width and the depth so the board and the panel behind it stay inside.
    static func scale(fitting volume: SIMD3<Double>, tilt: Float) -> Float {
        let board = Double(BoardGeometry.boardWidth)
        let byWidth = volume.x / volumeSize.x
        let byDepth = (volume.z - (volumeSize.z - board)) / (board * Double(cos(tilt)))
        let byHeight = tilt > 0.01 ? (volume.y - volumeSize.y) / (board * Double(sin(tilt))) : .infinity
        return Float(min(1.6, max(0.4, min(byWidth, byDepth, byHeight))))
    }

    /// The steepest tilt the settings offer, in radians.
    static let maxTilt: Float = 35 * .pi / 180

    /// The board volume's size at the scale and tilt last used.
    var boardVolume: SIMD3<Double> {
        Self.layout(scale: Float(settings.boardScale), tilt: Float(settings.boardTilt) * .pi / 180).volume
    }

    /// Applies the board size and tilt from the settings to the board scene.
    func applyBoardStand() {
        boardScene.setStand(scale: Float(settings.boardScale), tilt: Float(settings.boardTilt) * .pi / 180)
    }

    /// Launch arguments that set up a position for screenshots and testing.
    enum LaunchOption {
        /// Opens the board alone, without the settings window.
        static let openBoard = "RealChessOpenBoard"
        static let demoMoves = "RealChessDemoMoves"
        /// A square to pick up, optionally followed by the square to hold it over, such as g1f3.
        static let demoPickup = "RealChessDemoPickup"
        static let demoReplay = "RealChessDemoReplay"
        /// A move for the player to make through the normal game flow after the setup, in engine notation.
        static let demoPlayerMove = "RealChessDemoPlayerMove"
        /// Imports this many recent chess.com games at launch.
        static let demoImport = "RealChessDemoImport"
        /// Starts the open lesson at this index once lessons exist.
        static let demoLesson = "RealChessDemoLesson"
        /// Plays the started lesson's answer, to check what the coach says about it.
        static let demoSolve = "RealChessDemoSolve"
    }

    private(set) var boardOpen = false
    private(set) var isBusy = false
    private(set) var isReplaying = false
    /// True while the board briefly shows a better move.
    private(set) var isPreviewing = false
    private(set) var statusMessage: String?
    private(set) var currentOpening: OpeningInfo?
    /// How each of the player's moves this game compares with Stockfish's top choices.
    private(set) var reviews: [MoveReview] = []
    /// Stockfish's rating of each of the coach's moves this game.
    private(set) var coachReviews: [MoveReview] = []
    /// The coach's move that left a chance on purpose, whose rating waits until the student replies.
    private(set) var heldCoachRatingPly: Int?

    var gameAccuracy: Double? { MoveReviewer.accuracy(of: reviews) }

    /// Where the player is in a drill or an opening repair.
    enum LessonPhase: Equatable {
        case none
        /// Playing the moves of the player's own game up to the key position.
        case following
        /// Looking for the better move.
        case solving
        case solved
        /// The answer was shown after several tries.
        case revealed
    }

    let library = GameLibrary()
    let dailyLessons = DailyLessonStore()
    /// The player's spoken questions and the coach's answers, uploaded for the daily lesson run.
    let questionLog = QuestionLog()
    /// The coach's memory of the student.
    let notebookStore = NotebookStore()
    /// Trophies, the week's tournament, milestones and the season goal.
    let study = StudyStore()
    /// Positions the player saved to look at again, with their notes.
    let savedPositions = SavedPositionStore()
    /// The tournament rival the current game is against, if any.
    var currentRival: Rival?
    /// The rival the next game will be against, picked from the tournament.
    @ObservationIgnored var pendingRival: Rival?
    /// News for the start of the next game or activity: a milestone, a new pattern, a tournament result.
    var pendingNews: [String] = []
    /// The player resigned the current game.
    private(set) var resigned = false
    /// Set once the launch has been steered to the board.
    @ObservationIgnored var launchHandled = false
    let reports = ReportStore()
    /// True while the player is describing a problem out loud for a report.
    private(set) var isRecordingReport = false
    private(set) var activeLesson: Lesson?
    private(set) var lessonPhase: LessonPhase = .none
    /// A lesson being got ready, shown as a loading card until its position is on the board: its title, and for a
    /// game review, how many of its moments have been checked.
    struct LessonLoading: Equatable {
        var title: String
        var checked = 0
        var total = 0
    }
    private(set) var lessonLoading: LessonLoading?
    /// About how long a lesson of several positions should take; it stops after the position that runs past it.
    static let lessonTimeBudget: TimeInterval = 5 * 60
    /// The lesson the clock below belongs to, and when its first position was set up.
    @ObservationIgnored private var lessonTimerID: String?
    @ObservationIgnored private var lessonStartedAt: Date?
    /// Time spent exploring or asking questions, which the player chose to spend, so it doesn't count toward the
    /// lesson's time budget; and when the current pause began.
    @ObservationIgnored private var lessonPausedTotal: TimeInterval = 0
    @ObservationIgnored private var lessonPausedSince: Date?
    /// Where lessons stopped at their time budget carry on next time, by lesson.
    private static let lessonStopsKey = "lessonsStoppedForTime"
    /// How long the lesson took, set once it is finished, for the time shown at the end.
    private(set) var lessonDuration: TimeInterval?
    /// True when the lesson was stopped at its time budget with positions left.
    private(set) var lessonWrappedUp = false
    /// Whether Next goes to another position of this lesson; not once it has been wrapped up for time.
    var lessonHasNextPosition: Bool { (activeLesson ?? pausedLesson)?.hasNextExample == true && !lessonWrappedUp }

    /// The opponent's strength for the current game.
    var currentOpponentRating: Int {
        ratingOverride ?? (settings.adaptiveOpponent ? settings.adaptiveRating : settings.opponentElo)
    }

    let settings = CoachSettings()
    let game = GameSession()
    let coach: CoachSession
    @ObservationIgnored let boardScene = BoardScene()

    @ObservationIgnored private let engine = EngineService()
    @ObservationIgnored private let profileStore = ProfileStore()
    @ObservationIgnored private var builder = MomentBuilder(book: nil, knowledge: .empty)
    @ObservationIgnored private var analysisCache: [String: CachedAnalysis] = [:]
    @ObservationIgnored private var threatCache: [String: EngineAnalysis] = [:]
    @ObservationIgnored private var hintLevels: [String: Int] = [:]
    @ObservationIgnored private var priorThreatUCI: String?
    @ObservationIgnored private var drag: PieceDrag?
    /// True while the player holds a piece.
    var isHoldingPiece: Bool { drag != nil }
    @ObservationIgnored private(set) var gameStarted = false
    @ObservationIgnored private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "App")
    @ObservationIgnored let gameLog = GameLog()
    @ObservationIgnored private var lessonAttempts = 0
    /// Whether the coach helped with the current lesson position: a hint, an answer to a question, or the answer
    /// shown. Then finding the move isn't praised as the student's own.
    @ObservationIgnored private var lessonHelped = false
    /// Whether the student asked for a hint or a question during this turn of a game; then the move they play
    /// isn't praised.
    @ObservationIgnored private var helpedThisTurn = false
    @ObservationIgnored private var lessonLineIndex = 0
    /// Moves left to mate in a checkmate puzzle.
    @ObservationIgnored private var lessonMatesLeft = 0
    /// Where the player is in a lesson whose answer is a line of moves (yours, the reply, yours again).
    @ObservationIgnored private var lessonLineStep = 0

    /// The move the current lesson position wants: the next one of a line, or the single answer.
    private var currentLessonAnswer: String? {
        guard let line = activeLesson?.solutionUCIs, !line.isEmpty else { return nil }
        return line[min(lessonLineStep, line.count - 1)]
    }
    /// A game review without the moments where the move from the game still left the player clearly winning: the
    /// review flags them from a quick look during the game, but there is nothing to find in them.
    private func withoutStillWinningMoments(_ lesson: Lesson) async -> Lesson {
        guard lesson.category == "review", lesson.exampleIndex == 0, lesson.examples.count > 1 else { return lesson }
        var keep: [Int] = []
        lessonLoading?.total = lesson.examples.count
        for (index, example) in lesson.examples.enumerated() {
            lessonLoading?.checked = index
            guard let san = example.playedSAN, let uci = GameSession.uci(forSAN: san, from: example.fen),
                  let after = GameSession.appliedMove(uci, from: example.fen)?.fenAfter,
                  let reply = await analysis(of: after, multiPV: 1)?.best else {
                keep.append(index)
                continue
            }
            // The score is for the opponent, who moves next.
            let chance = 100 - WinProbability.forSideToMove(reply.score)
            let bestChance = await analysis(of: example.fen, multiPV: 1)?.best.map { WinProbability.forSideToMove($0.score) } ?? 100
            #if DEBUG
            GeminiSpeech.record("Review check: \(san) leaves the player \(Int(chance))% to win, the best move \(Int(bestChance))%")
            #endif
            // Still clearly winning, or winning and about as good as the best move: nothing to find.
            if chance >= 85 || (chance >= 70 && bestChance - chance < 6) {
                gameLog.append("Review: left out \(san) at move \(example.fen.split(separator: " ").last ?? ""), which still left the player clearly winning")
            } else {
                keep.append(index)
            }
        }
        return keep.isEmpty ? lesson : lesson.keepingExamples(at: keep)
    }

    /// The built-in lessons: checkmate patterns, tactics, endgames and strategy.
    let curriculum: [Lesson] = (try? Curriculum.loadBundled()) ?? []
    @ObservationIgnored private var ratingOverride: Int?
    @ObservationIgnored private var turnStartedAt: Date?
    @ObservationIgnored private var thinkTimes: [Int: Double] = [:]
    @ObservationIgnored private var moveThemes: [Int: [String]] = [:]
    @ObservationIgnored private var moveGoodUCIs: [Int: [String]] = [:]
    @ObservationIgnored private var gameSaved = false
    @ObservationIgnored private var gameStartedAt = Date.now
    /// What the coach pointed at for the current moment, before squares named while speaking are added.
    @ObservationIgnored private var shownGuidance: CoachGuidance?
    /// True when the opponent already thought its last move through out loud.
    @ObservationIgnored private var skipNextOpponentComment = false
    /// What the opponent's last move did, for the conversation coach, who plays the opponent.
    @ObservationIgnored private var lastOpponentFacts: [String: Any] = [:]

    init() {
        coach = CoachSession(settings: settings)
        PieceComponent.registerComponent()
        coach.onGuidanceChange = { [weak self] guidance in
            self?.showGuidance(guidance)
        }
        coach.recentTips = { [weak self] in self?.notebookStore.notebook.recentTips() ?? [] }
        coach.setLevel(rating: playerRating)
        coach.onTip = { [weak self] topic in self?.notebookStore.update { $0.noteTip(topic) } }
        coach.boardContext = { [weak self] in
            guard let self else { return "" }
            return self.boardText(self.game.fen)
        }
        coach.onSquaresMentioned = { [weak self] text in
            self?.highlightSpoken(text)
        }
        coach.onLog = { [weak self] text in self?.gameLog.append(text) }
        coach.currentPly = { [weak self] in self?.game.moves.count ?? 0 }
        // A build without Claude, or a device whose key was removed, falls back to the built-in coach.
        if settings.claudeChoosesMoves, !ClaudeClient.isConfigured { settings.claudeChoosesMoves = false }
        coach.studentIsLosing = { [weak self] in GameStanding.studentIsLost(self?.reviews.last?.playedScore) }
        coach.onShowMove = { [weak self] uci, fen in
            self?.lastShownMove = (fen + uci, .now)
            await self?.showBetterMove(uci, from: fen)
        }
        coach.onLine = { [weak self] line in
            self?.gameLog.append("Coach (\(line.source)): \(line.text)")
        }
        Task { await loadKnowledge() }
        Task { [engine] in _ = await engine.start() }
    }

    var canPlayerMove: Bool { !watching && !isBusy && !isReplaying && !isPreviewing && welcomeStep == nil && !resigned && game.isPlayerTurn }

    @ObservationIgnored private var startingGame = false

    /// A game with moves on the board and not finished, including a practice game from a lesson.
    var gameInProgress: Bool {
        (activeLesson == nil || activeLesson?.kind == .themedGame) && game.outcome == nil && game.moves.count >= 2
    }

    var canTakeBack: Bool { !isBusy && !isReplaying && game.isPlayerTurn && game.moves.count >= 2 }

    var canReplay: Bool { !isBusy && !isReplaying && !isPreviewing && !game.moves.isEmpty }

    /// Whether a better move can be shown now; during the player's turn or while the coach explains a move.
    var canShowMoves: Bool { !watching && !isReplaying && !isPreviewing }

    /// The last move in words and in notation, so the player can connect the two.
    var lastMoveDescription: String? {
        guard let move = game.moves.last else { return nil }
        let who = move.side == game.playerSide ? "You" : "Opponent"
        if let rook = move.rookMove {
            let wing = Squares.file(rook.from) == 7 ? "kingside" : "queenside"
            return "\(who): castled \(wing), written \(move.san)"
        }
        let kind = Snapshot(fen: move.fenBefore)?[move.from]?.kind.rawValue ?? "piece"
        let verb = move.capturedSquare == nil ? "to" : "takes on"
        return "\(who): \(kind) \(Squares.name(move.from)) \(verb) \(Squares.name(move.to)), written \(move.san)"
    }

    /// The last few moves numbered as on a score sheet.
    var recentMovesText: String? {
        let moves = game.moves
        guard !moves.isEmpty else { return nil }
        let start = max(0, moves.count - 6)
        var parts: [String] = []
        for index in start..<moves.count {
            let number = index / 2 + 1
            if index % 2 == 0 {
                parts.append("\(number). \(moves[index].san)")
            } else if index == start {
                parts.append("\(number)... \(moves[index].san)")
            } else {
                parts.append(moves[index].san)
            }
        }
        return parts.joined(separator: " ")
    }

    var studentProfile: StudentProfile {
        _ = profileRevision
        return profileStore.profile
    }

    private(set) var profileRevision = 0

    private func updateProfile(_ change: (inout StudentProfile) -> Void) {
        profileStore.update(change)
        profileRevision += 1
    }

    // MARK: Lifecycle

    private func loadKnowledge() async {
        let loaded = await Task.detached(priority: .utility) { () -> (OpeningBook?, KnowledgeBase) in
            ((try? OpeningBook.loadBundled()), (try? KnowledgeBase.loadBundled()) ?? .empty)
        }.value
        builder = MomentBuilder(book: loaded.0, knowledge: loaded.1)
        knowledge = loaded.1
        if !library.records.isEmpty { rebuildLessons() }
        logger.info("Loaded \(loaded.0?.count ?? 0) opening positions")
    }

    func boardDidAppear() async {
        boardOpen = true
        launchHandled = true
        #if DEBUG && targetEnvironment(simulator)
        SimulatorBridge.start(model: self)
        #endif
        // Games played before the counter existed still count, so the first-game welcome isn't repeated.
        let appGames = library.records.filter { $0.source == .app }.count
        if profileStore.profile.gamesPlayed < appGames {
            updateProfile { profile in
                while profile.gamesPlayed < appGames { profile.recordGameFinished() }
            }
        }
        Task { await startConversationIfEnabled() }
        refreshChessComGamesOnLaunch()
        // A won set can be locked again after starting over.
        if !isUnlocked(settings.chessSet) { settings.chessSet = .marble }
        do {
            try await boardScene.loadAssetsIfNeeded(style: settings.chessSet)
        } catch {
            statusMessage = "The chess set could not be loaded."
            logger.error("Loading the chess set failed: \(error.localizedDescription, privacy: .public)")
            // The loading card gives way, so the problem shows instead of a screen that never finishes.
            boardReady = true
            return
        }
        refreshTournament()
        boardScene.showTrophies(study.state.trophies)
        defer {
            // A lesson notice tapped while the app was starting opens once the start-up activity is in place.
            boardReady = true
            Task { await openTappedLesson() }
        }
        // Lessons published since the last session are fetched before choosing what to open, so a new one isn't
        // passed over for an old lesson left part way through. The wait is short; offline, the cached ones are used.
        if dailyLessons.hasToken {
            await dailyLessons.refresh()
            for _ in 0..<25 where dailyLessons.state == .loading { try? await Task.sleep(for: .milliseconds(200)) }
        }
        if let requested = requestedLesson() {
            boardReady = true
            await startLesson(requested)
        } else if settings.onboarded, hasTappedLesson {
            notebookStore.update { $0.lastOpened = .now }
            boardReady = true
            await openTappedLesson()
        } else if !settings.onboarded, !Self.isDemoLaunch, !gameStarted {
            await beginWelcome()
        } else if gameStarted {
            boardScene.orient(for: game.playerSide)
            boardScene.reset(to: game.placement)
            refreshBoardDecorations()
        } else if UserDefaults.standard.string(forKey: "RealChessDemoTrainer") != nil {
            applyDemoSetupIfRequested()
        } else if !Self.isDemoLaunch, let resume = Self.savedResumePoint(),
                  !library.completedLessonIDs.contains(resume.lesson.id), !hasNewDailyLesson(since: resume) {
            // A lesson left part way through opens again at the position it was on, instead of a new activity.
            notebookStore.update { $0.lastOpened = .now }
            // The saved intro is kept as it was, so carrying on again later doesn't repeat the line.
            var original = resume.lesson.withoutNamedSources()
            while let range = original.intro.range(of: #"^Let's pick up where we left off(: [^.?!]*[.?!]\.?|\.) "#, options: .regularExpression) {
                original.intro.removeSubrange(range)
            }
            // A review saved with an older, longer introduction gets the current one, built again from its game.
            if original.category == "review", original.exampleIndex == 0,
               let record = library.records.first(where: { "review-\($0.id)" == original.id }),
               let fresh = GameReview.lesson(for: record), fresh.fen == original.fen {
                // Moments left out when it first started keep it shorter than a fresh review, so the count is the saved one.
                let plural = { (count: Int) in "\(count) moment\(count == 1 ? "" : "s")" }
                original.intro = fresh.intro.replacingOccurrences(of: plural(fresh.examples.count), with: plural(original.examples.count))
            }
            // Why it was chosen the first time ("Your last loss is still fresh") doesn't fit a lesson carried on later.
            if let range = original.intro.range(of: #"(That loss to|Your game against|Your last loss|Your last game)[^.]*is still fresh, so [^.]*\. "#,
                                                options: .regularExpression) {
                original.intro.removeSubrange(range)
            }
            resumeLesson = original
            var lesson = original
            let title = lesson.title.last.map { ".?!".contains($0) } == true ? lesson.title : lesson.title + "."
            // A review's introduction names the game already, so its title isn't said again.
            lesson.intro = (lesson.category == "review" ? "Let's pick up where we left off. " : "Let's pick up where we left off: \(title) ") + lesson.intro
            gameLog.append("Resuming \(lesson.id) at position \(lesson.exampleIndex + 1)")
            await startLesson(lesson)
        } else if !Self.isDemoLaunch, settings.openToPlan, let top = activities.first {
            // The board opens on the most useful thing to work on, with a word about why.
            let greeting = ([greetingLine(), weeklyRecapLine()].compactMap { $0 } + pendingNews).joined(separator: " ")
            pendingNews = []
            notebookStore.update { $0.lastOpened = .now }
            await startActivity(top, greeting: greeting)
            if UserDefaults.standard.bool(forKey: "RealChessPlanSolve") { Task { await solvePlanForTesting() } }
            if UserDefaults.standard.bool(forKey: "RealChessTestEndLesson") {
                Task {
                    try? await Task.sleep(for: .seconds(12))
                    gameLog.append("Test: ending the lesson")
                    await endLesson()
                }
            }
        } else {
            notebookStore.update { $0.lastOpened = .now }
            await startNewGame()
            applyDemoSetupIfRequested()
        }
    }

    func boardDidDisappear() {
        stopWatching()
        boardOpen = false
        boardReady = false
        coach.conversation.stop()
        coach.stopSpeaking()
    }

    /// Applies the notation and last-move settings to the board.
    func refreshBoardDecorations() {
        coach.conversation.coachSide = game.playerSide.opponent
        boardScene.sounds.isEnabled = settings.soundEffects
        boardScene.sounds.volume = settings.soundVolume
        boardScene.showCoordinates(settings.teachNotation)
        boardScene.showLastMove(settings.highlightLastMove ? game.moves.last : nil)
        refreshCheck()
        refreshEvaluation()
    }

    /// Draws what the coach is saying: an arrow for each move it names ("knight to g5"), green for the player's
    /// moves and red for the opponent's, and a ring around each square it names on its own.
    private func highlightSpoken(_ text: String) {
        guard !watching, settings.coachArrows, !isPreviewing, !isSolvingPuzzle else { return }
        boardScene.clearGuidance()
        shownGuidance = nil
        guard !text.isEmpty else { return }

        let positions = [game.fen, Snapshot(fen: game.fen)?.passingTurn()?.fen,
                         game.moves.last { $0.side == game.playerSide }?.fenBefore,
                         game.moves.last { $0.side != game.playerSide }?.fenBefore].compactMap { $0 }
        var arrows: [GuidanceArrow] = []
        for mention in SpokenMoveParser.mentions(in: text) {
            for fen in positions {
                guard let uci = SpokenMoveParser.resolve(mention, in: fen), let from = Squares.parse(uci.prefix(2)),
                      let side = Snapshot(fen: fen)?[from]?.side else { continue }
                arrows.append(GuidanceArrow(from: from, to: mention.to, role: side == game.playerSide ? .idea : .danger))
                if side == game.playerSide, fen == game.fen {
                    coach.noteAdvice(squares: [from], moves: [uci], ply: game.moves.count)
                }
                break
            }
        }
        let arrowSquares = Set(arrows.flatMap { [$0.from, $0.to] })
        let placement = game.placement
        var seen = Set<Int>()
        // Rings only mark pieces the coach talks about, and only when it isn't already pointing with an arrow; a
        // bare square name is often part of a move that couldn't be drawn, and a ring there would look random.
        let named = arrows.isEmpty ? text.lowercased().matches(of: /\b([a-h][1-8])\b/).compactMap { Squares.parse($0.output.1) }
            .filter { !arrowSquares.contains($0) && placement[$0] != nil && seen.insert($0).inserted } : []
        let marks = named.suffix(3).map { square -> GuidanceMark in
            let role: HighlightRole = switch placement[square]?.side {
            case game.playerSide?: .yours
            case nil: .idea
            default: .target
            }
            return GuidanceMark(square: square, role: role)
        }
        boardScene.showGuidance(CoachGuidance(marks: Array(marks), arrow: nil, moreArrows: Array(arrows.suffix(2))))
    }

    /// Glows red under a king in check.
    private func refreshCheck() {
        guard let snapshot = Snapshot(fen: game.fen) else { return }
        let side = snapshot.sideToMove
        boardScene.showCheck(on: snapshot.isInCheck(side) ? snapshot.kingSquare(of: side) : nil)
    }

    /// Updates the evaluation bar from the cached analysis of the current position, if there is one.
    private func refreshEvaluation() {
        guard settings.showEvaluation else {
            boardScene.showEvaluation(playerChance: nil, label: "", playerSide: game.playerSide)
            return
        }
        let score: EngineScore?
        switch game.outcome {
        case .checkmate(let winner)?: score = .mate(winner == game.playerSide ? 1 : 0)
        case .draw?: score = .centipawns(0)
        case nil:
            score = analysisCache[game.fen]?.analysis.best.map { game.sideToMove == game.playerSide ? $0.score : $0.score.negated }
        }
        guard let score else { return }
        let label: String = switch score {
        case .centipawns(let value): String(format: "%+.1f", Double(value) / 100)
        case .mate(let moves) where moves > 0: game.outcome != nil ? "Mate" : "M\(moves)"
        case .mate(let moves): game.outcome != nil ? "Mate" : "-M\(abs(moves))"
        }
        boardScene.showEvaluation(playerChance: WinProbability.forSideToMove(score), label: label, playerSide: game.playerSide)
    }

    /// Briefly shows a better move from `fen` on the board, then returns to the game.
    func showBetterMove(_ uci: String, from fen: String) async {
        guard canShowMoves, boardOpen, let move = GameSession.appliedMove(uci, from: fen) else { return }
        // Only an arrow: the pieces stay where they are, and a newer tap replaces it.
        shownMoveToken += 1
        let token = shownMoveToken
        boardScene.showGuidance(CoachGuidance(marks: [], arrow: GuidanceArrow(from: move.from, to: move.to, role: .idea)))
        try? await Task.sleep(for: .seconds(3))
        guard token == shownMoveToken else { return }
        boardScene.clearGuidance()
    }

    @ObservationIgnored private var shownMoveToken = 0

    // MARK: Game flow

    func startNewGame() async {
        // A second tap while a game is starting doesn't start another.
        guard !startingGame else { return }
        startingGame = true
        defer { startingGame = false }
        if welcomeStep != nil { finishWelcome() }
        pausedLesson = nil
        if activeLesson?.kind != .themedGame {
            if let lesson = activeLesson { finishLessonEarly(lesson) }
            endLessonState()
        }
        moveOn(to: "A new game is starting.")
        // The level decides the greeting too, such as whether square names are explained.
        coach.setLevel(rating: playerRating)
        currentRival = pendingRival
        pendingRival = nil
        coach.opponentName = currentRival?.name
        if let rival = currentRival { ratingOverride = rivalRating(rival) }
        await CoachSession.$context.withValue(coach.epoch) {
            // The first game after the welcome starts with what the coach found out; a tournament game with who the
            // rival is; otherwise, now and then a free game starts with the habit the student is working on.
            var notes = welcomeNotes + pendingNews
            welcomeNotes = []
            pendingNews = []
            if let rival = currentRival { notes.append(rivalIntroduction(rival)) }
            if notes.isEmpty, let focus = focusAreas.randomElement(), Double.random(in: 0..<1) < 0.5 {
                notes.append("While we play, keep one thing in mind: \(focus.tip)")
            }
            // Past the beginner stage the start of a game needs no opening reminder.
            if notes.isEmpty, coach.skipBasics { notes.append("Have a good game.") }
            await startGame(side: settings.sidePreference.resolve(), notes: notes)
        }
    }

    private func startGame(side: Side, notes: [String], fen: String? = nil, line: [String] = []) async {
        boardShown = true
        selectedSquare = nil
        boardScene.showSelection(nil)
        coach.setLevel(rating: playerRating)
        resigned = false
        saveGameIfWorthKeeping()
        gameStarted = true
        thinkTimes = [:]
        moveThemes = [:]
        moveGoodUCIs = [:]
        gameSaved = false
        gameStartedAt = .now
        isBusy = true
        analysisCache = [:]
        threatCache = [:]
        hintLevels = [:]
        priorThreatUCI = nil
        currentOpening = nil
        statusMessage = nil
        coach.reset()
        reviews = []
        giftPlies = []
        easyPlies = []
        lastOwnedUp = nil
        coachReviews = []
        coachMoveChoosers = [:]
        heldCoachRatingPly = nil

        // Practice games can start from a position in the student's own games, or follow an opening line first.
        if let fen, game.start(from: fen, playerSide: side) {
            gameLog.append("New game from \(fen). The player has \(side.rawValue).")
        } else {
            game.newGame(playerSide: side)
            gameLog.append("New game. The player has \(side.rawValue).")
        }
        for uci in line where game.play(uci: uci) == nil {
            gameLog.append("Practice line move \(uci) was not legal; the game starts here")
            break
        }
        boardScene.orient(for: side)
        boardScene.reset(to: game.placement)
        refreshBoardDecorations()
        // A new game gets its own board and notes at once, so nothing from a lesson or the last game carries over.
        if coach.conversationOn {
            coach.conversation.addContext("[Board] A new game is on the board. Board now: " + boardText(game.fen), replacing: "student-move")
            coach.conversation.addContext("[Board] No move of yours has been played in this game yet.", replacing: "coach-move")
            coach.conversation.addContext(gameNotesText(), replacing: "notes")
        }

        if let moment = builder.build(MomentInputs(kind: .gameStart, playerSide: side, fen: game.fen, gameFENs: game.fens, lessonNotes: notes), profile: profileStore.profile) {
            Task { await coach.respond(to: moment, ply: 0) }
        }
        if game.sideToMove == side {
            await prepareTurn(after: nil)
        } else {
            await opponentTurn(precomputed: nil)
        }
    }

    func playerMoved(uci: String) async {
        if isExploring {
            await exploreMove(uci)
            return
        }
        await CoachSession.$context.withValue(coach.epoch) {
            if lessonPhase == .following || lessonPhase == .solving || lessonPhase == .revealed {
                await lessonMove(uci: uci)
                return
            }
            guard canPlayerMove, let applied = game.play(uci: uci) else {
                logger.error("Rejected the player's move \(uci, privacy: .public) in \(self.game.fen, privacy: .public)")
                gameLog.append("Rejected the player's move \(uci) in \(game.fen)")
                boardScene.reconcile(with: game.placement)
                return
            }
            isBusy = true
            hintLevels = [:]
            if let started = turnStartedAt { thinkTimes[game.moves.count] = Date.now.timeIntervalSince(started) }
            turnStartedAt = nil
            record(applied, by: "Player")
            // Help asked for this turn means the move isn't praised as the student's own find.
            coach.suppressPraise = helpedThisTurn
            helpedThisTurn = false
            let drift = await boardScene.apply(applied, settling: true, placement: game.placement)
            reportDrift(drift, after: "the player's move")
            boardScene.showLastMove(settings.highlightLastMove ? applied : nil)
            playCheckSound(after: applied)
            refreshCheck()

            let before = await analysis(of: applied.fenBefore, multiPV: 3)
            let terminal = game.outcome?.terminal
            let after = terminal == nil ? await analysis(of: applied.fenAfter, multiPV: 1) : nil
            refreshEvaluation()
            let inputs = MomentInputs(
                kind: .playerMove, playerSide: game.playerSide, fen: applied.fenAfter, fenBefore: applied.fenBefore,
                lastMoveUCI: applied.uci, analysisBefore: before, analysisNow: after, priorThreatUCI: priorThreatUCI,
                terminal: terminal, gameFENs: game.fens, previousOpening: currentOpening, recentCoachLines: coach.recentTexts
            )

            let moment = builder.build(inputs, profile: profileStore.profile)
            if let moment {
                let brief = BriefBuilder.build(from: moment, recentLines: [], notation: settings.teachNotation)
                lastStudentMoveWhy = (game.moves.count, brief.facts + [brief.suggestion.map { "Better was to \($0)." }].compactMap { $0 })
            }
            if let before {
                let assessment = moment?.assessment ?? MoveClassifier.assess(before: before, after: after, playedUCI: applied.uci, terminal: terminal)
                let review = MoveReviewer.review(ply: game.moves.count, assessment: assessment, before: before, after: after, terminal: terminal)
                reviews.append(review)
                moveGoodUCIs[game.moves.count] = GameReviewer.goodMoves(in: before)
                if coach.conversationOn {
                    var note = "[Board] The student played \(review.san) (\(SpokenNotation.speak(san: review.san))), rated \(review.quality.title.lowercased()), \(review.rankDescription.lowercased())."
                    if review.rank != 1, let best = review.options.first { note += " Stockfish preferred \(best.san)." }
                    note += "\nBoard now: " + boardText(applied.fenAfter)
                    coach.conversation.addContext(note, replacing: "student-move")
                    coach.conversation.addContext(gameNotesText(), replacing: "notes")
                }
                logNotesForTesting()
                moveThemes[game.moves.count] = moment?.mistakeThemes ?? []
                gameLog.append("Review: \(review.san) \(review.quality.title), \(review.rankDescription), top: \(review.options.map { "\($0.san) \($0.score.shortDescription)" }.joined(separator: ", "))")
            }

            var commentary: Task<Void, Never>?
            if let moment {
                if !moment.mistakeThemes.isEmpty {
                    updateProfile { $0.record(themes: moment.mistakeThemes, phase: moment.phase) }
                }
                if let opening = moment.opening { currentOpening = opening }
                let ply = game.moves.count
                let slip = coachReviews.last.flatMap { $0.ply == ply - 1 && ($0.quality == .mistake || $0.quality == .blunder) ? $0 : nil }
                if let trap = pendingTrap, trap.ply == ply - 1, slip == nil {
                    // The coach's last move was a trap: explain it now, whether the student fell for it or not.
                    pendingTrap = nil
                    let fell = trap.bait == applied.uci
                    let text = (fell ? "That was the trap: " : "You stayed out of it, but that was a trap: ") + trap.text
                    commentary = Task { await coach.say(text, source: "Claude") }
                } else if settings.coachMode == .claude, !giftPlies.contains(ply - 1), let slip, mayOwnUp(to: slip) {
                    pendingTrap = nil
                    lastOwnedUp = (slip.ply, slip.options.first?.uci)
                    // The coach's last move was a real mistake: once the student has replied, it owns up and teaches from it.
                    let studentReview = reviews.last { $0.ply == ply }
                    commentary = Task {
                        if let text = await coachAdmitsMistake(slip, reply: applied.uci, studentReview: studentReview,
                                                               onPurpose: easyPlies.contains(ply - 1)) {
                            await coach.say(text, source: "Claude")
                        } else {
                            await coach.consider(moment, ply: ply)
                        }
                    }
                } else if game.outcome == nil {
                    // A move that ends the game gets the game-over words instead.
                    commentary = Task { await coach.consider(moment, ply: ply) }
                }
            }

            if game.outcome != nil {
                await commentary?.value
                await finishGame()
                return
            }
            let reply = await engine.chooseMove(fen: game.fen, elo: opponentElo, movetimeMs: opponentThinkTime)
            await commentary?.value
            await opponentTurn(precomputed: reply)
        }
    }

    private func opponentTurn(precomputed: String?) async {
        isBusy = true
        // A new game or lesson may start while the move is being chosen; then this move belongs to the old one.
        let epoch = coach.epoch
        let fenAtStart = game.fen
        var uci = precomputed
        var gift = false
        var trained = false
        // With the option on, Claude picks among Stockfish's candidates and says why, so it knows its own move.
        var claudeSay: String?
        var claudeChose = false
        if let rival = currentRival, let move = await rivalMove(rival) {
            // A tournament rival plays its own style, at its own strength.
            uci = move
            trained = true
        } else if settings.claudeChoosesMoves, let chosen = await claudeChoosesMove() {
            uci = chosen.uci
            // An empty reason means a routine move: the coach just plays it.
            let say = chosen.say.trimmingCharacters(in: .whitespacesAndNewlines)
            claudeSay = say.isEmpty ? nil : say
            claudeChose = true
            trained = true
        }
        // In a practice game the training opponent gets the first say, even over a reply chosen in advance.
        if claudeSay == nil, let theme = activeLesson?.trainerTheme, let move = await trainerMove(theme: theme) {
            uci = move.uci
            gift = move.gift
            trained = true
        }
        if !trained, activeLesson?.startFEN == nil, game.moves.count < 14, Double.random(in: 0..<1) < 0.75,
           let familiar = familiarMove(in: game.fen) {
            // In the opening, play what the student's chess.com opponents play here, so practice matches real games.
            uci = familiar
            gameLog.append("Opening: played \(familiar) as the student's opponents do")
        }
        if uci == nil {
            uci = await engine.chooseMove(fen: game.fen, elo: opponentElo, movetimeMs: opponentThinkTime)
        }
        var playingBest = false
        if playBestNext, let best = await analysis(of: game.fen, multiPV: 1)?.best?.moves.first {
            playBestNext = false
            playingBest = true
            gameLog.append("Best move on request: \(best) instead of \(uci ?? "none")")
            if best != uci { claudeSay = nil; claudeChose = false }
            uci = best
            gift = false
        }
        // Playing at the student's level never means passing up a forced mate: a coach who skips one and then
        // denies it makes no sense.
        if let best = await analysis(of: game.fen, multiPV: 1)?.best, case .mate(let moves) = best.score, moves > 0, moves <= 3,
           let mating = best.moves.first, mating != uci {
            gameLog.append("Mate: played \(mating), mate in \(moves), instead of \(uci ?? "none")")
            uci = mating
            gift = false
            if mating != uci { claudeSay = nil; claudeChose = false }
        }
        var thoughtAloud = false
        if let say = claudeSay {
            // Claude's own reason for the move it chose: the move is played as the coach starts to speak, rather
            // than after the whole explanation.
            Task { await coach.say(say, source: "Claude") }
            try? await Task.sleep(for: .milliseconds(700))
            thoughtAloud = true
            lastThinkAloudPly = game.moves.count
        } else if let uci, !gift, coach.conversationOn, playingBest || shouldThinkAloud(about: uci) {
            // A chance left on purpose isn't talked about, or the coach would give it away.
            await thinkAloud(before: uci, showingBest: playingBest)
            thoughtAloud = true
            lastThinkAloudPly = game.moves.count
        }
        skipNextOpponentComment = thoughtAloud
        leftChanceOnPurpose = gift
        guard coach.epoch == epoch, game.fen == fenAtStart else {
            gameLog.append("Dropped a coach move chosen for a game that has since been replaced")
            return
        }
        guard let uci, let applied = game.play(uci: uci) else {
            logger.error("The engine's move \(uci ?? "none", privacy: .public) was rejected in \(self.game.fen, privacy: .public)")
            gameLog.append("The engine's move \(uci ?? "none") was rejected in \(game.fen)")
            statusMessage = "The engine did not return a legal move."
            isBusy = false
            return
        }
        record(applied, by: "Opponent")
        if gift { giftPlies.insert(game.moves.count) }
        // The timing and candidate number are for the developer; players just see who chose.
        coachMoveChoosers[game.moves.count] = claudeChose
            ? (settings.developerTools ? (lastClaudeChoice ?? "Chosen by Claude") : "Chosen by Claude")
            : "Chosen by Stockfish"
        let drift = await boardScene.apply(applied, settling: false, placement: game.placement)
        reportDrift(drift, after: "the opponent's move")
        playCheckSound(after: applied)
        refreshCheck()
        boardScene.showLastMove(settings.highlightLastMove ? applied : nil)
        if game.outcome != nil {
            await finishGame()
            return
        }
        await prepareTurn(after: applied)
    }

    /// The game this was last said in, so the coach owns up to a lost position once per game.
    @ObservationIgnored private var saidBeatenInGame: Date?

    /// Whether the coach's move needs no comment because the game is decided or the move was forced: a reply to a
    /// check, or any move once the player is clearly winning. The first time the player is winning outright, the
    /// coach says so once, to point them at the finish instead of at its own moves.
    private func coachIsBeaten(after move: AppliedMove, now: EngineAnalysis?) async -> Bool {
        let answeredCheck = Snapshot(fen: move.fenBefore)?.isInCheck(game.playerSide.opponent) == true
        var winning = false
        var mate = false
        switch now?.best?.score {
        case .mate(let moves)?: winning = moves > 0; mate = moves > 0 && moves <= 5
        case .centipawns(let value)?: winning = value >= 600
        case nil: break
        }
        guard answeredCheck || winning else { return false }
        if winning, saidBeatenInGame != gameStartedAt {
            saidBeatenInGame = gameStartedAt
            let line = mate ? "I'm in real trouble now. There's a way to finish me off from here, so look at every check."
                            : "You're well on top now. Keep it simple and look for the cleanest way to finish."
            await coach.say(line)
        }
        return true
    }

    /// Analyzes the player's position, then hands the move to the player and lets the coach react.
    private func prepareTurn(after opponentMove: AppliedMove?) async {
        let fen = game.fen
        let now = await analysis(of: fen, multiPV: 3)
        refreshEvaluation()
        let threat = await threatAnalysis(of: fen)
        let beforeOpponent = opponentMove.flatMap { analysisCache[$0.fenBefore]?.analysis }
        if let opponentMove {
            lastOpponentFacts = opponentMoveFacts(opponentMove, threat: threat)
            if leftChanceOnPurpose { lastOpponentFacts["left_a_chance_on_purpose"] = true }
            if coach.conversationOn {
                coach.conversation.addContext("[Board] Your move: " + Self.sentence(lastOpponentFacts) + "\nBoard now: " + boardText(game.fen), replacing: "coach-move")
                coach.conversation.addContext(gameNotesText(), replacing: "notes")
            }
            logNotesForTesting()
        }
        let moment = builder.build(MomentInputs(
            kind: .opponentMove, playerSide: game.playerSide, fen: fen, fenBefore: opponentMove?.fenBefore,
            lastMoveUCI: opponentMove?.uci, analysisBefore: beforeOpponent, analysisNow: now, threatAnalysis: threat,
            gameFENs: game.fens, previousOpening: currentOpening, recentCoachLines: coach.recentTexts
        ), profile: profileStore.profile)
        priorThreatUCI = moment?.threat?.uci.first
        isBusy = false
        #if DEBUG
        GeminiSpeech.record("Board handed back to the player at half-move \(game.moves.count)")
        #endif
        turnStartedAt = .now
        if let opponentMove { rateCoachMove(opponentMove, after: now) }

        guard let moment else { return }
        if opponentMove != nil {
            // When the opponent already explained this move out loud, only a real threat is worth more words.
            // A chance left on purpose isn't commented on, so the coach doesn't give it away. In a game that trains
            // spotting threats, the coach doesn't explain its own threat either: now and then it only asks.
            let trainsThreats = ["allowed_tactic", "missed_threat", "allowed_mate", "back_rank"].contains(activeLesson?.trainerTheme ?? "")
            if trainsThreats {
                if moment.threat != nil, Double.random(in: 0..<1) < 0.4 {
                    await coach.say(["What does my last move attack?", "Before you move: what am I threatening?", "Look at my last move. What does it want?"].randomElement() ?? "")
                }
            } else if let opponentMove, await coachIsBeaten(after: opponentMove, now: now) {
                // A king running from checks, or any move in a lost position, has no plan worth asking about.
            } else if !leftChanceOnPurpose, !skipNextOpponentComment || moment.threat != nil {
                await coach.consider(moment, ply: game.moves.count)
            }
            skipNextOpponentComment = false
        }
        if let opening = moment.opening { currentOpening = opening }
    }

    private func finishGame() async {
        isBusy = false
        guard let outcome = game.outcome else { return }
        celebrateCheckmate()
        updateProfile { $0.recordGameFinished() }
        let result = outcome.summary(for: game.playerSide)
        statusMessage = result
        boardScene.playSound(.gameOver)
        refreshEvaluation()
        var notes = saveFinishedGame(result: Self.result(of: outcome, for: game.playerSide))
        // A draw from a won position is a win thrown away, and the words should say so.
        if case .draw(let reason) = outcome, let best = reviews.compactMap(\.playedScore).map(WinProbability.forSideToMove).max(), best >= 85 {
            // Spoken as it is by the built-in coach, so it is written to the student.
            let advice = reason.lowercased().contains("stalemate")
                ? "When you're winning, check that my king still has a move before you play yours."
                : reason.lowercased().contains("repetition") ? "When you're winning, don't repeat moves: look for a different way forward." : ""
            notes.append(("You were winning, but it ended in a draw, so the win slipped away. " + advice).trimmingCharacters(in: .whitespaces))
        }
        if let lesson = activeLesson, lesson.startFEN != nil {
            notes.append("We played this on from a position in your own game, so it was about how you finished it from there.")
        }
        if let moment = builder.build(MomentInputs(kind: .gameOver, playerSide: game.playerSide, fen: game.fen, gameFENs: game.fens, result: result, lessonNotes: notes), profile: profileStore.profile) {
            await coach.respond(to: moment, ply: game.moves.count)
        }
    }

    /// Whether the current game can be resigned: a game, not a lesson position, started and not over.
    var canResign: Bool {
        gameStarted && !gameSaved && !resigned && game.outcome == nil && welcomeStep == nil
            && (activeLesson == nil || activeLesson?.kind == .themedGame)
    }

    /// Gives up the current game: it counts as a loss, in the tournament too.
    func resign() async {
        guard canResign else { return }
        await CoachSession.$context.withValue(coach.epoch) {
            resigned = true
            isBusy = false
            updateProfile { $0.recordGameFinished() }
            statusMessage = "You resigned."
            boardScene.playSound(.gameOver)
            let notes = saveFinishedGame(result: .loss)
            gameLog.append("The player resigned")
            await coach.say((["You resigned. No shame in it: knowing when a position is lost is part of the game."] + notes).joined(separator: " "))
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// For testing in the simulator: ends the current game with this result through the normal saving.
    func simulatorFinish(_ result: GameRecord.Result) async {
        guard !gameSaved else { return }
        isBusy = false
        let notes = saveFinishedGame(result: result)
        statusMessage = "Test result: \(result.rawValue)"
        await coach.say(notes.joined(separator: " "))
    }
    #endif

    /// A rival's move: the engine's lines, picked in the rival's style at the rival's strength.
    private func rivalMove(_ rival: Rival) async -> String? {
        guard let analysis = await analysis(of: game.fen, multiPV: 5) else { return nil }
        var random = SystemRandomNumberGenerator()
        let move = Rivals.choose(style: rival.style, rating: rivalRating(rival), analysis: analysis, using: &random)
        if let move { gameLog.append("\(rival.name) chose \(move)") }
        return move
    }

    /// A checkmate ends with the mated king toppling over on the board.
    private func celebrateCheckmate() {
        guard boardOpen, case .checkmate(let winner)? = game.outcome,
              let square = game.placement.first(where: { $0.value.kind == .king && $0.value.side == winner.opponent })?.key else { return }
        gameLog.append("Checkmate: the \(winner.opponent == .white ? "white" : "black") king falls")
        Task { await boardScene.toppleKing(on: square, side: winner.opponent) }
    }

    func takeBack() async {
        guard canTakeBack else { return }
        isBusy = true
        coach.newContext()
        if game.takeBack(plies: 2) {
            reviews.removeAll { $0.ply > game.moves.count }
            coachReviews.removeAll { $0.ply > game.moves.count }
            boardScene.reset(to: game.placement)
        }
        boardScene.showLastMove(settings.highlightLastMove ? game.moves.last : nil)
        hintLevels = [:]
        await prepareTurn(after: nil)
    }

    /// Rewinds the last move on the board and plays it again.
    func replayLastMove() async {
        guard canReplay, let move = game.moves.last else { return }
        isReplaying = true
        coach.clearGuidance()
        await boardScene.replay(move, before: GameSession.placement(of: move.fenBefore), after: game.placement)
        boardScene.showLastMove(settings.highlightLastMove ? move : nil)
        isReplaying = false
    }

    // MARK: Welcome and level

    /// The steps of the coach's welcome: asking about chess.com, looking the player up (or a lookup that failed),
    /// studying their games, what the study found, and what they want to work on. Nil once the player is welcomed.
    enum WelcomeStep: Equatable {
        case asking
        case checking
        case failed(String)
        case studying
        case overview([String])
        case goals
    }

    /// Something the player can choose to work on in the welcome, the lessons it brings forward, and how the coach
    /// remembers it.
    struct WelcomeGoal: Identifiable, Hashable {
        let id: String
        let title: String
        let category: String?
        let note: String
        /// How the coach says it in "We'll work on ...".
        let aim: String
    }

    static let welcomeGoals = [
        WelcomeGoal(id: "pieces", title: "Stop losing pieces", category: "tactics", note: "Stop losing pieces to simple captures",
                    aim: "keeping your pieces safe"),
        WelcomeGoal(id: "tactics", title: "Spot forks and pins", category: "tactics", note: "Spot tactics like forks and pins",
                    aim: "spotting forks and pins"),
        WelcomeGoal(id: "mate", title: "Checkmate patterns", category: "checkmate", note: "Learn the common checkmate patterns",
                    aim: "checkmate patterns"),
        WelcomeGoal(id: "openings", title: "Start games well", category: "strategy", note: "Play the opening better",
                    aim: "starting your games well"),
        WelcomeGoal(id: "endgames", title: "Finish games well", category: "endgame", note: "Win the endgames I should win",
                    aim: "finishing your games well"),
        WelcomeGoal(id: "speed", title: "Stop rushing moves", category: nil, note: "Slow down and think before moving fast",
                    aim: "taking a moment before each move"),
    ]

    private(set) var welcomeStep: WelcomeStep?
    /// The chess.com username being typed, in the welcome or on the level page.
    var usernameDraft = ""
    /// What the player picked and wrote in the welcome's goals step.
    var chosenGoals: Set<String> = []
    var goalText = ""
    /// What the coach says at the start of the first game after the welcome.
    @ObservationIgnored private var welcomeNotes: [String] = []

    /// The first time the board opens, the coach introduces himself and asks whether the player is on chess.com.
    private func beginWelcome() async {
        boardScene.orient(for: .white)
        boardScene.reset(to: game.placement)
        chosenGoals = []
        goalText = ""
        welcomeStep = .asking
        gameLog.append("Welcome: asking for a chess.com username")
        await coach.say("Welcome to Real Chess. I'm your coach: we'll play on this board, and I'll help you get better one game at a time. First, do you play on chess.com? If you do, I'll study your games before we start.")
    }

    /// The welcome with a chess.com account: the coach looks the player up, studies their recent games and says
    /// what he found.
    func welcomeWithChessCom(_ username: String) async {
        welcomeStep = .checking
        if let problem = await linkChessCom(username, count: 5, quick: true) {
            welcomeStep = .failed(problem)
            return
        }
        welcomeStep = .studying
        await coach.say("Found you. Give me a few seconds to go through your latest games.")
        while library.isImporting, welcomeStep == .studying {
            try? await Task.sleep(for: .milliseconds(500))
        }
        // The player may have skipped ahead while the games were studied.
        guard welcomeStep == .studying else { return }
        let findings = welcomeFindings()
        welcomeStep = .overview(findings)
        await coach.say("Here's what I found. " + findings.joined(separator: " "))
    }

    /// Moves on from the study while it carries on in the background.
    func skipStudying() async {
        guard welcomeStep == .studying else { return }
        await askGoals(intro: "No problem, I'll keep studying them in the background.")
    }

    /// The welcome without chess.com: the player starts at the beginner level.
    func welcomeAsBeginner() async {
        settings.chessComUsername = ""
        settings.opponentFullStrength = false
        settings.adaptiveOpponent = true
        settings.adaptiveRating = CoachSettings.beginnerRating
        await askGoals(intro: "That's fine, we'll start at the beginning. I'll play like a beginner and get stronger as you win.")
    }

    /// Asks what the player wants to work on.
    func askGoals(intro: String? = nil) async {
        welcomeStep = .goals
        await coach.say([intro, "What would you like to get better at? Pick as many as you like, or tell me in your own words."].compactMap { $0 }.joined(separator: " "))
    }

    /// What the study of the player's chess.com games found, in a few short sentences.
    func welcomeFindings() -> [String] {
        let studied = library.records.filter { $0.source == .chessCom && $0.isReviewed }
        guard !studied.isEmpty else {
            return ["I couldn't study your games just now, so I'll learn how you play as we go."]
        }
        var lines: [String] = []
        let won = studied.filter { $0.result == .win }.count
        let lost = studied.filter { $0.result == .loss }.count
        let drawn = studied.filter { $0.result == .draw }.count
        let rated = library.latestChessComRating.map { ", and you're rated about \($0)" } ?? ""
        lines.append("In your last \(studied.count) games you won \(won), lost \(lost) and drew \(drawn)\(rated).")
        let insights = PlayerInsights.from(studied)
        if let accuracy = insights.averageAccuracy {
            lines.append("Your moves averaged \(Int(accuracy.rounded()))% accuracy.")
        }
        if let top = insights.topThemes.first {
            lines.append("Your most common mistake was \(LessonBuilder.mistakeInWords(top.theme)), \(top.count) time\(top.count == 1 ? "" : "s").")
        }
        if let share = insights.quickMistakeShare, share >= 0.3 {
            lines.append("\(Int((share * 100).rounded()))% of your big mistakes came on moves made in under six seconds.")
        } else if let phase = insights.weakestPhase {
            lines.append("Most of your mistakes came in the \(phase.rawValue).")
        }
        lines.append(currentOpponentRating >= CoachSettings.eloRange.upperBound
            ? "That's beyond what I can adjust to, so I'll play at my strongest."
            : "I'll play you at about \(Self.shownRating(currentOpponentRating)) Elo to start, and adjust after every game.")
        return lines
    }

    /// Ends the welcome with what the player wants to work on: it's remembered, brings those lessons forward, and
    /// the coach starts the first thing.
    func finishGoals() async {
        let picked = Self.welcomeGoals.filter { chosenGoals.contains($0.id) }
        let own = goalText.trimmingCharacters(in: .whitespacesAndNewlines)
        notebookStore.update { notebook in
            for goal in picked { notebook.remember(goal.note, kind: .goal) }
            if !own.isEmpty { notebook.remember(own, kind: .goal) }
        }
        settings.focusCategory = picked.compactMap(\.category).first ?? ""
        gameLog.append("Welcome: goals \(picked.map(\.id)) \(own)")
        finishWelcome()
        activityCache = nil
        refreshTournament()
        // The welcome studied a few games quickly; more are studied in the background while the player plays.
        if !settings.chessComUsername.isEmpty { importChessComGames(count: 15) }
        let aims = picked.map(\.aim) + (own.isEmpty ? [] : ["what you told me"])
        let plan = aims.isEmpty
            ? "Then let's start with a game, so I can see how you play."
            : "We'll work on \(aims.count == 1 ? aims[0] : aims.dropLast().joined(separator: ", ") + " and " + aims.last!), and I'll bring in lessons as we go. First, a game, so I can see how you play."
        // The plan is said right away, so the board doesn't change without a word while the game's greeting is
        // written.
        await coach.say(plan)
        welcomeNotes = settings.chessComUsername.isEmpty ? [BriefBuilder.notationIntro] : []
        await startNewGame()
    }

    private func finishWelcome() {
        welcomeStep = nil
        settings.onboarded = true
        notebookStore.update { $0.lastOpened = .now }
    }

    /// Looks the player up on chess.com, sets the coach's level from their rating and starts reviewing their games.
    /// Returns what went wrong, or nil when it worked.
    func linkChessCom(_ username: String, count: Int = 15, quick: Bool = false) async -> String? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Type your chess.com username first." }
        do {
            let games = try await ChessComClient().recentGames(of: name, count: 5)
            settings.chessComUsername = name
            if settings.adaptiveOpponent, let rating = games.last(where: { $0.playerRating != nil })?.playerRating {
                settings.adaptiveRating = min(CoachSettings.eloRange.upperBound, max(CoachSettings.eloRange.lowerBound, rating - 150))
            }
            gameLog.append("chess.com: linked \(name)")
            importChessComGames(count: count, quick: quick)
            return nil
        } catch let failure as ChessComClient.Failure {
            switch failure {
            case .noSuchPlayer:
                return "chess.com has no player called \(name). Check the spelling."
            case .noGames:
                // A new account with no games yet still connects; lessons come once there are games to study.
                settings.chessComUsername = name
                gameLog.append("chess.com: linked \(name), no games yet")
                return nil
            case .http:
                return "chess.com isn't answering right now. Try again in a moment, or start without it."
            }
        } catch {
            return "Couldn't reach chess.com. Check your internet connection and try again."
        }
    }

    /// Connects chess.com from Settings; during the welcome it also ends the welcome and starts a game.
    func connectFromSettings(_ username: String) async -> String? {
        if let problem = await linkChessCom(username) { return problem }
        if !settings.onboarded {
            finishWelcome()
            welcomeNotes = ["Found you. \(levelExplanation) While I study your games, let's play."]
            if boardOpen { await startNewGame() }
        }
        return nil
    }

    /// Forgets the chess.com account. The games already reviewed stay, and the level keeps adjusting from results.
    func unlinkChessCom() {
        library.cancelImport()
        settings.chessComUsername = ""
    }

    /// What the coach says on the Today tab.
    var homeMessage: String {
        guard settings.onboarded else {
            return "Hello, I'm your chess coach. Sit down at the board and I'll introduce myself."
        }
        let moveNumber = (game.moves.count + 2) / 2
        if gameStarted, game.outcome == nil, activeLesson == nil, !game.moves.isEmpty {
            return "We're in the middle of a game, at move \(moveNumber). " + (activities.first.map { "Afterwards, I'd suggest this: \($0.title)." } ?? "")
        }
        if let lesson = activeLesson {
            return "We're working on \(lesson.title). The board is waiting for you."
        }
        if let next = activities.first {
            return "Good to see you. Next, I'd suggest this: \(next.title)."
        }
        return "Good to see you. Sit down at the board and we'll play a game."
    }

    /// The coach's rating as it is shown and said: to the nearest 50, since it moves after every game anyway.
    static func shownRating(_ rating: Int) -> Int {
        Int((Double(rating) / 50).rounded()) * 50
    }

    /// Notes that the coach helped: in a lesson the position no longer counts as found alone, and in a game the
    /// next move isn't praised.
    private func noteHelp() {
        if activeLesson != nil { lessonHelped = true } else { helpedThisTurn = true }
    }

    /// The student's own rating as best known: chess.com's, otherwise the level the coach plays at.
    var playerRating: Int { library.latestChessComRating ?? settings.adaptiveRating }

    /// The opponent's level in a few words, for the coach panel and the Today tab.
    var levelTitle: String {
        if settings.opponentFullStrength { return "Full strength" }
        let rating = currentOpponentRating
        let name = PlayerLevel(rating: rating).title
        return "\(name), \(Self.shownRating(rating)) Elo"
    }

    /// What the level means and where it came from, in the coach's words.
    var levelExplanation: String {
        if settings.opponentFullStrength { return "I'm playing at full strength, with no allowances." }
        let rating = currentOpponentRating
        guard settings.adaptiveOpponent else {
            return "I play at a fixed rating of \(rating) Elo. Turn on Adjust to my level in Settings and I'll follow your results instead."
        }
        if !settings.chessComUsername.isEmpty {
            let played = library.latestChessComRating.map { ", rated about \($0)" } ?? ""
            if rating >= CoachSettings.eloRange.upperBound {
                return "You're \(settings.chessComUsername) on chess.com\(played). That's above my adjustable range, so I play at my strongest setting."
            }
            return "You're \(settings.chessComUsername) on chess.com\(played). I play you at about \(Self.shownRating(rating)) Elo and adjust after every game."
        }
        return "You're at beginner level: I play like a \(Self.shownRating(rating)) Elo player and get stronger as you win. Connect chess.com and I'll start from your real level and build lessons from your games."
    }

    /// Clears everything the app has learned about the player, so someone new can start fresh. Keys and display
    /// preferences stay.
    func startOver() async {
        library.cancelImport()
        library.clear()
        notebookStore.update { $0 = CoachNotebook() }
        profileStore.update { $0 = StudentProfile() }
        settings.chessComUsername = ""
        settings.adaptiveOpponent = true
        settings.opponentFullStrength = false
        settings.adaptiveRating = CoachSettings.beginnerRating
        settings.onboarded = false
        settings.focusCategory = ""
        study.clear()
        boardScene.showTrophies([])
        if !isUnlocked(settings.chessSet) {
            settings.chessSet = .marble
            await applyChessSet()
        }
        currentRival = nil
        pendingRival = nil
        pendingNews = []
        reviews = []
        coachReviews = []
        coach.reset()
        gameStarted = false
        activityCache = nil
        focusCache = nil
        gameLog.append("Start over: the player's data was cleared")
        _ = game.start(from: Snapshot.startingFEN, playerSide: .white)
        if boardOpen {
            endLessonState()
            await beginWelcome()
        }
    }

    // MARK: Lessons

    /// Downloads and reviews the player's recent chess.com games, then rebuilds the lessons.
    func importChessComGames(count: Int = 15, quick: Bool = false) {
        let username = settings.chessComUsername
        guard !username.isEmpty else { return }
        library.importFromChessCom(
            username: username, count: count, analyzer: EngineAnalyzer(engine: engine), builder: builder,
            rating: currentOpponentRating, notation: settings.teachNotation, movetimeMs: quick ? 70 : 150
        ) { [weak self] library in
            // New games may bring a milestone or a new pattern for the book.
            self?.collectProgressNews()
            guard let self, self.settings.adaptiveOpponent, !library.records.contains(where: { $0.source == .app }),
                  let rating = library.latestChessComRating else { return }
            self.settings.adaptiveRating = min(CoachSettings.eloRange.upperBound, max(CoachSettings.eloRange.lowerBound, rating - 150))
        }
    }

    /// Fetches the player's latest chess.com games once per launch so the Review tab opens on them. Only games not
    /// already in the library are downloaded and reviewed.
    func refreshChessComGamesOnLaunch() {
        guard !checkedChessComThisLaunch else { return }
        checkedChessComThisLaunch = true
        // Daily lessons come from the developer's own GitHub pipeline, read with the token saved for it.
        if settings.developerTools || dailyLessons.hasToken {
            Task { await dailyLessons.refresh() }
            // Questions asked while offline, or before the token could write, go up now.
            Task { await questionLog.upload() }
        }
        // Games rated by an older review are downloaded again and reviewed with the current one.
        let stale = library.records.filter { $0.source == .chessCom && $0.reviewVersion != GameReviewer.version }.count
        importChessComGames(count: min(30, max(10, stale)))
    }

    private var checkedChessComThisLaunch = false

    /// A daily lesson named by the development launch arguments `RealChessStartLesson` (its id) and
    /// `RealChessStartLessonPosition` (from 1), to open a lesson straight at one position.
    private func requestedLesson() -> Lesson? {
        #if DEBUG
        guard let id = UserDefaults.standard.string(forKey: "RealChessStartLesson"),
              let lesson = dailyLessons.available.first(where: { $0.entry.id == id || $0.lesson.id == id })?.lesson else { return nil }
        let position = UserDefaults.standard.integer(forKey: "RealChessStartLessonPosition")
        return lesson.example(max(0, position - 1))
        #else
        return nil
        #endif
    }

    /// Set once the board has loaded and the launch activity has started, so a tapped lesson notice can open.
    /// True once the start-up activity is on the board; until then the app shows that it is getting ready.
    private(set) var boardReady = false { didSet { if boardReady { boardShown = true } } }
    /// True once something is on the board to look at, which can be before the start-up activity has finished
    /// talking: the start-up loading card gives way then.
    private(set) var boardShown = false

    private var hasTappedLesson: Bool {
        #if os(iOS)
        LessonNotifier.tappedLessonID != nil
        #else
        false
        #endif
    }

    /// Starts the daily lesson of a tapped notice, downloading it first if it isn't on the device yet.
    func openTappedLesson() async {
        #if os(iOS)
        guard boardReady, let id = LessonNotifier.tappedLessonID else { return }
        LessonNotifier.tappedLessonID = nil
        if dailyLessons.lessons[id] == nil { await dailyLessons.refresh() }
        guard let lesson = dailyLessons.lessons[id] else { return }
        gameLog.append("Opening the lesson from its notice: \(id)")
        await startLesson(lesson)
        #endif
    }

    /// The few things most worth practicing, found in the player's reviewed games, each with a practice lesson.
    var focusAreas: [FocusArea] {
        let key = "\(library.records.count) \(library.records.last?.id ?? "") \(library.records.filter(\.isReviewed).count)"
        if let cached = focusCache, cached.key == key { return cached.areas }
        let rating = library.latestChessComRating ?? currentOpponentRating
        let areas = TrainingPlan.focusAreas(from: library.records, puzzles: puzzleBank, rating: rating)
        focusCache = (key, areas)
        return areas
    }

    @ObservationIgnored private var focusCache: (key: String, areas: [FocusArea])?
    @ObservationIgnored private lazy var puzzleBank = Puzzle.loadBundled()

    // MARK: What to work on

    /// Everything worth doing now, most useful first.
    var activities: [Activity] {
        let notebook = notebookStore.notebook
        let day = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        let key = "\(day) \(library.records.count) \(library.records.filter(\.isReviewed).count) \(library.completedLessonIDs.count) "
            + "\(notebook.attempts.count) \(notebook.reviewedGameIDs.count) \(dailyLessons.available.count)"
        if let cached = activityCache, cached.key == key { return cached.list }
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        let daily = dailyLessons.available.map { (lesson: $0.lesson, date: parser.date(from: $0.entry.date) ?? .distantPast) }
        let preferred: Side? = switch settings.sidePreference {
        case .white: .white
        case .black: .black
        case .random: nil
        }
        let list = Recommender.activities(Recommender.Inputs(
            records: library.records, notebook: notebook, focus: focusAreas, daily: daily, curriculum: curriculumForPlayer,
            completed: library.completedLessonIDs, rating: library.latestChessComRating ?? currentOpponentRating, preferredSide: preferred
        ))
        activityCache = (key, list)
        return list
    }

    @ObservationIgnored private var activityCache: (key: String, list: [Activity])?

    /// Starts an activity, with the coach saying why it's next.
    func startActivity(_ activity: Activity, greeting: String?) async {
        var lesson = activity.lesson
        // The reason is left out when the lesson's own introduction already says it.
        let reason: String? = lesson.intro.contains(activity.reason) ? nil : activity.reason
        lesson.intro = [greeting, reason, lesson.intro].compactMap { $0 }.joined(separator: " ")
        gameLog.append("Starting \(activity.kind.rawValue): \(activity.title) (priority \(Int(activity.priority)))")
        // Started counts as done for choosing what's next, so opening the app again doesn't bring it back.
        notebookStore.update { $0.noteStarted(activity.lesson) }
        // If the app closes part way through, the lesson comes back with its own introduction, not today's greeting.
        resumeLesson = activity.lesson
        await startLesson(lesson)
    }

    /// Carries out something the student asked the voice to do. Returns what happened, for the voice to confirm.
    private func appAction(_ action: String) -> [String: Any] {
        if watching { return ["message": "Stop the demonstration before changing the board."] }
        gameLog.append("Voice asked for \(action)")
        // Each action runs once the voice has had a moment to confirm it.
        func later(_ work: @escaping @MainActor () async -> Void) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                await work()
            }
        }
        switch action {
        case "new_game":
            later { await self.startNewGame() }
            return ["done": "starting a new game"]
        case "undo":
            guard activeLesson?.kind != .drill else { return ["not_possible": "in a lesson, the student just tries another move"] }
            guard canTakeBack else { return ["not_possible": game.moves.count < 2 ? "there's no move to take back yet" : "wait until it's the student's turn"] }
            later { await self.takeBack() }
            return ["done": "taking back the student's last move and the reply"]
        case "replay":
            guard canReplay else { return ["not_possible": "there's no move to replay yet"] }
            later { await self.replayLastMove() }
            return ["done": "replaying the last move"]
        case "hint":
            guard canPlayerMove else { return ["not_possible": "it isn't the student's turn"] }
            later { await self.requestHint() }
            return ["done": "a hint is coming"]
        case "next":
            guard activeLesson != nil else { return ["not_possible": "there's no lesson going on"] }
            guard lessonPhase == .solved || lessonPhase == .revealed else { return ["not_possible": "the student hasn't solved this position yet; they can ask for the answer"] }
            later { await self.nextLesson() }
            return ["done": "moving on"]
        case "end_lesson":
            guard activeLesson != nil else { return ["not_possible": "there's no lesson going on"] }
            later { await self.endLesson() }
            return ["done": "ending the lesson and starting a game"]
        case "show_answer":
            guard activeLesson != nil, lessonPhase == .solving else { return ["not_possible": "there's no puzzle to show the answer to"] }
            later { await self.revealLessonAnswer() }
            return ["done": "showing the answer"]
        case "play_on":
            guard lessonPhase == .solved || lessonPhase == .revealed else { return ["not_possible": "finish the position first"] }
            later { await self.playOnFromLesson() }
            return ["done": "playing on from this position"]
        case "open_menu":
            menuRequested += 1
            return ["done": "opening the menu beside the board"]
        case "play_best_move":
            // The student wants to see what the engine would do: the coach's next move is its strongest, and it says why.
            playBestNext = true
            return ["done": game.isPlayerTurn
                ? "after the student moves, you will play your strongest move and explain what it does"
                : "you will play your strongest move now and explain what it does"]
        default:
            return ["not_possible": "that isn't something I can do"]
        }
    }

    /// Bumped when the voice is asked to open the menu; the board view opens the main window when it changes.
    var menuRequested = 0

    /// A lesson left part way through, kept so the next launch can carry on with it.
    private struct ResumePoint: Codable {
        var lesson: Lesson
        var date: Date
    }

    private static let resumeKey = "lessonInProgress"
    /// Whether a daily lesson has been published since the lesson left part way through was saved, and not tried
    /// yet: then the new lesson comes first, and the old one waits in the list.
    private func hasNewDailyLesson(since resume: ResumePoint) -> Bool {
        // Lesson dates are local days, like "2026-11-29".
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: resume.date)
        let savedDay = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let tried = Set(notebookStore.notebook.attempts.map(\.lessonID))
        return dailyLessons.available.contains { item in
            item.lesson.id != resume.lesson.id && !tried.contains(item.lesson.id) && item.entry.date >= savedDay
        }
    }

    /// The lesson as it was before a greeting was added to its introduction, for saving the resume point.
    @ObservationIgnored private var resumeLesson: Lesson?
    /// How long a lesson left part way through is offered again at launch.
    private static let resumeWindow: TimeInterval = 36 * 3600

    private static func saveResumePoint(_ lesson: Lesson) {
        guard let data = try? JSONEncoder().encode(ResumePoint(lesson: lesson, date: .now)) else { return }
        UserDefaults.standard.set(data, forKey: resumeKey)
    }

    private static func clearResumePoint() {
        UserDefaults.standard.removeObject(forKey: resumeKey)
    }

    private static func savedResumePoint() -> ResumePoint? {
        guard let data = UserDefaults.standard.data(forKey: resumeKey),
              let point = try? JSONDecoder().decode(ResumePoint.self, from: data),
              Date.now.timeIntervalSince(point.date) < resumeWindow else { return nil }
        return point
    }

    /// After a position is solved or shown: finishes the lesson after its last position, or early once it has run
    /// past its time budget. Returns the words that close it, or nothing while it goes on.
    private func lessonPositionDone(_ lesson: Lesson) -> String {
        let total = lessonStartedAt.map { Date.now.timeIntervalSince($0) } ?? 0
        let paused = lessonPausedTotal + (lessonPausedSince.map { Date.now.timeIntervalSince($0) } ?? 0)
        let elapsed = max(0, total - paused)
        let overBudget = lesson.hasNextExample && elapsed >= Self.lessonTimeBudget
        guard !lesson.hasNextExample || overBudget else { return "" }
        lessonWrappedUp = overBudget
        lessonDuration = elapsed
        if overBudget {
            // Not finished: the rest waits for next time instead of being skipped.
            Self.setStoppedForTime(lesson.id, at: lesson.exampleIndex + 1)
            Self.clearResumePoint()
        } else {
            finishLesson(lesson)
        }
        gameLog.append("Lesson finished after \(Int(elapsed)) seconds (\(Int(paused)) more exploring or asking), "
                       + "\(lesson.exampleIndex + 1) of \(lesson.exampleCount) positions" + (overBudget ? ", stopped at the time budget" : ""))
        // The time shows on screen at the end; the coach only says why a lesson stops early.
        guard overBudget, lesson.exampleCount > 1 else { return "" }
        return "That's a good place to stop. We'll carry on from here next time."
    }

    /// Starts or ends a pause of the lesson clock.
    private func pauseLessonClock(_ paused: Bool) {
        if paused, lessonPausedSince == nil {
            lessonPausedSince = .now
        } else if !paused, let since = lessonPausedSince {
            lessonPausedTotal += Date.now.timeIntervalSince(since)
            lessonPausedSince = nil
        }
    }

    /// The position a lesson stopped for time carries on from, if it did.
    private static func stoppedForTime(_ id: String) -> Int? {
        (UserDefaults.standard.dictionary(forKey: lessonStopsKey) as? [String: Int])?[id]
    }

    private static func setStoppedForTime(_ id: String, at index: Int?) {
        var stops = (UserDefaults.standard.dictionary(forKey: lessonStopsKey) as? [String: Int]) ?? [:]
        stops[id] = index
        UserDefaults.standard.set(stops, forKey: lessonStopsKey)
    }


    /// Marks a lesson done after its last position; a finished game review means that game has been reviewed.
    private func finishLesson(_ lesson: Lesson) {
        library.markCompleted(lesson)
        Self.setStoppedForTime(lesson.id, at: nil)
        Self.clearResumePoint()
        if lesson.category == "review", lesson.id.hasPrefix("review-") {
            let gameID = String(lesson.id.dropFirst("review-".count))
            if !notebookStore.notebook.reviewedGameIDs.contains(gameID) {
                notebookStore.update { $0.reviewedGameIDs.append(gameID) }
            }
        }
    }

    /// A short welcome that knows how long it's been.
    private func greetingLine() -> String {
        guard let last = notebookStore.notebook.lastOpened else { return "Hello, I'm your coach." }
        let days = Int(Date.now.timeIntervalSince(last) / 86_400)
        if days >= 2 { return "Welcome back, it's been \(days) days." }
        return Calendar.current.isDateInToday(last) ? "Back again." : "Welcome back."
    }

    /// For testing in the simulator: works through the plan by playing each answer and moving on, logging each step.
    private func solvePlanForTesting() async {
        for step in 0..<12 {
            try? await Task.sleep(for: .seconds(6))
            guard let lesson = activeLesson else { gameLog.append("Plan test: no activity at step \(step)"); return }
            if lesson.kind == .themedGame {
                gameLog.append("Plan test: reached a practice game, \(lesson.title), \(game.moves.count) moves played, start \(lesson.startFEN ?? "initial")")
                // Plays the student's side with a mid-strength engine to see the training opponent at work.
                for _ in 0..<26 {
                    try? await Task.sleep(for: .seconds(3))
                    guard game.outcome == nil else { break }
                    guard canPlayerMove else { continue }
                    // Mostly sensible moves, with a bad one now and then so the coach has mistakes to react to.
                    let blunder = Double.random(in: 0..<1) < 0.2
                    let move = blunder ? game.legalMoveUCIs.randomElement() : await engine.chooseMove(fen: game.fen, elo: 1300, movetimeMs: 300)
                    if let move {
                        if blunder { gameLog.append("Test: the student plays a random move") }
                        await playerMoved(uci: move)
                    }
                }
                gameLog.append("Plan test: practice game ended after \(game.moves.count) moves")
                return
            }
            if lessonPhase == .solving || lessonPhase == .following, let answer = lesson.solutionUCIs.first {
                await playerMoved(uci: answer)
                try? await Task.sleep(for: .seconds(4))
            }
            gameLog.append("Plan test: \(lesson.title) \(lesson.exampleIndex + 1) of \(lesson.exampleCount), phase \(lessonPhase)")
            await nextLesson()
        }
    }

    static var isDemoLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-RealChessDemo") }
    }

    @ObservationIgnored private var lastGiftPly = -100
    @ObservationIgnored private var lastThinkAloudPly = -100
    @ObservationIgnored private var lastReport: (fen: String, date: Date)?
    @ObservationIgnored private var lastShownMove: (key: String, date: Date)?
    /// Who chose each of the coach's moves, by ply, shown on the coach's move card.
    private(set) var coachMoveChoosers: [Int: String] = [:]
    @ObservationIgnored private var lastClaudeChoice: String?
    /// A trap Claude set with the coach's move at `ply`, explained after the student's reply.
    @ObservationIgnored private var pendingTrap: (ply: Int, text: String, bait: String?)?
    /// The student asked to see the engine's move: the coach's next move is its strongest.
    @ObservationIgnored private var playBestNext = false
    /// The coach's explanation of the student's last move, for when they ask why it was good or bad.
    @ObservationIgnored private var lastStudentMoveWhy: (ply: Int, facts: [String])?
    @ObservationIgnored private var knowledge: KnowledgeBase = .empty
    /// Plies of the coach's moves that left a chance on purpose, so its notes know which slips were deliberate.
    @ObservationIgnored private var giftPlies: Set<Int> = []
    /// The coach's last owned-up move and the better move it named, so it doesn't keep owning up, or name the
    /// same missed idea twice in a row.
    @ObservationIgnored private var lastOwnedUp: (ply: Int, better: String?)?

    /// At most once every three of the coach's moves, and never about the same better move as last time.
    private func mayOwnUp(to slip: MoveReview) -> Bool {
        guard let last = lastOwnedUp, last.ply < slip.ply else { return true }
        if slip.ply - last.ply < 6 { return false }
        return slip.options.first?.uci != last.better
    }

    /// Plies of the coach's moves where Claude chose a weaker move on purpose, to play at the student's level.
    @ObservationIgnored private var easyPlies: Set<Int> = []
    @ObservationIgnored private var leftChanceOnPurpose = false

    /// What the student's opponents played in each early position of their chess.com games, by position.
    private var opponentBook: [String: [String: Int]] {
        let key = library.records.count
        if let cached = opponentBookCache, cached.key == key { return cached.book }
        var book: [String: [String: Int]] = [:]
        for record in library.records where record.source == .chessCom {
            for move in record.moves.prefix(16) where move.side != record.playerSide {
                book[Self.positionKey(move.fenBefore), default: [:]][move.uci, default: 0] += 1
            }
        }
        opponentBookCache = (key, book)
        return book
    }

    @ObservationIgnored private var opponentBookCache: (key: Int, book: [String: [String: Int]])?

    /// A move the student's opponents have played in this position, chosen in proportion to how often.
    private func familiarMove(in fen: String) -> String? {
        guard let moves = opponentBook[Self.positionKey(fen)], !moves.isEmpty, let snapshot = Snapshot(fen: fen) else { return nil }
        let legal = moves.filter { snapshot.applying(uci: $0.key) != nil }
        var pick = Int.random(in: 0..<max(1, legal.values.reduce(0, +)))
        return legal.sorted { $0.key < $1.key }.first { pick -= $0.value; return pick < 0 }?.key
    }

    /// The parts of a FEN that define the position: pieces, side to move, castling and en passant.
    static func positionKey(_ fen: String) -> String {
        fen.split(separator: " ").prefix(4).joined(separator: " ")
    }

    /// The training opponent's move, when it has a lesson to give this turn: a chance left for the student to find,
    /// or a move that sets the kind of trap the student tends to walk into. Nil means play normally.
    private func trainerMove(theme: String) async -> (uci: String, gift: Bool)? {
        let fen = game.fen
        guard game.moves.count >= 10, let snapshot = Snapshot(fen: fen),
              let analysis = await analysis(of: fen, multiPV: 6), let best = analysis.best,
              case .centipawns(let bestScore) = best.score else { return nil }
        if ["missed_tactic", "missed_mate", "hanging_piece"].contains(theme) {
            guard game.moves.count - lastGiftPly >= 10, Double.random(in: 0..<1) < 0.3, bestScore > -300 else { return nil }
            // Moves that leave one of the opponent's pieces loose, the kind of slip a club player makes; one engine
            // search confirms the student can really win something, without the game falling apart.
            let coachSide = snapshot.sideToMove
            let scratch = GameSession()
            guard scratch.start(from: fen, playerSide: coachSide) else { return nil }
            var candidates: [String] = []
            for from in snapshot.squares(of: coachSide) {
                for to in scratch.legalTargets(from: from) {
                    let move = Squares.name(from) + Squares.name(to)
                    guard let after = snapshot.applying(uci: move) else { continue }
                    let loose = TacticsDetector.loosePieces(of: coachSide, in: after).filter { after[$0]?.kind != .pawn && after[$0]?.kind != .king }
                    if !loose.isEmpty { candidates.append(move) }
                }
            }
            for move in candidates.shuffled().prefix(4) {
                guard let after = fenAfter(move, from: fen), let reply = await self.analysis(of: after, multiPV: 1)?.best,
                      case .centipawns(let studentScore) = reply.score, (150...700).contains(studentScore),
                      let story = LineStoryteller.story(fen: after, uci: reply.moves, score: reply.score),
                      story.materialSwing >= 2 else { continue }
                lastGiftPly = game.moves.count
                gameLog.append("Trainer: left a chance for the student with \(move)")
                return (move, true)
            }
            return nil
        }
        if ["allowed_tactic", "missed_threat", "allowed_mate", "back_rank"].contains(theme) {
            guard Double.random(in: 0..<1) < 0.5 else { return nil }
            let bestChance = WinProbability.forSideToMove(best.score)
            let threats = analysis.lines.filter { bestChance - WinProbability.forSideToMove($0.score) <= 6 }.compactMap(\.moves.first).filter { move in
                TacticsDetector.motifs(for: move, in: snapshot).contains { $0.kind != .capture && $0.kind != .check }
            }
            if let move = threats.randomElement() {
                gameLog.append("Trainer: set a trap with \(move)")
                return (move, false)
            }
        }
        return nil
    }

    /// The player's most recent chess.com games that have been reviewed, newest first.
    var recentChessComGames: [GameRecord] {
        Array(library.records.filter { $0.source == .chessCom && $0.isReviewed }.reversed().prefix(15))
    }

    /// Shows a moment from a past game on the board: the move the player chose, then the better move.
    func showGameMoment(_ move: MoveRecord) async {
        await showBetterMove(move.uci, from: move.fenBefore)
        if let best = move.bestUCI, best != move.uci {
            try? await Task.sleep(for: .milliseconds(400))
            await showBetterMove(best, from: move.fenBefore)
        }
    }

    /// The lesson built from one move of a past game, if there is one.
    func lesson(for move: MoveRecord, in record: GameRecord) -> Lesson? {
        library.lessons.first { $0.id == "drill-\(record.id)-\(move.ply)" }
    }

    /// Puts the chosen chess set on the board, keeping the game as it is.
    func applyChessSet() async {
        do {
            try await boardScene.changeStyle(to: settings.chessSet, placement: game.placement)
            applyBoardStand()
            refreshBoardDecorations()
        } catch {
            statusMessage = "The chess set could not load: \(error.localizedDescription)"
        }
    }

    func rebuildLessons() {
        library.rebuildLessons(rating: currentOpponentRating, notation: settings.teachNotation)
    }

    /// The lesson left with Play on, to carry on with afterwards.
    private(set) var pausedLesson: Lesson?

    /// Goes on with the lesson left with Play on: its next example, or what comes after it.
    func resumeLesson() async {
        guard let lesson = pausedLesson else { return }
        pausedLesson = nil
        activeLesson = lesson
        lessonPhase = .solved
        await nextLesson()
    }


    // The game stays on the exercise FEN. Only the scene follows the demonstration.
    private(set) var watching = false
    private(set) var watchLabel = ""
    private(set) var watchCaption = ""
    var watchPaused = false
    @ObservationIgnored private var watchID = UUID()

    func stopWatching() {
        guard watching else { return }
        watchID = UUID()
        watching = false
        watchPaused = false
        watchLabel = ""
        watchCaption = ""
        coach.newContext()
        if coach.conversationOn {
            coach.conversation.addContext("[Board] " + boardText(game.fen), replacing: "student-move")
            coach.conversation.addContext("[Game] The demonstration has ended. Return to lesson questions.", replacing: "notes")
        }
        boardScene.reset(to: game.placement)
        refreshBoardDecorations()
    }

    private func watchReady(_ id: UUID) async -> Bool {
        while watchID == id && watchPaused && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
        }
        return watchID == id && watching && !Task.isCancelled
    }

    private func narrate(_ text: String, id: UUID) async -> Bool {
        guard await watchReady(id) else { return false }
        watchCaption = text
        await coach.say(text, source: "Lesson")
        try? await Task.sleep(for: .milliseconds(650))
        return await watchReady(id)
    }

    private func demonstrate(_ moves: [String], notes: [String], from fen: String,
                             label: String, id: UUID) async -> Bool {
        let scratch = GameSession()
        guard scratch.start(from: fen, playerSide: game.playerSide),
              moves.count <= 32, moves.allSatisfy({ scratch.play(uci: $0) != nil }) else {
            return await narrate("This line could not be replayed. Let's return to the position.", id: id)
        }
        guard await watchReady(id) else { return false }
        boardScene.reset(to: game.placement)
        watchLabel = label
        try? await Task.sleep(for: .milliseconds(600))
        for (i, move) in scratch.moves.enumerated() {
            guard await watchReady(id) else { return false }
            let step = "\(label) · \(i + 1)/\(moves.count)"
            watchLabel = step
            watchCaption = SpokenNotation.speak(san: move.san)
            await boardScene.apply(move, settling: false, placement: GameSession.placement(of: move.fenAfter))
            guard watchID == id else { return false }
            boardScene.showLastMove(move)
            if let position = Snapshot(fen: move.fenAfter) {
                let side = position.sideToMove
                boardScene.showCheck(on: position.isInCheck(side) ? position.kingSquare(of: side) : nil)
            }
            if coach.conversationOn {
                coach.conversation.addContext("[Board] " + boardText(move.fenAfter), replacing: "student-move")
            }
            let note = notes.indices.contains(i) ? notes[i] : ""
            let spoken = note.isEmpty ? SpokenNotation.speak(san: move.san) : note
            guard await narrate(spoken, id: id) else { return false }
        }
        return true
    }

    func watchLesson(_ lesson: Lesson) async {
        guard lesson.category == "daily", !lesson.examples.isEmpty, drag == nil, !isAskingCoach,
              !isPreviewing, !isReplaying, !isBusy else { return }
        stopWatching()
        await startLesson(lesson, silent: true)
        guard activeLesson?.id == lesson.id, activeLesson?.exampleIndex == lesson.exampleIndex else { return }
        let id = UUID()
        watchID = id
        watching = true
        watchLabel = "Watch"
        defer { if watchID == id { stopWatching() } }
        // The window may still be loading its RealityKit assets on first launch.
        for _ in 0..<200 {
            if boardOpen && boardReady { break }
            guard await watchReady(id) else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard boardOpen && boardReady else { return }
        await CoachSession.$context.withValue(coach.epoch) {
            for i in lesson.exampleIndex..<lesson.examples.count {
                guard await watchReady(id) else { return }
                let chapter = lesson.example(i)
                let example = lesson.examples[i]
                guard let answer = example.solutionUCIs.first,
                      game.start(from: example.fen, playerSide: chapter.playerSide) else { return }
                activeLesson = chapter
                Self.saveResumePoint(chapter)
                boardScene.orient(for: chapter.playerSide)
                boardScene.reset(to: game.placement)
                refreshBoardDecorations()
                watchLabel = "Watch"
                lessonMatesLeft = chapter.mateIn ?? 0
                if coach.conversationOn {
                    coach.conversation.addContext("[Game] Narrating a demonstration. Read each supplied line as written. Do not ask for a move.", replacing: "notes")
                }
                let track = example.walkthrough
                let opening = track?.teach ?? example.intro ?? lesson.title
                guard await narrate(opening, id: id) else { return }
                let lines = track?.lines(answer: answer)
                if let actual = lines?.game, !actual.isEmpty {
                    guard await demonstrate(actual, notes: track?.gameNotes ?? [], from: example.fen,
                                            label: "Game", id: id) else { return }
                    if let mistake = track?.mistake { guard await narrate(mistake, id: id) else { return } }
                    boardScene.reset(to: game.placement)
                    watchLabel = "Rewind"
                    guard await narrate("Back to the same position. Here's another way.", id: id) else { return }
                }
                guard await demonstrate(lines?.better ?? [answer], notes: track?.showNotes ?? [],
                                        from: example.fen, label: "Coach", id: id),
                      await narrate(track?.recap ?? example.explanation, id: id) else { return }
            }
            guard watchID == id else { return }
            finishLesson(lesson)
            lessonPhase = .revealed
        }
    }

    func startLesson(_ lesson: Lesson, silent: Bool = false) async {
        stopWatching()
        if isExploring {
            isExploring = false
            explorePositions = []
            exploreReturnFEN = nil
        }
        // Only a new lesson needs a loading card; the next position of the same lesson is quick.
        if lesson.exampleIndex == 0, !silent { lessonLoading = LessonLoading(title: lesson.title) }
        var lesson = await withoutStillWinningMoments(lesson)
        // A lesson stopped at its time budget last time carries on from the next position.
        if lesson.exampleIndex == 0, lessonTimerID != lesson.id, let index = Self.stoppedForTime(lesson.id),
           lesson.examples.indices.contains(index) {
            gameLog.append("Carrying on \(lesson.id) at position \(index + 1), where it stopped for time")
            lesson = lesson.example(index)
            lesson.intro = "Let's carry on where we stopped: \(lesson.title), example \(index + 1) of \(lesson.exampleCount). "
                + (lesson.examples[index].intro ?? "")
        }
        // The clock runs from the lesson's first position, through Play on and back.
        if lessonTimerID != lesson.id || lesson.exampleIndex == 0 {
            lessonTimerID = lesson.id
            lessonStartedAt = .now
            lessonPausedTotal = 0
            lessonPausedSince = (isExploring || isAskingCoach) ? .now : nil
        }
        lessonDuration = nil
        lessonWrappedUp = false
        // A line still being shown from the last position stops here.
        previewGeneration += 1
        isPreviewing = false
        // A resigned game is over once a lesson starts, so its pieces can be moved again.
        resigned = false
        selectedSquare = nil
        boardScene.showSelection(nil)
        currentRival = nil
        coach.opponentName = nil
        if welcomeStep != nil { finishWelcome() }
        pausedLesson = nil
        if lesson.exampleIndex == 0 {
            moveOn(to: "A new activity is starting: \(lesson.title).")
        } else {
            moveOn(to: "The next position of the same lesson is on the board.")
        }
        await CoachSession.$context.withValue(coach.epoch) {
            if lesson.kind == .themedGame {
                activeLesson = lesson
                lessonPhase = .none
                ratingOverride = lesson.opponentRating
                coach.focus = lesson.focus
                library.markCompleted(lesson)
                lastGiftPly = -100
                lessonLoading = nil
                boardShown = true
                await startGame(side: lesson.playerSide, notes: [lesson.intro], fen: lesson.startFEN, line: lesson.lineUCIs)
                return
            }

            saveGameIfWorthKeeping()
            gameStarted = true
            gameSaved = true
            activeLesson = lesson
            Self.saveResumePoint(resumeLesson?.id == lesson.id && resumeLesson?.exampleIndex == lesson.exampleIndex ? resumeLesson ?? lesson : lesson)
            resumeLesson = nil
            lessonAttempts = 0
            lessonHelped = false
            lessonLineIndex = 0
            lessonMatesLeft = lesson.mateIn ?? 0
            lessonLineStep = 0
            ratingOverride = nil
            coach.focus = nil
            coach.reset()
            reviews = []
            giftPlies = []
        easyPlies = []
        lastOwnedUp = nil
            coachReviews = []
            coachMoveChoosers = [:]
            heldCoachRatingPly = nil
            analysisCache = [:]
            threatCache = [:]
            hintLevels = [:]
            currentOpening = nil
            statusMessage = nil
            isBusy = true

            if lesson.kind == .drill, let fen = lesson.fen {
                game.start(from: fen, playerSide: lesson.playerSide)
                lessonPhase = .solving
            } else {
                game.newGame(playerSide: lesson.playerSide)
                // Start just before the key moment: the earlier moves are set up at once, and only the opponent's
                // last move is played out so the student sees what they are answering.
                let skip = max(0, lesson.lineUCIs.count - 1)
                for uci in lesson.lineUCIs.prefix(skip) {
                    game.play(uci: uci)
                }
                lessonLineIndex = skip
                lessonPhase = .following
            }
            boardScene.orient(for: lesson.playerSide)
            boardScene.reset(to: game.placement)
            refreshBoardDecorations()
            lessonLoading = nil
            boardShown = true
            gameLog.append("Lesson: \(lesson.title)")
            if coach.conversationOn {
                coach.conversation.addContext("[Board] The lesson position now on the board: \(lesson.title), position \(lesson.exampleIndex + 1) of \(lesson.exampleCount). Board now: " + boardText(game.fen), replacing: "student-move")
                coach.conversation.addContext("[Board] No move of yours is on the board in this lesson position.", replacing: "coach-move")
                coach.conversation.addContext("[Game] Your notes: this is a lesson puzzle, not a game in progress, and these notes replace any earlier ones. The student is finding the move. When they ask for help, call app_action with hint: the app's hints come from the answer. Talk only about pieces and squares in the board facts above; nothing from earlier positions applies.", replacing: "notes")
            }
            isBusy = false
            if silent { return }
            if lesson.kind == .drill {
                await speakShowingPlayedMove(lesson.intro, lesson: lesson)
                // The tactic is explained before the position is solved, so it's learned, not only found.
                if let teach = lesson.teach, !teach.isEmpty { await coach.say(teach) }
            } else {
                await coach.say(lesson.intro)
                await advanceLessonLine()
            }
        }
    }

    /// Speaks `text`, and when it reaches "You played", shows that move on the board: a red arrow, and the piece
    /// going to its square and back.
    private func speakShowingPlayedMove(_ text: String, lesson: Lesson) async {
        let parts = text.components(separatedBy: " You played ")
        guard parts.count == 2 else {
            await coach.say(text)
            return
        }
        await coach.say(parts[0])
        async let shown: Void = showPlayedMove(lesson)
        await coach.say("You played " + parts[1])
        await shown
    }

    /// Plays the move the player chose in their game from the current position, then puts the board back.
    private func showPlayedMove(_ lesson: Lesson) async {
        guard let san = lesson.playedSAN, let uci = GameSession.uci(forSAN: san, from: game.fen),
              let move = GameSession.appliedMove(uci, from: game.fen), canShowMoves else { return }
        isPreviewing = true
        try? await Task.sleep(for: .milliseconds(300))
        await boardScene.previewMove(move, before: game.placement, restore: game.placement,
                                     lastMove: settings.highlightLastMove ? game.moves.last : nil, role: .danger)
        refreshCheck()
        isPreviewing = false
    }

    /// Plays the opponent's moves from the player's game until it is the player's turn, or the key position.
    private func advanceLessonLine() async {
        guard let lesson = activeLesson else { return }
        while lessonLineIndex < lesson.lineUCIs.count, game.sideToMove != lesson.playerSide {
            try? await Task.sleep(for: .milliseconds(350))
            guard let applied = game.play(uci: lesson.lineUCIs[lessonLineIndex]) else { break }
            lessonLineIndex += 1
            await boardScene.apply(applied, settling: false, placement: game.placement)
            boardScene.showLastMove(settings.highlightLastMove ? applied : nil)
            refreshCheck()
        }
        if lessonLineIndex >= lesson.lineUCIs.count {
            lessonPhase = .solving
            let played = lesson.playedSAN.map { SpokenNotation.speak(san: $0) } ?? "this move"
            await speakShowingPlayedMove("Here's the moment. You played \(played) here. Find something better.", lesson: lesson)
        }
    }

    /// A move made during a drill or an opening repair.
    private func lessonMove(uci: String) async {
        guard let lesson = activeLesson, game.isPlayerTurn, !isBusy, let applied = game.play(uci: uci) else {
            boardScene.reconcile(with: game.placement)
            return
        }
        isBusy = true
        defer { isBusy = false }
        coach.clearGuidance()
        await boardScene.apply(applied, settling: true, placement: game.placement)
        boardScene.showLastMove(settings.highlightLastMove ? applied : nil)
        refreshCheck()

        if lessonPhase == .following {
            let expected = lesson.lineUCIs[lessonLineIndex]
            if uci == expected {
                lessonLineIndex += 1
                await advanceLessonLine()
            } else {
                let san = SANFormatter.san(for: expected, from: applied.fenBefore).map { SpokenNotation.speak(san: $0) } ?? "another move"
                await undoLessonMove()
                pointAt(expected)
                await coach.say("In your game you played \(san) here. Let's follow your game up to the key moment.")
            }
            return
        }

        let verdict = await judgeLessonMove(uci, applied: applied, lesson: lesson)
        if verdict == .continues {
            // Part of a mate in several moves, where the engine defends, or a line whose reply is part of the lesson.
            if lesson.mateIn != nil {
                lessonMatesLeft -= 1
                await playLessonDefence()
            } else {
                await playLessonReply(lesson.solutionUCIs[lessonLineStep - 1])
                lessonMatesLeft = (lesson.solutionUCIs.count - lessonLineStep + 1) / 2
            }
            let text = lesson.mateIn != nil
                ? (lessonMatesLeft == 1 ? "Good. Now finish it." : "Good. Keep going.")
                : (lessonMatesLeft == 1 ? "Good. Now one more move." : "Good. Keep going.")
            Task { await coach.say(text) }
            return
        }
        if verdict == .solved {
            let firstTry = lessonPhase == .solving && lessonAttempts == 0 && !lessonHelped
            if lessonPhase != .revealed {
                notebookStore.update { $0.record(lesson, firstTry: firstTry, revealed: false) }
            }
            // Playing the answer after it was shown still counts as shown, not solved.
            if lessonPhase != .revealed { lessonPhase = .solved }
            celebrateCheckmate()
            // After the last position, or once the lesson has run past its time, a closing line ends the explanation.
            let closing = lessonPositionDone(lesson)
            let closed = { (text: String) in closing.isEmpty ? text : text + " " + closing }
            // With Claude as the coach, Claude explains why the move works, from the lines on the board.
            if settings.claudeChoosesMoves,
               let text = await claudeExplainsSolution(found: uci, from: applied.fenBefore, lesson: lesson, firstTry: firstTry) {
                Task { await coach.say(closed(text), source: "Claude") }
                return
            }
            // The lesson is over: the closing words aren't awaited, so Next lesson and Play on work while the coach talks.
            if ["focus", "review", "revisit"].contains(lesson.category ?? ""), lesson.playedSAN != nil {
                var parts = await ownMistakeExplanation(found: uci, from: applied.fenBefore, lesson: lesson, firstTry: firstTry)
                if !closing.isEmpty, !parts.isEmpty { parts[parts.count - 1].text = closed(parts[parts.count - 1].text) }
                // The coach plays the other side, so its pieces are "my" pieces.
                Task { await sayShowingLines(parts) }
            } else if lesson.category != nil {
                let line = (lesson.explanation ?? "That's it.")
                let text = (firstTry ? solvedOpener(firstTry: true) + " " : "") + line.replacingOccurrences(of: "That's it. ", with: "")
                // The line the lesson names plays on the board while the explanation is read, or else the answer's
                // continuation.
                let continuation = await analysis(of: applied.fenAfter, multiPV: 1)?.best?.moves ?? []
                let shown = lesson.shownUCIs ?? Array(([uci] + continuation).prefix(3))
                var parts = [ShownLine(text: text, fen: applied.fenBefore, moves: shown)]
                // Then what went wrong in the game: the board plays the student's move and what followed.
                if let mistake = lesson.mistake, !mistake.isEmpty {
                    parts.append(ShownLine(text: mistake, fen: lesson.fen, moves: lesson.gameLineUCIs ?? []))
                }
                parts[parts.count - 1].text = closed(parts[parts.count - 1].text)
                Task { await sayShowingLines(parts) }
            } else {
                let why = await reason(for: uci, from: applied.fenBefore, lesson: lesson)
                let habit = why.tactical ? (lesson.explanation?.components(separatedBy: ". ").dropFirst().joined(separator: ". ") ?? "") : ""
                let text = [solvedOpener(firstTry: firstTry), why.text, habit].filter { !$0.isEmpty }.joined(separator: " ")
                Task { await coach.say(closed(text)) }
            }
            return
        }

        lessonAttempts += 1
        await undoLessonMove()
        guard lessonAttempts < 4 else {
            await revealLessonAnswer()
            return
        }
        // Each wrong try brings the next hint, built from the answer, so the voice never has to guess one.
        let openers = ["Not quite.", "Not that one either.", "Still not it."]
        let hint = await nextPuzzleHint(tried: uci) ?? "Look again."
        isBusy = false
        Task { await coach.say(openers[min(lessonAttempts, openers.count) - 1] + " " + hint) }
    }

    /// The next hint for the puzzle on the board, one level further than the last.
    /// `tried` is the wrong move the player just played, so the hint doesn't point them back at what they tried.
    private func nextPuzzleHint(tried: String? = nil) async -> String? {
        let fen = game.fen
        let level = min(3, (hintLevels[fen] ?? 0) + 1)
        hintLevels[fen] = level
        if let tried, let answer = currentLessonAnswer, let snapshot = Snapshot(fen: fen),
           let triedFrom = Squares.parse(tried.prefix(2)), let answerFrom = Squares.parse(answer.prefix(2)),
           let triedTo = Squares.parse(tried.dropFirst(2).prefix(2)), let answerTo = Squares.parse(answer.dropFirst(2).prefix(2)) {
            // The right piece to the wrong square: say so, rather than naming the piece they already moved.
            if triedFrom == answerFrom {
                // Said once; the next try with the same piece hears where it goes.
                return level >= 2 ? await puzzleHint(level: 3) : "Right piece, but a different square."
            }
            // The same kind of piece, or a capture when the answer is a capture: the first hint would repeat what
            // they just tried, so the next one names the piece.
            let sameKind = snapshot[triedFrom]?.kind == snapshot[answerFrom]?.kind
            let bothCapture = snapshot[triedTo] != nil && snapshot[answerTo] != nil
            if level == 1, sameKind || bothCapture {
                hintLevels[fen] = 2
                return await puzzleHint(level: 2)
            }
        }
        return await puzzleHint(level: level)
    }

    /// Hints for the puzzle on the board, from its answer: first where to look (checks, captures, or the danger),
    /// then the piece, then what it does.
    private func puzzleHint(level: Int) async -> String? {
        guard let lesson = activeLesson, let answer = currentLessonAnswer, let snapshot = Snapshot(fen: game.fen),
              let from = Squares.parse(answer.prefix(2)), let to = Squares.parse(answer.dropFirst(2).prefix(2)),
              let piece = snapshot[from] else { return nil }
        let phrase = PlainDescriber.sentence(PlainDescriber(snapshot: snapshot, student: game.playerSide, notation: settings.teachNotation).piece(at: from))
        let captures = snapshot[to] != nil
        let checks = snapshot.applying(uci: answer)?.isInCheck(game.playerSide.opponent) == true
        switch level {
        case 1:
            if checks { return "Start with your checks." }
            if captures { return "Start with what you can take." }
            // A position from the student's own game is often about the danger they missed.
            if ["review", "focus", "revisit"].contains(lesson.category ?? ""),
               let passed = snapshot.passingTurn()?.fen, let line = await threatAnalysis(of: game.fen)?.best,
               let story = LineStoryteller.story(fen: passed, uci: line.moves, score: line.score), story.deliversMate || story.materialSwing >= 2,
               let threat = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: passed, student: game.playerSide) {
                return "Before you move, look at what I can do: " + threat
            }
            return "It's a \(piece.kind.rawValue) move."
        case 2:
            return "Look at \(phrase.prefix(1).lowercased() + phrase.dropFirst())."
        default:
            if checks { return "\(phrase) can give check." }
            if captures { return "\(phrase) can take something." }
            return "\(phrase) goes to the \(Squares.fileName(Squares.file(to))) file."
        }
    }

    /// Claude's explanation of a solved lesson position: what the right move does, from its line replayed on the
    /// board, and what the move from the student's game allowed. Nil when Claude isn't available or fails.
    /// Claude owning up to the coach's mistake after the student's reply: what was wrong, what was better, and
    /// whether the student made it pay.
    private func coachAdmitsMistake(_ slip: MoveReview, reply: String, studentReview: MoveReview?, onPurpose: Bool) async -> String? {
        guard let client = ClaudeClient.saved(endpoint: settings.claudeEndpoint, model: settings.claudeModel) else { return nil }
        let coach = game.playerSide.opponent
        var parts = ["My last move was \(slip.san) (\(SpokenNotation.speak(san: slip.san))), rated a \(slip.quality.title.lowercased()): it gave up about \(Int(slip.loss.rounded())) percentage points of winning chances."]
        if let best = await analysis(of: slip.fen, multiPV: 1)?.best, let first = best.moves.first, first != slip.uci,
           let bestSAN = SANFormatter.san(for: first, from: slip.fen) {
            parts.append("Better was \(bestSAN) (\(SpokenNotation.speak(san: bestSAN))). What it would have done, on the board: "
                         + CoachMoveChoice.inWords(Array(best.moves.prefix(5)), from: slip.fen, coach: coach).joined(separator: "; ") + ".")
        }
        if let after = fenAfter(slip.uci, from: slip.fen), let punish = await analysis(of: after, multiPV: 1)?.best {
            parts.append("What my move allowed, on the board: "
                         + CoachMoveChoice.inWords([slip.uci] + punish.moves.prefix(5), from: slip.fen, coach: coach).joined(separator: "; ") + ".")
            if let replySAN = SANFormatter.san(for: reply, from: after) {
                let found = punish.moves.first == reply || studentReview.map { [.best, .great, .excellent].contains($0.quality) } == true
                parts.append(found
                    ? "The student replied \(replySAN) (\(SpokenNotation.speak(san: replySAN))) and made my mistake pay."
                    : "The student replied \(replySAN) (\(SpokenNotation.speak(san: replySAN))), which missed the best way to punish it.")
            }
        }
        let schema: [String: Any] = ["type": "object", "properties": ["say": ["type": "string"]], "required": ["say"], "additionalProperties": false]
        self.coach.isThinking = true
        defer { self.coach.isThinking = false }
        do {
            let recent = self.coach.lines.filter { $0.source == "Claude" }.suffix(4).map(\.text)
            let message = PerspectiveRewriter.labeled(parts.joined(separator: "\n"), coach: coach) + "\n" + self.coach.levelGuidance + "\n" + CoachMoveChoice.cues(joke: false, recent: recent)
            let text = try await client.structured(system: onPurpose ? Self.easySystem : Self.admissionSystem, message: message, schema: schema)
            struct Answer: Decodable { let say: String }
            let say = try JSONDecoder().decode(Answer.self, from: Data(text.utf8)).say.trimmingCharacters(in: .whitespacesAndNewlines)
            gameLog.append("Claude owned up to \(slip.san): \(say)")
            return say.isEmpty ? nil : say
        } catch {
            gameLog.append("Claude couldn't own up to \(slip.san) (\(error.localizedDescription))")
            return nil
        }
    }

    static let easySystem = """
    You are a chess coach and also the student's opponent, sitting across the board. To play at the student's \
    level you chose a weaker move on purpose, and the student has just replied. In one or two short sentences, at \
    most 40 words in all, say \
    so lightly and warmly, the way a kind old coach would ("I went easy on you there", "I let you off lightly with \
    that one"), in your own words and never the same way twice. Then teach from it, using only the lines given: \
    what the stronger move was and what it would have done. If the student made the most of the chance, give them \
    credit; if they missed it, gently show what they could have played. Never apologize, confess or call it a trap. \
    Speak to the student as "you" and of your own pieces as "my". \(CoachMoveChoice.squareRule) Don't mention \
    Stockfish or the engine.
    """

    static let admissionSystem = """
    You are a chess coach and also the student's opponent, sitting across the board. Your last move was a mistake, \
    and the student has just replied. In one or two short sentences, at most 40 words in all, own up to it plainly \
    and teach from it: what \
    was wrong with it and what you should have played, using only the lines given. If the student made it pay, give \
    them credit for what they spotted. If they missed it, gently show what they could have played, so they learn the \
    pattern. Speak to the student as "you" and of your own pieces as "my". Calm and kind, no jokes this time. \
    \(CoachMoveChoice.squareRule) Don't mention Stockfish or the engine.
    """

    private func claudeExplainsSolution(found uci: String, from fen: String, lesson: Lesson, firstTry: Bool) async -> String? {
        guard let client = ClaudeClient.saved(endpoint: settings.claudeEndpoint, model: settings.claudeModel),
              let foundSAN = SANFormatter.san(for: uci, from: fen) else { return nil }
        let coach = game.playerSide.opponent
        var parts = ["Board before the student's move: " + PerspectiveRewriter.labeled(boardText(fen), coach: coach),
                     "The student found: \(foundSAN) (\(SpokenNotation.speak(san: foundSAN)))."]
        if let after = fenAfter(uci, from: fen), let line = await analysis(of: after, multiPV: 1)?.best {
            parts.append("What follows it, on the board: " + CoachMoveChoice.inWords([uci] + line.moves.prefix(5), from: fen, coach: coach).joined(separator: "; ")
                         + ". Score after it: \(line.score.negated.shortDescription) for the student.")
        }
        if let played = lesson.playedSAN, let playedUCI = GameSession.uci(forSAN: played, from: fen), let after = fenAfter(playedUCI, from: fen),
           let line = await analysis(of: after, multiPV: 1)?.best {
            parts.append("In the student's real game they played \(played) (\(SpokenNotation.speak(san: played))) here. What it allowed, on the board: "
                         + CoachMoveChoice.inWords([playedUCI] + line.moves.prefix(5), from: fen, coach: coach).joined(separator: "; ")
                         + ". Score after it: \(line.score.negated.shortDescription) for the student.")
        }
        if let explanation = lesson.explanation, !explanation.isEmpty {
            parts.append("The lesson's own checked explanation, for reference: " + PerspectiveRewriter.labeled(explanation, coach: coach))
        }
        parts.append(firstTry
            ? "They found it on the first try, on their own."
            : "They got there with help: a wrong try first, or a hint or explanation from you. Don't praise it as their own find or call it a first try; acknowledge it plainly and explain why it works.")
        parts.append(self.coach.claudeCues())
        let schema: [String: Any] = ["type": "object", "properties": ["say": ["type": "string"]], "required": ["say"], "additionalProperties": false]
        self.coach.isThinking = true
        defer { self.coach.isThinking = false }
        do {
            let text = try await client.structured(system: Self.solutionSystem, message: parts.joined(separator: "\n"), schema: schema)
            struct Answer: Decodable { let say: String }
            let say = try JSONDecoder().decode(Answer.self, from: Data(text.utf8)).say.trimmingCharacters(in: .whitespacesAndNewlines)
            return say.isEmpty ? nil : say
        } catch {
            gameLog.append("Claude couldn't explain the solution (\(error.localizedDescription)); using the lesson's text")
            return nil
        }
    }

    @ObservationIgnored private var solvedCount = 0

    /// A short word when a lesson position is solved, different each time.
    private func solvedOpener(firstTry: Bool) -> String {
        solvedCount += 1
        let words = firstTry
            ? ["Well found.", "Exactly.", "Good eye.", "Yes, that's the one.", "Nicely done.", "Spot on."]
            : ["That's it.", "There it is.", "Yes, that works.", "That's the move."]
        return words[solvedCount % words.count]
    }

    static let solutionSystem = """
    You are a chess coach. The student just solved a lesson position. In two or three short spoken sentences, say \
    why their move works and, when their real game is given, what the move they played there allowed. Read the \
    lines on the board move by move and say only what they show: what is attacked, taken, checked or won. Start \
    with a few words of praise on a first try, or a plain "that's it" kind of word otherwise, worded differently \
    from your recent lines. The lines name owners as "the coach" and "the \
    student" so you know whose piece is whose: speak to the student as "you", and of the opponent's pieces as "my" \
    (you were their opponent in that game). \(CoachMoveChoice.personality) \(CoachMoveChoice.squareRule) Don't mention Stockfish or the engine.
    """

    /// For a position from the player's own game: what goes wrong after the move they played, what the move they
    /// found does instead, and the habit that would have caught it.
    /// Something the coach says, with the line of moves the board plays out while it is said.
    struct ShownLine {
        var text: String
        var fen: String?
        var moves: [String] = []
        /// A move shown at the end only as an arrow, such as a threat that happens only if it is allowed.
        var threat: String?
    }

    private func ownMistakeExplanation(found uci: String, from fen: String, lesson: Lesson, firstTry: Bool) async -> [ShownLine] {
        var found = ShownLine(text: solvedOpener(firstTry: firstTry))
        var game = ShownLine(text: "")
        var habitLine = ShownLine(text: "")
        let describer = BriefBuilder(notation: settings.teachNotation)
        let player = self.game.playerSide
        // Long enough to see the point, short enough to follow: the move and two replies.
        let shownPlies = 3

        if let afterFound = fenAfter(uci, from: fen), let line = await analysis(of: afterFound, multiPV: 1)?.best {
            let score = line.score.negated
            found.fen = fen
            found.moves = Array(([uci] + line.moves).prefix(shownPlies))
            if let story = LineStoryteller.story(fen: fen, uci: [uci] + line.moves, score: score),
               story.deliversMate || story.materialSwing >= 2,
               let text = describer.explanation(of: story, from: fen, student: player) {
                found.text += " " + text
            } else if let exchange = ExchangeStory.story(fen: fen, line: [uci] + line.moves),
                      exchange.balance >= 0 || Self.centipawns(score) <= 0,
                      let san = SANFormatter.san(for: uci, from: fen) {
                // The right move still gives something up, so say what each side takes and what it adds up to,
                // and play the whole exchange on the board.
                let words = SpokenNotation.speak(san: san)
                let opening = words.prefix(1).uppercased() + words.dropFirst()
                let verdict = Self.verdict(score)
                found.text += " \(opening) \(verdict). \(exchange.text)"
                found.moves = exchange.moves
            } else if let san = SANFormatter.san(for: uci, from: fen) {
                let words = SpokenNotation.speak(san: san)
                found.text += " " + words.prefix(1).uppercased() + words.dropFirst() + " " + Self.verdict(score) + "."
                // A quiet move wins nothing at once, so say what it threatens or which natural reply falls for it,
                // and show exactly that on the board, not the engine's main line.
                if let idea = await quietMoveIdea(after: afterFound, describer: describer) {
                    found.text += " " + idea.text
                    found.moves = [uci] + idea.moves
                    found.threat = idea.threat
                } else {
                    found.moves = [uci]
                }
            }
        }

        var playedWasCapture = false
        if let san = lesson.playedSAN, let played = GameSession.uci(forSAN: san, from: fen), let playedFEN = fenAfter(played, from: fen),
           let reply = await analysis(of: playedFEN, multiPV: 1)?.best {
            playedWasCapture = san.contains("x")
            let words = SpokenNotation.speak(san: san)
            game.fen = fen
            game.moves = Array(([played] + reply.moves).prefix(shownPlies))
            if let story = LineStoryteller.story(fen: playedFEN, uci: reply.moves, score: reply.score),
               let text = describer.explanation(ofReply: story, to: played, before: fen, student: player) {
                let clause = PlainDescriber.clause(text).replacingOccurrences(of: " can now ", with: " could ")
                game.text = playedWasCapture ? "In the game, \(words) looked free, but then \(clause)" : "In the game, after \(words), \(clause)"
            } else {
                game.text = "\(words.prefix(1).uppercased() + words.dropFirst()) leaves you \(Self.balance(reply.score.negated))."
            }
        }

        // The habit behind the mistake comes now and then, at most once per lesson and never after a first-try
        // find, and in a different wording each time; after every position it would only be noise.
        let written = lesson.explanation?.components(separatedBy: ". ").dropFirst(2).joined(separator: ". ") ?? ""
        let theme = LessonBuilder.theme(ofHabit: written)
        let habit = playedWasCapture
            ? ["A piece that looks free can cost you more: before you take, check what your opponent can do right after.",
               "Before grabbing material, ask what your opponent could do in return."].randomElement() ?? ""
            : theme.map(LessonBuilder.anyHabit(for:)) ?? written
        let key = lesson.id + "|" + (theme ?? habit)
        if !habit.isEmpty, !firstTry, !habitsSaid.contains(key), Double.random(in: 0..<1) < 0.6 {
            habitsSaid.insert(key)
            habitLine.text = habit
        }
        return [found, game, habitLine].filter { !$0.text.isEmpty }
    }

    /// Says each part in turn while the board plays its line, so the moves can be followed by eye, not by ear.
    private func sayShowingLines(_ parts: [ShownLine]) async {
        for part in parts {
            let text = PerspectiveRewriter.firstPerson(part.text, coach: game.playerSide.opponent)
            if let fen = part.fen, !part.moves.isEmpty, settings.coachArrows {
                async let shown: Void = showLine(part.moves, from: fen, threat: part.threat)
                await coach.say(text)
                await shown
            } else {
                await coach.say(text)
            }
        }
    }

    /// Bumped whenever the board moves on, so a line still being shown stops instead of overwriting it.
    @ObservationIgnored private var previewGeneration = 0

    /// Plays `moves` from `fen` on the board, each first as an arrow, green for the player's and red for the coach's,
    /// then puts the board back as it was.
    private func showLine(_ moves: [String], from fen: String, threat: String? = nil) async {
        var moves = moves
        var fen = fen
        // A line that opens with the move just played on the board continues from where that piece stands,
        // instead of rewinding the board and playing the move again.
        if let last = game.moves.last, last.fenBefore == fen, moves.first == last.uci {
            moves.removeFirst()
            fen = last.fenAfter
        }
        var applied: [AppliedMove] = []
        var position = fen
        for uci in moves {
            guard let move = GameSession.appliedMove(uci, from: position) else { break }
            applied.append(move)
            position = move.fenAfter
        }
        guard !applied.isEmpty, canShowMoves, boardOpen else { return }
        // The threat is drawn from the position the line ends in; a move that isn't legal there is left out.
        let threatArrow = threat.flatMap { uci -> GuidanceArrow? in
            guard let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
                  Snapshot(fen: position)?[from]?.side == game.playerSide else { return nil }
            return GuidanceArrow(from: from, to: to, role: .idea)
        }
        previewGeneration += 1
        let generation = previewGeneration
        let lessonID = activeLesson?.id
        let example = activeLesson?.exampleIndex
        isPreviewing = true
        await boardScene.previewLine(applied, before: GameSession.placement(of: fen), restore: game.placement,
                                     lastMove: settings.highlightLastMove ? game.moves.last : nil,
                                     roles: applied.map { $0.side == game.playerSide ? .idea : .danger }, finalArrow: threatArrow) { [weak self] in
            guard let self else { return false }
            return self.previewGeneration == generation && self.activeLesson?.id == lessonID && self.activeLesson?.exampleIndex == example
        }
        if previewGeneration == generation {
            isPreviewing = false
            refreshCheck()
        } else if !isPreviewing {
            // Stopped because the board moved on; a move still finishing its animation mustn't be left behind.
            boardScene.reset(to: game.placement)
            boardScene.showLastMove(settings.highlightLastMove ? game.moves.last : nil)
        }
    }

    /// Habit tips already given in a lesson, by lesson and tip.
    @ObservationIgnored private var habitsSaid: Set<String> = []

    /// What a quiet move sets up, from the position after it: the threat it makes (what the player could do if the
    /// opponent did nothing) and the most natural capture for the opponent that loses to it. Empty when neither wins
    /// anything clear.
    /// The idea behind a quiet move, with the moves that show it: a threat, shown as an arrow because it only
    /// happens if the opponent lets it; or a trap, the tempting reply and what punishes it.
    struct QuietIdea {
        var text: String
        /// Moves to play after the quiet move: the trap's capture and its punishment.
        var moves: [String] = []
        /// A move to show only as an arrow at the end: the threat.
        var threat: String?
    }

    private func quietMoveIdea(after fen: String, describer: BriefBuilder) async -> QuietIdea? {
        let player = game.playerSide
        if let passed = Snapshot(fen: fen)?.passingTurn()?.fen, let threat = await threatAnalysis(of: fen)?.best,
           let story = LineStoryteller.story(fen: passed, uci: threat.moves, score: threat.score),
           story.deliversMate || story.materialSwing >= 2,
           let text = describer.explanation(of: story, from: passed, student: player) {
            // One idea is enough; a trap on top of the threat is more moves than anyone can follow by ear.
            return QuietIdea(text: "The threat is that " + PlainDescriber.clause(text), threat: threat.moves.first)
        }
        // Captures are the replies that look tempting; the one that loses most is the trap.
        let scratch = GameSession()
        guard scratch.start(from: fen, playerSide: player.opponent), let snapshot = Snapshot(fen: fen) else { return nil }
        let captures = scratch.legalMoveUCIs.filter { move in
            Squares.parse(move.dropFirst(2).prefix(2)).map { snapshot[$0] != nil } ?? false
        }
        var trap: (swing: Int, idea: QuietIdea)?
        for capture in captures.prefix(6) {
            guard let after = fenAfter(capture, from: fen), let reply = await analysis(of: after, multiPV: 1)?.best,
                  // Taking straight back on the same square is no trap, only a piece thrown away.
                  reply.moves.first.map({ $0.dropFirst(2).prefix(2) != capture.dropFirst(2).prefix(2) }) ?? false,
                  let story = LineStoryteller.story(fen: after, uci: reply.moves, score: reply.score),
                  story.deliversMate || story.materialSwing >= 2,
                  let text = describer.explanation(of: story, from: after, student: player),
                  let san = SANFormatter.san(for: capture, from: fen) else { continue }
            let swing = story.deliversMate ? 100 : story.materialSwing
            if trap == nil || swing > trap!.swing {
                trap = (swing, QuietIdea(text: "If I play \(SpokenNotation.speak(san: san)), \(PlainDescriber.clause(text))",
                                         moves: [capture] + Array(reply.moves.prefix(1))))
            }
        }
        return trap?.idea
    }

    /// What a found move achieves, from the player's side: "keeps you better", or "is the best try" when the
    /// position is worse anyway.
    static func verdict(_ score: EngineScore) -> String {
        switch score {
        case .mate(let moves): return moves > 0 ? "forces mate" : "is the best try in a lost position"
        case .centipawns(let value):
            switch value {
            case 300...: return "keeps you clearly winning"
            case 100..<300: return "keeps you better"
            case -99..<100: return "keeps the game level"
            case -149 ..< -99: return "is the best try, though you're still a little worse"
            case -299 ..< -149: return "is the best try, though you're still worse"
            default: return "is the best try in a hard position"
            }
        }
    }

    /// A score in centipawns, with mates counted as a large amount.
    static func centipawns(_ score: EngineScore) -> Int {
        switch score {
        case .centipawns(let value): value
        case .mate(let moves): moves > 0 ? 10_000 : -10_000
        }
    }

    /// A score from the player's side as a plain judgment, such as "level" or "losing".
    static func balance(_ score: EngineScore) -> String {
        switch score {
        case .mate(let moves): return moves > 0 ? "winning, with a forced mate" : "facing a forced mate"
        case .centipawns(let value):
            switch value {
            case 300...: return "clearly winning"
            case 100..<300: return "better"
            case -99..<100: return "level"
            case -299 ..< -99: return "worse"
            default: return "losing"
            }
        }
    }

    /// Why `uci` is strong in `fen`: checkmate, what it wins now, or what it threatens, followed by how Stockfish
    /// rates it against the move the player chose in their game. `tactical` is true when the move wins or threatens
    /// something concrete.
    private func reason(for uci: String, from fen: String, lesson: Lesson) async -> (text: String, tactical: Bool) {
        guard let afterFEN = fenAfter(uci, from: fen) else { return ("", false) }
        if case .checkmate? = game.outcome { return ("That's checkmate.", true) }
        let describer = BriefBuilder(notation: settings.teachNotation)
        var parts: [String] = []
        var tactical = false

        let after = await analysis(of: afterFEN, multiPV: 1)
        if let line = after?.best,
           let story = LineStoryteller.story(fen: fen, uci: [uci] + line.moves, score: line.score.negated),
           let text = describer.explanation(of: story, from: fen, student: game.playerSide) {
            parts.append(text)
            tactical = true
        } else if let passed = Snapshot(fen: afterFEN)?.passingTurn()?.fen,
                  let threat = await analysis(of: passed, multiPV: 1)?.best,
                  let story = LineStoryteller.story(fen: passed, uci: threat.moves, score: threat.score),
                  story.deliversMate || story.materialSwing >= 2,
                  let text = describer.explanation(of: story, from: passed, student: game.playerSide) {
            parts.append("It sets up a threat: " + PlainDescriber.clause(text))
            tactical = true
        }

        if let solved = after?.best?.score.negated {
            var comparison = "Stockfish rates the position \(Self.spoken(solved)) for you after it"
            if let san = lesson.playedSAN, let played = GameSession.uci(forSAN: san, from: fen),
               let playedFEN = fenAfter(played, from: fen), let playedScore = await analysis(of: playedFEN, multiPV: 1)?.best?.score.negated {
                comparison += ", and \(Self.spoken(playedScore)) after \(SpokenNotation.speak(san: san)), the move you played in the game"
            }
            parts.append(comparison + ".")
        }
        return (parts.joined(separator: " "), tactical)
    }

    /// A score from the player's side in words, for example "plus 1.4", "minus 0.3" or "a forced mate".
    static func spoken(_ score: EngineScore) -> String {
        switch score {
        case .centipawns(let value):
            let pawns = String(format: "%.1f", abs(Double(value)) / 100)
            return value >= 0 ? "plus \(pawns)" : "minus \(pawns)"
        case .mate(let moves) where moves > 0:
            return "a forced mate in \(moves)"
        case .mate:
            return "a forced mate against you"
        }
    }

    enum LessonVerdict { case solved, continues, wrong }

    /// Whether a lesson move solves it. Mate puzzles accept any mate, or any move that keeps a forced mate within
    /// the moves left; curriculum puzzles also accept any move the engine rates about as good as the answer.
    private func judgeLessonMove(_ uci: String, applied: AppliedMove, lesson: Lesson) async -> LessonVerdict {
        if lesson.mateIn != nil {
            if case .checkmate(let winner)? = game.outcome, winner == game.playerSide { return .solved }
            guard lessonMatesLeft > 1, let line = await analysis(of: applied.fenAfter, multiPV: 1)?.best,
                  case .mate(let moves) = line.score, moves < 0, -moves <= lessonMatesLeft - 1 else { return .wrong }
            return .continues
        }
        // A line of moves: each of the player's moves must be the next one of the line. A list of equally good
        // answers looks the same, so it is a line only when its second move is made by the opponent's piece.
        let line = lesson.solutionUCIs
        let isLine = line.count >= 3 && (lessonLineStep > 0 || isReplyLine(line, from: applied.fenBefore))
        if isLine {
            guard uci == line[lessonLineStep] else { return .wrong }
            if lessonLineStep + 2 < line.count {
                lessonLineStep += 2
                return .continues
            }
            return .solved
        }
        if lesson.solutionUCIs.contains(uci) { return .solved }
        if lesson.category != nil, let before = await analysis(of: applied.fenBefore, multiPV: 4) {
            if GameReviewer.goodMoves(in: before).contains(uci) { return .solved }
            // When the best move wins clearly, any move that also keeps a clear win is fine.
            let bestChance = before.best.map { WinProbability.forSideToMove($0.score) } ?? 0
            if bestChance >= 85, let after = await analysis(of: applied.fenAfter, multiPV: 1)?.best,
               100 - WinProbability.forSideToMove(after.score) >= 85 {
                return .solved
            }
        }
        return .wrong
    }

    /// Whether `line` is the player's move, the reply and so on, rather than a list of equally good answers: the
    /// piece making its second move, once the first is played, belongs to the opponent.
    private func isReplyLine(_ line: [String], from fen: String) -> Bool {
        guard line.count >= 3, let after = GameSession.appliedMove(line[0], from: fen)?.fenAfter,
              let snapshot = Snapshot(fen: after), let from = Squares.parse(line[1].prefix(2)),
              let mover = snapshot[from] else { return false }
        return mover.side != game.playerSide
    }

    /// Plays the reply a lesson's line expects.
    private func playLessonReply(_ uci: String) async {
        guard let applied = game.play(uci: uci) else { return }
        try? await Task.sleep(for: .milliseconds(400))
        await boardScene.apply(applied, settling: false, placement: game.placement)
        boardScene.showLastMove(settings.highlightLastMove ? applied : nil)
        refreshCheck()
    }

    /// The engine plays the defending side's best reply in a mate puzzle.
    private func playLessonDefence() async {
        guard let reply = await engine.analyze(fen: game.fen, multiPV: 1, movetimeMs: 600)?.best?.moves.first,
              let applied = game.play(uci: reply) else { return }
        try? await Task.sleep(for: .milliseconds(400))
        await boardScene.apply(applied, settling: false, placement: game.placement)
        boardScene.showLastMove(settings.highlightLastMove ? applied : nil)
        refreshCheck()
    }

    /// Shows and says the solution of the current drill.
    func revealLessonAnswer() async {
        guard !watching else { return }
        lessonHelped = true
        await CoachSession.$context.withValue(coach.epoch) {
            guard let lesson = activeLesson, let answer = currentLessonAnswer else { return }
            if lessonPhase == .solving {
                notebookStore.update { $0.record(lesson, firstTry: false, revealed: true) }
            }
            lessonPhase = .revealed
            let closing = lessonPositionDone(lesson)
            pointAt(answer)
            let san = lesson.solutionSAN.map { SpokenNotation.speak(san: $0) } ?? "the move I'm pointing at"
            await coach.say("The move is \(san). Play it on the board to see it, and we'll come back to this idea." + (closing.isEmpty ? "" : " " + closing))
        }
    }

    /// Continues the lesson position as a normal game against the engine.
    func playOnFromLesson() async {
        guard let lesson = activeLesson, lessonPhase == .solved || lessonPhase == .revealed else { return }
        // Kept so the student can go on with the lesson after playing the position out.
        pausedLesson = lesson
        endLessonState()
        gameSaved = true
        if !game.isPlayerTurn, game.outcome == nil {
            await opponentTurn(precomputed: nil)
        } else {
            await prepareTurn(after: nil)
        }
    }

    /// Curriculum lessons in the order they suit the player, with the ones already done last.
    var curriculumForPlayer: [Lesson] {
        let rating = library.latestChessComRating ?? currentOpponentRating
        var ordered = Curriculum.recommended(curriculum, for: rating)
        // Each lesson's own positions show the idea plainly; real puzzles a little above the player's level follow,
        // so it is practiced in positions as busy as their games.
        var usedPuzzles = Set<String>()
        ordered = ordered.map { Curriculum.withPuzzles($0, from: puzzleBank, rating: rating, used: &usedPuzzles) }
        // The category that matches the player's most common mistake comes first.
        let mistakes: String? = switch library.insights.topThemes.first?.theme {
        case "allowed_tactic"?, "missed_tactic"?, "hanging_piece"?, "missed_threat"?: "tactics"
        case "missed_mate"?, "allowed_mate"?, "back_rank"?: "checkmate"
        case "endgame_technique"?: "endgame"
        case "undeveloped_pieces"?, "early_queen"?: "strategy"
        default: nil
        }
        let focus = settings.focusCategory.isEmpty ? mistakes : settings.focusCategory
        if let focus {
            ordered = ordered.filter { $0.category == focus } + ordered.filter { $0.category != focus }
        }
        return ordered.filter { !library.completedLessonIDs.contains($0.id) } + ordered.filter { library.completedLessonIDs.contains($0.id) }
    }

    func nextLesson() async {
        if let current = activeLesson, lessonHasNextPosition {
            await startLesson(current.example(current.exampleIndex + 1))
            return
        }
        if let current = activeLesson, ["daily", "focus", "review", "revisit"].contains(current.category ?? "") {
            // After a lesson built for the student, the next most useful thing comes next.
            if let next = activities.first(where: { $0.id != current.id }) {
                await startActivity(next, greeting: nil)
            } else {
                endLessonState()
                await coach.say("That's everything on the plan for now. Play some games, and I'll find the next things to work on.")
            }
            return
        }
        if let current = activeLesson, let category = current.category {
            let next = curriculumForPlayer.first { $0.category == category && $0.id != current.id && !library.completedLessonIDs.contains($0.id) }
                ?? curriculumForPlayer.first { $0.id != current.id && !library.completedLessonIDs.contains($0.id) }
            if let next { await startLesson(next) } else { endLessonState() }
            return
        }
        guard let current = activeLesson else {
            if let first = library.openLessons.first { await startLesson(first) }
            return
        }
        if let next = library.lesson(after: current) {
            await startLesson(next)
        } else {
            endLessonState()
            await coach.say("That was the last lesson for now. Play a game, and I'll build new ones from it.")
        }
    }

    func endLesson() async {
        if let lesson = activeLesson { finishLessonEarly(lesson) }
        endLessonState()
        moveOn(to: "The lesson is over and you and the student are starting a normal game now.")
        await startNewGame()
    }

    /// Tells the live voice the activity changed, so it drops what it was saying and doesn't carry on about the
    /// last lesson's positions.
    private func moveOn(to situation: String) {
        // Anything still being worked out for the last position is dropped instead of spoken here.
        coach.newContext()
        if coach.conversationOn {
            coach.conversation.addContext("[Board] \(situation) Everything before this was a different position: don't talk about it any more, and don't finish anything you were saying about it.")
        }
    }

    /// Ending a review part-way still counts as having reviewed that game.
    private func finishLessonEarly(_ lesson: Lesson) {
        if lesson.category == "review", lesson.id.hasPrefix("review-") {
            let gameID = String(lesson.id.dropFirst("review-".count))
            if !notebookStore.notebook.reviewedGameIDs.contains(gameID) {
                notebookStore.update { $0.reviewedGameIDs.append(gameID) }
            }
        }
    }

    private func endLessonState() {
        stopWatching()
        Self.clearResumePoint()
        activeLesson = nil
        lessonPhase = .none
        ratingOverride = nil
        coach.focus = nil
    }

    private func undoLessonMove() async {
        try? await Task.sleep(for: .milliseconds(700))
        game.takeBack(plies: 1)
        boardScene.reset(to: game.placement)
        boardScene.showLastMove(settings.highlightLastMove ? game.moves.last : nil)
        refreshCheck()
    }

    private func pointAt(_ uci: String) {
        guard let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)) else { return }
        boardScene.showGuidance(CoachGuidance(marks: [], arrow: GuidanceArrow(from: from, to: to, role: .idea)))
    }

    // MARK: Reports

    /// Saves the current position and the coach's last line so the problem can be filed and fixed.
    func report(note: String? = nil) async {
        // A double tap saves one report, not two.
        if let last = lastReport, last.fen == game.fen, Date.now.timeIntervalSince(last.date) < 5, note == nil { return }
        lastReport = (game.fen, .now)
        let line = coach.latest
        reports.add(CoachReport(
            id: UUID().uuidString, date: .now, fen: game.fen, playerSide: game.playerSide,
            moves: game.moves.map(\.san), coachLine: line?.text, lessonTitle: activeLesson?.title,
            note: note?.isEmpty == false ? note : nil
        ))
        gameLog.append("Report saved: \(note ?? "no note")")
        await coach.say("Thanks. I saved this position and what I said, so it can be looked at.")
    }

    /// True while the microphone is taking down a question for Claude.
    private(set) var isAskingCoach = false { didSet { pauseLessonClock(isExploring || isAskingCoach) } }

    /// Starts listening for a question to Claude, or with only a Gemini key, opens a Gemini Live session that hears
    /// the question and answers out loud.
    func startQuestion() async {
        stopWatching()
        coach.stopSpeaking()
        // The question is heard on the device first, so the answer can be worked out with the engine from what was
        // asked: the moves and pieces it names. Gemini Live, which answers as it hears, is only the fallback.
        do {
            try await coach.listener.start()
            isAskingCoach = true
            Task { await sendQuestionWhenQuiet() }
        } catch {
            gameLog.append("The device couldn't listen (\(error.localizedDescription))")
            if ClaudeClient.saved(endpoint: settings.claudeEndpoint, model: settings.claudeModel) == nil,
               let key = KeychainStore.read(KeychainStore.geminiAccount)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                await askGeminiLive(key: key)
                return
            }
            statusMessage = error.localizedDescription
        }
    }

    /// Sends the question by itself once the student stops talking: after a short pause in what's being heard, or
    /// gives up quietly if nothing is said at all. Tapping Send still works at any time.
    private func sendQuestionWhenQuiet() async {
        let started = Date.now
        var lastText = ""
        var lastChange = Date.now
        while isAskingCoach {
            try? await Task.sleep(for: .milliseconds(250))
            let text = coach.listener.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if text != lastText {
                lastText = text
                lastChange = .now
            }
            let quiet = Date.now.timeIntervalSince(lastChange)
            if !text.isEmpty, quiet >= 1.8 {
                await finishQuestion()
                return
            }
            if text.isEmpty, Date.now.timeIntervalSince(started) >= 10 {
                // Nothing was said: stop listening without asking anything.
                await finishQuestion()
                return
            }
        }
    }

    /// Hears the question and answers it in one Gemini Live session, with the game notes, the board and the
    /// engine's lines as its instructions. The answer is shown as the coach's line once it has been spoken.
    /// The lesson on the board, for a question about it: its answer, the move from the game, and the coach's last
    /// explanation in full. Empty outside lessons.
    private func questionLessonContext() -> String {
        guard let lesson = activeLesson else { return "" }
        var parts = ["The student is doing a lesson, \"\(lesson.title)\", position \(lesson.exampleIndex + 1) of \(lesson.exampleCount)."]
        if let played = lesson.playedSAN { parts.append("In their game they played \(played) here, which was a mistake.") }
        if let answer = lesson.solutionSAN ?? lesson.fen.flatMap({ fen in lesson.solutionUCIs.first.flatMap { SANFormatter.san(for: $0, from: fen) } }) {
            parts.append("The lesson's answer is \(answer), a move for the student from the lesson's starting position.")
        }
        if let said = coach.lines.last(where: { $0.source != "You" })?.text {
            parts.append("What you last told them about it, in full: \"\(said)\" When they ask why, explain the concrete reason from the board and lines; don't just repeat it.")
        }
        return parts.joined(separator: " ")
    }

    /// The positions a question could be about: the board now; the position before the student's last move, with
    /// that move; and the lesson's starting position, with the move from their game.
    private func questionPositions() -> [QuestionFacts.Position] {
        var positions = [QuestionFacts.Position(fen: game.fen, label: "the position on the board now")]
        if let last = game.moves.last, last.side == game.playerSide {
            positions.append(QuestionFacts.Position(fen: last.fenBefore, label: "the position before it", move: (last.uci, "your last move")))
        }
        if let lesson = activeLesson, let fen = lesson.fen {
            let played = lesson.playedSAN.flatMap { GameSession.uci(forSAN: $0, from: fen) }.map { ($0, "the move you played in the game") }
            if fen == game.fen {
                positions[0].move = played
            } else if !positions.contains(where: { $0.fen == fen }) {
                positions.append(QuestionFacts.Position(fen: fen, label: "the lesson's starting position", move: played))
            }
        }
        return positions
    }

    /// What the engine shows about the moves, pieces and squares a question names, and the lesson's own facts for
    /// the position on the board.
    private func questionFacts(for question: String) async -> [String] {
        let engine = self.engine
        let worked = await QuestionFacts.lines(question: question, positions: questionPositions(), student: game.playerSide) { fen, multiPV, movetime in
            await engine.analyze(fen: fen, multiPV: multiPV, movetimeMs: movetime)
        }
        return (activeLesson?.facts ?? []) + worked
    }

    /// Stockfish's best lines from the board for a question, saying whose move each line starts with, so an answer
    /// never hands the coach's moves to the student as advice.
    private func questionEngineLines() async -> String {
        let lines = await analysis(of: game.fen, multiPV: 3)?.lines ?? []
        let studentToMove = game.sideToMove == game.playerSide
        let engine = lines.compactMap { line -> String? in
            let san = SANFormatter.san(for: Array(line.moves.prefix(6)), from: game.fen)
            guard !san.isEmpty else { return nil }
            let score = studentToMove ? line.score : line.score.negated
            return "\(san.joined(separator: " ")) (\(score.shortDescription) for the student)"
        }
        let student = game.playerSide.rawValue
        let coachSide = game.playerSide.opponent.rawValue
        if isExploring {
            // Both sides are the student's while exploring; the lines start with whoever is to move.
            return "The student is exploring the lesson position, moving both sides to see what would happen; \(game.sideToMove.rawValue) is to move. Stockfish's best lines from here, starting with \(game.sideToMove.rawValue)'s move: "
                + (engine.isEmpty ? "none" : engine.map { $0.replacingOccurrences(of: "for the student)", with: "for \(game.sideToMove.rawValue))") }.joined(separator: "; "))
        }
        let turn = studentToMove
            ? "The student plays \(student) and it is the student's turn. Stockfish's best lines from here, each starting with a move for the student: "
            : "The student plays \(student), but it is your turn as the coach (\(coachSide) to move). Stockfish's best lines from here, each starting with one of your own moves, not the student's. The student has just moved, so never offer these as moves for them: "
        return turn + (engine.isEmpty ? "none" : engine.joined(separator: "; "))
    }

    /// What Gemini Live is told before the student asks a question: the coach's instructions, the game notes, the
    /// board and Stockfish's lines from the position on the board.
    func liveAskContext() async -> String {
        let engine = await questionEngineLines()
        let style = settings.coachVoiceStyle.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            Self.questionSystem,
            PerspectiveRewriter.labeled(gameNotesText(), coach: game.playerSide.opponent),
            "Board now: " + PerspectiveRewriter.labeled(boardText(game.fen), coach: game.playerSide.opponent),
            engine,
            questionLessonContext(),
            coach.claudeCues(),
            "The student will ask you a question out loud. Listen, then answer it out loud in one to three short sentences, as \(style.isEmpty ? GeminiSpeech.defaultStyle : style), at a natural conversational pace. Say only the answer.",
        ].joined(separator: "\n")
    }

    private func askGeminiLive(key: String) async {
        isAskingCoach = true
        noteHelp()
        let epoch = coach.epoch
        let context = await liveAskContext()
        #if DEBUG
        GeminiSpeech.record("ASK context:\n\(context)")
        #endif
        let models = await GeminiLiveSpeech.liveModels(key: key)
        // The button reads Stop for the whole question and answer; while Gemini works out the answer the coach shows
        // he's thinking.
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                coach.isThinking = coach.liveAsk.isWaiting
            }
        }
        defer {
            watcher.cancel()
            isAskingCoach = false
            coach.isThinking = false
        }
        do {
            let answer = try await coach.liveAsk.ask(context: context, voice: settings.geminiVoiceName, key: key, models: models)
            let heard = coach.liveAsk.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty { gameLog.append("Coach (You): \(heard)") }
            guard coach.epoch == epoch, let answer else {
                // A stopped answer is kept too: stopping is itself a sign the answer wasn't what was wanted.
                let partial = coach.liveAsk.answerSoFar.trimmingCharacters(in: .whitespacesAndNewlines)
                if !heard.isEmpty { logQuestion(heard, answer: "(stopped by the player) " + partial, answeredBy: "Gemini Live") }
                return
            }
            gameLog.append("Gemini Live answered")
            if !heard.isEmpty { logQuestion(heard, answer: answer, answeredBy: "Gemini Live") }
            coach.showSpokenLine(answer, source: "Gemini")
        } catch {
            gameLog.append("Gemini Live couldn't answer (\(error.localizedDescription))")
            guard coach.epoch == epoch else { return }
            await coach.say("Sorry, I couldn't work that out just now. Ask me again in a moment.")
        }
    }

    /// Keeps a spoken question with its answer and where on the board it was asked.
    private func logQuestion(_ question: String, answer: String, answeredBy: String, facts: [String]? = nil) {
        let lesson = activeLesson
        questionLog.record(QuestionLog.Entry(
            id: UUID().uuidString,
            date: Date.now.ISO8601Format(),
            device: QuestionLog.device,
            question: question,
            answer: answer,
            answeredBy: answeredBy,
            fen: game.fen,
            playerSide: game.playerSide.rawValue,
            moveNumber: game.moves.count / 2 + 1,
            lastMove: game.moves.last?.san,
            lesson: lesson?.title,
            lessonID: lesson?.id,
            lessonPosition: lesson.map { $0.exampleIndex + 1 },
            facts: facts
        ))
    }

    /// Stops listening and has Claude answer what was asked, from the game notes, the board and the engine.
    func finishQuestion() async {
        // A Gemini Live question ends when Gemini hears a long pause; Stop ends it sooner, or stops the answer.
        if isAskingCoach, coach.liveAsk.isListening || coach.liveAsk.isWaiting || coach.liveAsk.isSpeaking {
            coach.liveAsk.finish()
            return
        }
        await CoachSession.$context.withValue(coach.epoch) {
            guard isAskingCoach else { return }
            isAskingCoach = false
            let question = await coach.listener.stop().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return }
            noteHelp()
            gameLog.append("Coach (You): \(question)")
            // Claude answers when it is reachable, otherwise Gemini with a saved Gemini key.
            let claude = ClaudeClient.saved(endpoint: settings.claudeEndpoint, model: settings.claudeModel)
            let gemini = claude == nil ? GeminiClient.saved() : nil
            guard claude != nil || gemini != nil else { return }
            let answerer = claude != nil ? "Claude" : "Gemini"
            coach.isThinking = true
            let engine = await questionEngineLines()
            let factsStarted = Date.now
            let facts = await questionFacts(for: question)
            gameLog.append("Question facts: \(facts.count) in \(String(format: "%.1f", Date.now.timeIntervalSince(factsStarted))) s")
            let coachSide = game.playerSide.opponent
            let factsText = facts.isEmpty ? "" : "Facts worked out for this question, each checked with Stockfish:\n"
                + facts.map { "- " + PerspectiveRewriter.labeled($0, coach: coachSide) }.joined(separator: "\n")
            let message = [
                PerspectiveRewriter.labeled(gameNotesText(), coach: coachSide),
                "Board now: " + PerspectiveRewriter.labeled(boardText(game.fen), coach: coachSide),
                engine,
                questionLessonContext(),
                factsText,
                "The student asks: \"\(question)\"",
                coach.claudeCues(),
            ].filter { !$0.isEmpty }.joined(separator: "\n")
            #if DEBUG
            GeminiSpeech.record("ASK message:\n\(message)")
            #endif
            let schema: [String: Any] = [
                "type": "object", "properties": ["say": ["type": "string"]], "required": ["say"], "additionalProperties": false,
            ]
            let started = Date.now
            coach.isThinking = true
            defer { coach.isThinking = false }
            do {
                let text: String
                if let claude {
                    text = try await claude.structured(system: Self.questionSystem, message: message, schema: schema)
                } else if let gemini {
                    text = try await gemini.structured(system: Self.questionSystem, message: message, schema: schema)
                } else {
                    return
                }
                struct Answer: Decodable { let say: String }
                let answer: Answer
                do {
                    answer = try JSONDecoder().decode(Answer.self, from: Data(text.utf8))
                } catch {
                    GeminiSpeech.record("answer wasn't the expected JSON: \(text.prefix(300))")
                    throw error
                }
                gameLog.append("\(answerer) answered in \(String(format: "%.1f", Date.now.timeIntervalSince(started))) s")
                logQuestion(question, answer: answer.say, answeredBy: answerer, facts: facts)
                await coach.say(answer.say, source: answerer)
            } catch {
                gameLog.append("\(answerer) couldn't answer (\(error.localizedDescription))")
                await coach.say("Sorry, I couldn't think that through just now. Ask me again in a moment.")
            }
        }
    }

    static let questionSystem = """
    You are a chess coach and also the student's opponent, sitting across the board. Answer the student's question \
    in one to three short spoken sentences, from your notes on the game, the board facts and Stockfish's lines you \
    are given. Work out on the board what a line shows before you describe it, and never claim anything the board \
    and lines don't support. When facts were worked out for the question, answer from them: say what happens in the \
    line, naming the pieces and squares, and how it compares with the best move when that helps. Questions are \
    often about the student's last move or the move from their game, and those facts say so. Never call a piece \
    defended or undefended, or a move good or bad, against what the facts say. If the facts and lines don't settle \
    the question, say what they do show and that you aren't sure of the rest. The notes name owners as "the coach" and "the student" only so you know whose piece is \
    whose: speak to the student as "you" and of your own pieces as "my". \(CoachMoveChoice.personality) \(CoachMoveChoice.squareRule) Don't \
    mention Stockfish or the engine unless they ask what the computer thinks, and don't reveal your own next move \
    unless they ask for a hint.
    """

    /// Starts listening for the player's description of a problem.
    func startReportNote() async {
        coach.stopSpeaking()
        do {
            try await coach.listener.start()
            isRecordingReport = true
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// Stops listening and saves the report with what the player said.
    func finishReportNote() async {
        guard isRecordingReport else { return }
        isRecordingReport = false
        let note = await coach.listener.stop()
        await report(note: note)
    }

    // MARK: Saved games

    /// The current game as a record, with think times and the engine's verdicts on the player's moves.
    private func currentRecord(result: GameRecord.Result) -> GameRecord {
        let reviewByPly = Dictionary(reviews.map { ($0.ply, $0) }, uniquingKeysWith: { first, _ in first })
        let moves = game.moves.enumerated().map { index, move -> MoveRecord in
            let ply = index + 1
            var record = MoveRecord(ply: ply, side: move.side, san: move.san, uci: move.uci, fenBefore: move.fenBefore, thinkSeconds: thinkTimes[ply])
            if let review = reviewByPly[ply] {
                record.quality = review.quality
                record.loss = review.loss
                record.bestUCI = review.options.first?.uci
                record.bestSAN = review.options.first?.san
                record.goodUCIs = moveGoodUCIs[ply] ?? []
                record.themes = moveThemes[ply] ?? []
                record.phase = Snapshot(fen: move.fenBefore).map { FeatureExtractor.phase(of: $0) }
            }
            return record
        }
        return GameRecord(
            id: "app-\(Int(gameStartedAt.timeIntervalSince1970))",
            source: .app, date: gameStartedAt, playerSide: game.playerSide,
            opponentName: currentRival?.name ?? (settings.opponentFullStrength ? "Stockfish" : "Stockfish \(currentOpponentRating)"),
            opponentRating: settings.opponentFullStrength ? nil : currentOpponentRating,
            result: result, openingName: currentOpening?.name, moves: moves, isReviewed: true
        )
    }

    /// Saves a game the player is leaving unfinished, when it got far enough to learn from.
    private func saveGameIfWorthKeeping() {
        guard gameStarted, !gameSaved, activeLesson?.kind != .drill, activeLesson?.kind != .openingRepair,
              game.moves.count >= 12 else { return }
        gameSaved = true
        library.add(currentRecord(result: .unfinished))
        updateProfile { $0.recordGameFinished() }
        rebuildLessons()
    }

    /// Saves the finished game, adjusts the opponent, rebuilds lessons, and returns what the coach says about it.
    static func result(of outcome: GameOutcome, for player: Side) -> GameRecord.Result {
        switch outcome {
        case .checkmate(let winner): winner == player ? .win : .loss
        case .draw: .draw
        }
    }

    private func saveFinishedGame(result: GameRecord.Result) -> [String] {
        guard !gameSaved else { return [] }
        gameSaved = true
        let record = currentRecord(result: result)
        library.add(record)

        var notes: [String] = []
        if let accuracy = record.accuracy { notes.append("Your accuracy was \(Int(accuracy.rounded())) percent.") }
        if let worst = record.playerMoves.filter({ ($0.quality?.severity ?? 0) >= 3 }).max(by: { ($0.loss ?? 0) < ($1.loss ?? 0) }),
           let best = worst.bestSAN {
            notes.append("The key moment was move \((worst.ply + 1) / 2), \(SpokenNotation.speak(san: worst.san)), where \(SpokenNotation.speak(san: best)) was better. It's in your lessons now.")
        }
        // How the game went on what the student is working on, the way a coach who knows them would put it.
        if let focus = focusAreas.first, record.playerMoves.count >= 15 {
            let times = record.playerMoves.filter { $0.themes.contains(focus.theme) && ($0.quality?.severity ?? 0) >= 3 }.count
            let topic = LessonBuilder.themeTitle(focus.theme).lowercased()
            // Only a clean game shows a habit taking hold; a loss full of other mistakes is no moment for praise.
            let serious = record.playerMoves.filter { ($0.quality?.severity ?? 0) >= 3 }.count
            if times == 0, serious <= 1, result != .loss {
                notes.append("And on \(topic), the thing we're working on: not one slip this game. That's the habit taking hold.")
            } else if times == 0, serious >= 2 {
                notes.append("You made \(serious) big mistakes this game, of a different kind from \(topic), the thing we're working on.")
            } else if times >= 2 {
                notes.append("\(topic.prefix(1).uppercased() + topic.dropFirst()) came up \(times) times again, so we'll keep working on it.")
            }
        }
        // A tournament game goes into the week's table.
        if let rival = currentRival { notes += recordRivalResult(result, against: rival) }
        if settings.adaptiveOpponent, ratingOverride == nil, !settings.opponentFullStrength {
            let old = settings.adaptiveRating
            settings.adaptiveRating = OpponentPicker.adjustedRating(old, after: result, accuracy: record.accuracy)
            if settings.adaptiveRating > old { notes.append("Next game your opponent will be a little stronger.") }
        }
        // A tip from this game's most common kind of mistake, in place of any word about an easier opponent.
        let mistakeThemes = record.playerMoves.filter { ($0.quality?.severity ?? 0) >= 3 }.compactMap(\.themes.first)
        if let theme = Dictionary(grouping: mistakeThemes, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            let lead = ["One tip for next game:", "Something to try next game:", "For next time:"].randomElement() ?? "For next time:"
            notes.append(lead + " " + LessonBuilder.anyHabit(for: theme))
        }
        rebuildLessons()
        if let lesson = activeLesson, lesson.kind == .themedGame {
            notebookStore.update { $0.notePlayed(lesson) }
            endLessonState()
        }
        return notes
    }

    // MARK: Live conversation

    /// The tools the conversation model can call to check facts with the engine and point at the board.
    static let conversationTools: [RealtimeConversation.Tool] = [
        .init(name: "get_position", description: "The current game: which side the student plays, whose turn it is, the moves so far, the evaluation from the student's side, and the opening.",
              parameters: ["type": "object", "properties": [String: Any]()]),
        .init(name: "best_moves", description: "Stockfish's top three moves in the current position with evaluations from the student's side and a plain explanation of the best one.",
              parameters: ["type": "object", "properties": [String: Any]()]),
        .init(name: "analyze_move", description: "Stockfish's verdict on one move: how good it is, the evaluation after it, the opponent's best answer explained in plain words, and the best move instead.",
              parameters: ["type": "object", "properties": [
                  "move": ["type": "string", "description": "The move in SAN (Nf3, exd5, O-O) or from and to squares (g1f3)."],
                  "position": ["type": "string", "enum": ["now", "before_my_last_move"], "description": "Where the move is played from. Defaults to now."],
              ], "required": ["move"]]),
        .init(name: "opponent_threats", description: "What you, the student's opponent, threaten if the student ignores it, explained in plain words.",
              parameters: ["type": "object", "properties": [String: Any]()]),
        .init(name: "review_my_last_move", description: "How the student's last move rated against Stockfish's top choices, and what you said about it.",
              parameters: ["type": "object", "properties": [String: Any]()]),
        .init(name: "explain_my_move", description: "Your own last move as the student's opponent: what it does, what it threatens, and whether it was the engine's top choice or a deliberately modest training move.",
              parameters: ["type": "object", "properties": [String: Any]()]),
        .init(name: "remember", description: "Keeps a note about the student for future sessions: a goal, something they find hard, how they like to play or be coached, or how they feel about their chess. One short sentence in the third person.",
              parameters: ["type": "object", "properties": [
                  "note": ["type": "string", "description": "The note, for example \"Wants to reach 1300 in blitz by spring.\""],
                  "kind": ["type": "string", "enum": ["goal", "struggle", "preference", "said"], "description": "What kind of note it is."],
              ], "required": ["note"]]),
        .init(name: "app_action", description: "Does what the student asks of the app: start a new game, take back their last move, replay the last move, give a hint, go to the next lesson or position, end the lesson, show the answer to a puzzle, play on from a lesson position, open the menu, or play your strongest move next (play_best_move) when the student wants to see what the engine would do.",
              parameters: ["type": "object", "properties": [
                  "action": ["type": "string", "enum": ["new_game", "undo", "replay", "hint", "next", "end_lesson", "show_answer", "play_on", "open_menu", "play_best_move"]],
              ], "required": ["action"]]),
        .init(name: "show_move", description: "Shows a move on the board with an arrow and by playing it out briefly. Use it whenever you suggest a move.",
              parameters: ["type": "object", "properties": [
                  "move": ["type": "string", "description": "The move in SAN or from and to squares."],
                  "position": ["type": "string", "enum": ["now", "before_my_last_move"], "description": "Where the move is played from. Defaults to now."],
              ], "required": ["move"]]),
    ]

    /// Answers a conversation tool call with engine facts, as JSON text.
    func conversationTool(_ name: String, arguments: [String: Any]) async -> String {
        let fen = (arguments["position"] as? String) == "before_my_last_move"
            ? (game.moves.last { $0.side == game.playerSide }?.fenBefore ?? game.fen)
            : game.fen
        var result: [String: Any]
        switch name {
        case "get_position":
            result = positionFacts()
        case "best_moves" where isSolvingPuzzle, "show_move" where isSolvingPuzzle:
            result = puzzleFacts()
        case "best_moves":
            if fen == game.fen, !game.isPlayerTurn, game.outcome == nil {
                result = ["error": "It is your turn as the student's opponent. Don't reveal your own next move; talk about the idea or the danger instead. If the student asks you to play your strongest move so they can see it, call app_action with play_best_move."]
            } else {
                result = await bestMoveFacts(in: fen)
            }
        case "analyze_move":
            result = await moveFacts(arguments["move"] as? String ?? "", in: fen)
        case "opponent_threats":
            result = await threatFacts()
        case "review_my_last_move":
            result = await lastMoveFacts()
        case "explain_my_move":
            result = lastOpponentFacts.isEmpty ? ["error": "You haven't moved yet this game."] : lastOpponentFacts
        case "app_action":
            result = appAction(arguments["action"] as? String ?? "")
        case "remember":
            let note = arguments["note"] as? String ?? ""
            let kind = CoachNotebook.Note.Kind(rawValue: arguments["kind"] as? String ?? "") ?? .said
            notebookStore.update { $0.remember(note, kind: kind) }
            gameLog.append("Coach remembered (\(kind.rawValue)): \(note)")
            result = ["remembered": true]
        case "show_move":
            if isSolvingPuzzle {
                result = ["error": "Nothing is shown during a lesson puzzle: the student finds the move. If they want help, call app_action with hint."]
            } else {
                // A move the voice talks about is often from just before the last move: it is shown from there,
                // rather than reported as illegal, which the voice would then repeat to the student.
                let text = arguments["move"] as? String ?? ""
                let earlier = [game.moves.last?.fenBefore, game.moves.dropLast().last?.fenBefore].compactMap { $0 }
                let found = ([fen] + earlier.filter { $0 != fen }).lazy.compactMap { position in
                    self.parseMove(text, in: position).map { (uci: $0, fen: position) }
                }.first
                if let found {
                    if found.fen == game.fen, let from = Squares.parse(found.uci.prefix(2)) {
                        coach.noteAdvice(squares: [from], moves: [found.uci], ply: game.moves.count)
                    }
                    // The app may already be showing this move; showing it twice in a row only confuses.
                    let key = found.fen + found.uci
                    if lastShownMove?.key != key || Date.now.timeIntervalSince(lastShownMove?.date ?? .distantPast) > 8 {
                        lastShownMove = (key, .now)
                        Task { await showBetterMove(found.uci, from: found.fen) }
                    }
                    result = found.fen == fen ? ["shown": true]
                        : ["shown": true, "shown_from": "the position before the last move, where it was legal"]
                } else {
                    result = ["error": "Couldn't show that move. Don't tell the student anything about whether it is legal; if it matters, check it with analyze_move.",
                              "legal_moves_now": legalSAN(in: fen)]
                }
            }
        default:
            result = ["error": "Unknown tool \(name)."]
        }
        let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Claude's pick from Stockfish's top five, with what it says before playing it. Nil when Claude isn't set up,
    /// fails, or the engine has a forced mate (which is always played).
    private func claudeChoosesMove() async -> (uci: String, say: String)? {
        guard let client = ClaudeClient.saved(endpoint: settings.claudeEndpoint, model: settings.claudeModel) else {
            gameLog.append("Claude chooses moves is on, but no Claude credential is saved; the engine chooses")
            return nil
        }
        guard let analysis = await analysis(of: game.fen, multiPV: 5) else { return nil }
        if case .mate(let moves)? = analysis.best?.score, moves > 0, moves <= 3 { return nil }
        // The rating-limited engine sets the strength: Claude chooses among moves about as strong as its move, so it
        // plays at the student's level instead of picking Stockfish's best every time.
        var pool = analysis.lines
        if opponentElo != nil, let levelMove = await engine.chooseMove(fen: game.fen, elo: opponentElo, movetimeMs: opponentThinkTime) {
            var levelScore = pool.first { $0.moves.first == levelMove }.map { GameStanding.centipawns($0.score) }
            if levelScore == nil, let after = fenAfter(levelMove, from: game.fen), let reply = await self.analysis(of: after, multiPV: 1)?.best {
                let score = reply.score.negated
                pool.append(EngineLine(rank: pool.count + 1, depth: reply.depth, score: score, moves: [levelMove] + reply.moves))
                levelScore = GameStanding.centipawns(score)
            }
            if let levelScore {
                pool = pool.filter { line in
                    let value = GameStanding.centipawns(line.score)
                    return line.moves.first == levelMove || (value <= levelScore + 60 && value >= levelScore - 150)
                }
                gameLog.append("Claude: \(pool.count) candidates near the level move \(levelMove)")
            }
        }
        var candidates = CoachMoveChoice.candidates(from: EngineAnalysis(fen: analysis.fen, lines: pool), student: game.playerSide,
                                                    best: analysis.best?.score)
        // A capture the student can answer by taking back gets that line too, so Claude never calls defended
        // material free.
        for index in candidates.indices.prefix(3) {
            let uci = candidates[index].uci
            guard let before = Snapshot(fen: analysis.fen), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
                  before[to] != nil, let afterFEN = fenAfter(uci, from: analysis.fen), let after = Snapshot(fen: afterFEN),
                  let taker = after.legalAttackers(of: to, by: game.playerSide).min(by: { (after[$0]?.kind.tradeValue ?? 0) < (after[$1]?.kind.tradeValue ?? 0) })
            else { continue }
            let promotes = after[taker]?.kind == .pawn && (Squares.rank(to) == 0 || Squares.rank(to) == 7)
            let back = Squares.name(taker) + Squares.name(to) + (promotes ? "q" : "")
            guard let backFEN = fenAfter(back, from: afterFEN), let reply = await self.analysis(of: backFEN, multiPV: 1)?.best else { continue }
            candidates[index].ifTakenBack = (CoachMoveChoice.inWords([uci, back] + reply.moves.prefix(3), from: analysis.fen, coach: game.playerSide.opponent),
                                             reply.score)
        }
        guard !candidates.isEmpty else { return nil }
        let bestSAN = analysis.best?.moves.first.flatMap { SANFormatter.san(for: $0, from: analysis.fen) }
        let message = CoachMoveChoice.message(notes: PerspectiveRewriter.labeled(gameNotesText(), coach: game.playerSide.opponent),
                                              candidates: candidates, studentRating: library.latestChessComRating ?? settings.adaptiveRating,
                                              theme: activeLesson?.trainerTheme, bestSAN: bestSAN)
            + "\n" + coach.claudeCues()
        let started = Date.now
        InAppBridge.onStep = { [weak self] step in self?.gameLog.append(step) }
        coach.isThinking = true
        defer { coach.isThinking = false }
        gameLog.append("Claude: choosing the coach's move from \(candidates.count) candidates through \(client.endpoint == ClaudeClient.genAIBridgeInApp ? "GenAIBridge in this app" : client.endpoint)")
        do {
            let text = try await client.structured(system: CoachMoveChoice.system, message: message,
                                                   schema: CoachMoveChoice.jsonSchema(for: candidates))
            let choice = try JSONDecoder().decode(CoachMoveChoice.Choice.self, from: Data(text.utf8))
            let seconds = String(format: "%.1f", Date.now.timeIntervalSince(started))
            guard let picked = CoachMoveChoice.chosen(choice, from: candidates) else {
                gameLog.append("Claude chose \(choice.move), which isn't a candidate; the engine chooses")
                return nil
            }
            let rank = (candidates.firstIndex { $0.uci == picked.uci } ?? 0) + 1
            gameLog.append("Claude chose \(picked.san), candidate \(rank) of \(candidates.count), in \(seconds) s: \(choice.say)")
            lastClaudeChoice = "Chosen by Claude: candidate \(rank) of \(candidates.count), \(seconds) s"
            // A move marked as a mistake was a choice to play at the student's level, not an accident.
            if picked.isMistake { easyPlies.insert(game.moves.count + 1) }
            // A trap is explained after the student's reply; the bait is the reply the line expects.
            if !picked.isMistake, let trap = choice.trap?.trimmingCharacters(in: .whitespacesAndNewlines), !trap.isEmpty {
                let bait = analysis.lines.first { $0.moves.first == picked.uci }?.moves.dropFirst().first
                pendingTrap = (game.moves.count + 1, trap, bait)
                gameLog.append("Claude set a trap: \(trap)")
            } else {
                pendingTrap = nil
            }
            return (picked.uci, choice.say)
        } catch {
            gameLog.append("Claude couldn't choose a move (\(error.localizedDescription)); the engine chooses")
            return nil
        }
    }

    /// Whether the opponent should think its move through out loud: always, never, or for moves that matter.
    private func shouldThinkAloud(about uci: String) -> Bool {
        switch settings.thinkAloud {
        case .never: return false
        case .always: return true
        case .importantMoves:
            guard let before = Snapshot(fen: game.fen), let to = Squares.parse(uci.dropFirst(2).prefix(2)) else { return false }
            let capture = before[to] != nil
            let check = before.applying(uci: uci)?.isInCheck(before.sideToMove.opponent) ?? false
            let tactic = TacticsDetector.motifs(for: uci, in: before).contains { $0.kind != .capture && $0.kind != .check }
            let answeringThreat = priorThreatUCI != nil || before.isInCheck(before.sideToMove)
            // Not like clockwork, and not on every move: a third of the moves that matter, rarely a quiet one, and
            // never on two moves in a row.
            guard game.moves.count - lastThinkAloudPly > 2 else { return false }
            return capture || check || tactic || answeringThreat ? Double.random(in: 0..<1) < 0.33 : Double.random(in: 0..<1) < 0.05
        }
    }

    /// The opponent weighs its move out loud, then the move is played. Stockfish has already chosen the move; the
    /// voice explains the choice and the alternatives it passed over.
    private func thinkAloud(before uci: String, showingBest: Bool = false) async {
        let fen = game.fen
        guard let before = Snapshot(fen: fen), let san = SANFormatter.san(for: uci, from: fen) else { return }
        var facts: [String: Any] = [
            "you_will_play": san,
            "in_words": SpokenNotation.speak(san: san),
            "described": PlainDescriber(snapshot: before, student: game.playerSide, notation: settings.teachNotation).move(uci),
        ]
        let ideas = TacticsDetector.motifs(for: uci, in: before).map(\.detail)
        if !ideas.isEmpty { facts["what_it_does"] = ideas }
        let features = FeatureExtractor.features(of: before)
        let coachScore = analysisCache[fen]?.analysis.best?.score
        facts["your_plan"] = GameNotes.plan(for: game.playerSide.opponent, snapshot: before, features: features, score: coachScore, line: nil, guide: nil)
        facts["how_the_game_stands"] = GameStanding.describe(score: coachScore?.negated, phase: features.phase)
        let describer = PlainDescriber(snapshot: before, student: game.playerSide, notation: settings.teachNotation)
        var choices: [(ThinkStyle, Double)] = [(.reason, 3), (.brief, 1.5), (.plan, 1.5), (.principle, 1)]

        if let analysis = await analysis(of: fen, multiPV: 3), let best = analysis.best, let bestUCI = best.moves.first {
            let chosenChance = analysis.lines.first { $0.moves.first == uci }.map { WinProbability.forSideToMove($0.score) }
            let bestChance = WinProbability.forSideToMove(best.score)
            if bestUCI != uci { facts["coach_played_its_best"] = false }
            if bestUCI != uci, bestChance - (chosenChance ?? 0) >= 8, let bestSAN = SANFormatter.san(for: bestUCI, from: fen) {
                var strongest: [String: Any] = ["move": bestSAN, "in_words": SpokenNotation.speak(san: bestSAN), "described": describer.move(bestUCI)]
                if let story = LineStoryteller.story(fen: fen, uci: best.moves, score: best.score),
                   let why = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: fen, student: game.playerSide) {
                    strongest["the_problem_it_would_cause"] = why
                }
                facts["strongest_move"] = strongest
                choices.append((.holdBack, 3))
            }
            let others = analysis.lines.compactMap { $0.moves.first }.filter { $0 != uci && $0 != bestUCI }.prefix(2).compactMap { other -> [String: String]? in
                guard let otherSAN = SANFormatter.san(for: other, from: fen) else { return nil }
                return ["move": otherSAN, "in_words": SpokenNotation.speak(san: otherSAN), "described": describer.move(other)]
            }
            if !others.isEmpty {
                facts["other_candidates"] = others
                choices.append((.options, 2))
            }
        }
        if let threat = priorThreatUCI, let threatSAN = SANFormatter.san(for: threat, from: Snapshot(fen: fen)?.passingTurn()?.fen ?? fen) {
            facts["the_student_was_threatening"] = threatSAN
            choices.append((.answerThreat, 2.5))
        }
        // A weighted draw that never repeats the last style, so the coach doesn't sound the same move after move.
        let pool = choices.filter { $0.0 != lastThinkStyle }
        var pick = Double.random(in: 0..<pool.map(\.1).reduce(0, +))
        let style = pool.first { pick -= $0.1; return pick < 0 }?.0 ?? .reason
        lastThinkStyle = style
        let instruction = showingBest
            ? "The student asked to see your strongest move. Say that this is the move you'd play at full strength, then explain exactly what it does and what it threatens, from the facts, so they see the problem. Three short sentences at most."
            : style.instruction
        let recent = coach.recentTexts.suffix(3).map { "\"\($0.prefix(90))\"" }.joined(separator: ", ")
        let message = "[Think] It's your turn to move. You have decided to play this move: \(Self.sentence(facts)). Think out loud before you play it. \(instruction) "
            + "Name every move in words so it can be drawn on the board. Use fresh, specific wording about this position: never say \"weighing\", \"options\", \"flashy\", \"simple\" or \"straightforward\", and don't reuse the phrasing of your recent lines (\(recent)). "
            + "Where it fits, connect the move to your plan and to how the game stands, as a player who has been in this game from the start. "
            + "Say it once, as a single message. Don't call tools; the move is played as you finish."
        await coach.thinkAloud(message)
    }

    @ObservationIgnored private var lastThinkStyle: ThinkStyle?

    /// The ways the opponent can think out loud before a move, picked at random so it varies.
    enum ThinkStyle {
        case reason, brief, plan, principle, options, holdBack, answerThreat

        var instruction: String {
            switch self {
            case .reason: "Give the one concrete reason for this move in a sentence or two, then say the move."
            case .brief: "Just a few words, like a player muttering at the board, then say the move."
            case .plan: "Say what this move prepares for your next few moves, in a sentence or two, then say the move."
            case .principle: "Tie this move to a general idea the student can reuse, in a sentence or two, then say the move."
            case .options: "Name one or two of the other candidates and what each would do, so the student sees your choices, then say which you play and why. Three short sentences at most."
            case .holdBack: "First tell the student the strongest move here and the problem it would cause them, so they learn to watch for it. Then say you'll go easier on them and play your move instead, and say it. Three short sentences at most."
            case .answerThreat: "Say what the student was threatening and how this move deals with it, in a sentence or two, then say the move."
            }
        }
    }

    /// The board in plain facts: where every piece stands, whose turn it is, what each side can capture right now,
    /// which checks are available, and which pieces are loose. Lets the conversation answer simple questions about
    /// the board without asking the engine.
    func boardFacts(_ fen: String) -> [String: Any] {
        guard let snapshot = Snapshot(fen: fen) else { return [:] }
        func pieces(_ side: Side) -> String {
            let order: [PieceKind] = [.king, .queen, .rook, .bishop, .knight, .pawn]
            return order.flatMap { kind in
                snapshot.squares(of: side).filter { snapshot[$0]?.kind == kind }.map { "\(kind.rawValue) \(Squares.name($0))" }
            }.joined(separator: ", ")
        }
        /// Legal captures and checks for `side`, as if it were that side's turn.
        func options(for side: Side) -> (captures: [String], checks: [String]) {
            let position = side == snapshot.sideToMove ? snapshot : snapshot.passingTurn()
            guard let position else { return ([], []) }
            let scratch = GameSession()
            guard scratch.start(from: position.fen, playerSide: side) else { return ([], []) }
            var captures: [String] = []
            var checks: [String] = []
            for from in position.squares(of: side) {
                guard let mover = position[from] else { continue }
                for to in scratch.legalTargets(from: from) {
                    let uci = Squares.name(from) + Squares.name(to)
                    if let victim = position[to] {
                        var text = "\(mover.kind.rawValue) \(Squares.name(from)) takes \(victim.kind.rawValue) \(Squares.name(to))"
                        // Taking a defended piece with a more valuable one loses material, like a queen taking a guarded pawn.
                        if mover.kind.value > victim.kind.value,
                           position.applying(uci: uci).map({ !$0.attackers(of: to, by: side.opponent).isEmpty }) == true {
                            text += " (the \(victim.kind.rawValue) is defended, so this loses the \(mover.kind.rawValue))"
                        }
                        captures.append(text)
                    }
                    if position.applying(uci: uci)?.isInCheck(side.opponent) == true {
                        checks.append("\(mover.kind.rawValue) \(Squares.name(from)) to \(Squares.name(to))")
                    }
                }
            }
            return (captures, checks)
        }
        // Keyed by seat rather than color: the coach plays the other side, and speaks of those pieces as its own.
        let student = game.playerSide
        let coach = student.opponent
        let studentOptions = options(for: student)
        let coachOptions = options(for: coach)
        let loose = (TacticsDetector.loosePieces(of: coach, in: snapshot) + TacticsDetector.loosePieces(of: student, in: snapshot))
            .compactMap { square in snapshot[square].map { "\($0.side == coach ? "coach's" : "student's") \($0.kind.rawValue) \(Squares.name(square))" } }
        /// Which pieces are still at home, so questions about development are answered from the board, not guessed.
        func development(_ side: Side) -> [String: Any] {
            let back = side == .white ? "1" : "8"
            let homes: [(String, PieceKind)] = [("b", .knight), ("g", .knight), ("c", .bishop), ("f", .bishop)]
            let undeveloped = homes.compactMap { file, kind -> String? in
                guard let square = Squares.parse(file + back), let piece = snapshot[square], piece.side == side, piece.kind == kind else { return nil }
                return "\(kind.rawValue) \(file)\(back)"
            }
            let kingSquare = snapshot.kingSquare(of: side)
            let castled = kingSquare.map { ["g", "c", "b", "h"].contains(Squares.name($0).prefix(1)) && Squares.name($0).hasSuffix(back) } ?? false
            let rooks = snapshot.squares(of: side).filter { snapshot[$0]?.kind == .rook }.map { Squares.name($0) }
            return [
                "knights_and_bishops_still_on_starting_squares": undeveloped.isEmpty ? ["none"] : undeveloped,
                "king": kingSquare.map { "\(Squares.name($0))\(castled ? ", castled" : "")" } ?? "?",
                "rooks": rooks,
            ]
        }
        /// Every legal move of the student's pieces, by piece, so suggestions never send a piece to a blocked square.
        func destinations(_ side: Side) -> [String] {
            guard let position = side == snapshot.sideToMove ? snapshot : snapshot.passingTurn() else { return [] }
            let scratch = GameSession()
            guard scratch.start(from: position.fen, playerSide: side) else { return [] }
            return position.squares(of: side).compactMap { from in
                guard let piece = position[from], piece.kind != .pawn || !scratch.legalTargets(from: from).isEmpty else { return nil }
                let targets = scratch.legalTargets(from: from).map(Squares.name).sorted()
                return "\(piece.kind.rawValue) \(Squares.name(from)): \(targets.isEmpty ? "can't move" : targets.joined(separator: " "))"
            }
        }
        return [
            "student_legal_moves_by_piece": destinations(student),
            "student_development": development(student),
            "coach_development": development(coach),
            "turn": snapshot.sideToMove == student ? "student" : "coach",
            "student_plays": student.rawValue,
            "coach_plays": coach.rawValue,
            "your_pieces_as_the_coach": pieces(coach),
            "student_pieces": pieces(student),
            "coach_can_capture": coachOptions.captures,
            "student_can_capture": studentOptions.captures,
            "coach_checks": coachOptions.checks,
            "student_checks": studentOptions.checks,
            "loose_or_underdefended": loose,
        ]
    }

    /// The coach's notes on the game so far: score and phase, material, how the game has gone, the position's
    /// features, both plans, threats and what was said. Sent after every move, replacing the last notes, so the
    /// voice knows the whole game without asking the engine.
    func gameNotesText() -> String {
        let student = game.playerSide
        let turns = game.moves.enumerated().map { index, move -> GameNotes.Turn in
            let ply = index + 1
            // The cached analysis is from the side to move after the move: the opponent of the mover.
            let score = analysisCache[move.fenAfter]?.analysis.best.map { move.side == student ? $0.score.negated : $0.score }
            let quality = (move.side == student ? reviews : coachReviews).first { $0.ply == ply }?.quality
            return GameNotes.Turn(moveNumber: Int(move.fenBefore.split(separator: " ").last ?? "1") ?? 1, side: move.side, san: move.san,
                                  scoreAfter: score, quality: quality, leftAChance: giftPlies.contains(ply))
        }
        var threats: [String] = []
        if let passed = Snapshot(fen: game.fen)?.passingTurn()?.fen, let line = threatCache[passed]?.best,
           let story = LineStoryteller.story(fen: passed, uci: line.moves, score: line.score), story.deliversMate || story.materialSwing >= 2,
           let why = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: passed, student: student) {
            threats.append(why)
        }
        let features = Snapshot(fen: game.fen).map(FeatureExtractor.features(of:))
        return GameNotes.text(GameNotes.Inputs(
            playerSide: student, fen: game.fen, turns: turns, opening: currentOpening?.name,
            openingIdeas: currentOpening.flatMap { knowledge.ideas(forOpeningNamed: $0.family) ?? knowledge.ideas(forOpeningNamed: $0.name) },
            endgameGuide: features?.endgameType.flatMap { knowledge.guide(for: $0) },
            lines: analysisCache[game.fen]?.analysis.lines ?? [], threats: threats,
            remarks: coach.lines.suffix(4).map { GameNotes.Remark(byStudent: $0.source == "You", text: $0.text) }
        ))
    }

    /// Writes the notes to the game log when testing, so they can be checked without the live voice.
    private func logNotesForTesting() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "RealChessLogNotes") { gameLog.append("Notes:\n" + gameNotesText()) }
        #endif
    }

    /// The board facts as compact text for the conversation's context.
    func boardText(_ fen: String) -> String {
        Self.sentence(boardFacts(fen))
    }

    /// What the opponent's move did, why, and how it compared with the engine's best.
    private func opponentMoveFacts(_ move: AppliedMove, threat: EngineAnalysis?) -> [String: Any] {
        var facts: [String: Any] = [
            "move": move.san,
            "in_words": SpokenNotation.speak(san: move.san),
            "you_play": game.playerSide.opponent.rawValue,
        ]
        if let before = Snapshot(fen: move.fenBefore) {
            let ideas = TacticsDetector.motifs(for: move.uci, in: before).map(\.detail)
            if !ideas.isEmpty { facts["what_it_does"] = ideas }
            facts["described"] = PlainDescriber(snapshot: before, student: game.playerSide, notation: settings.teachNotation).move(move.uci)
        }
        if let passed = Snapshot(fen: move.fenAfter)?.passingTurn()?.fen, let line = threat?.best,
           let story = LineStoryteller.story(fen: passed, uci: line.moves, score: line.score),
           story.deliversMate || story.materialSwing >= 2,
           let why = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: passed, student: game.playerSide) {
            facts["what_you_threaten_next"] = why
        }
        if let best = analysisCache[move.fenBefore]?.analysis.best, let bestUCI = best.moves.first {
            if bestUCI == move.uci {
                facts["coach_played_its_best"] = true
            } else if let bestSAN = SANFormatter.san(for: bestUCI, from: move.fenBefore) {
                facts["coach_played_its_best"] = false
                facts["coach_stronger_move_was"] = bestSAN
            }
        }
        return facts
    }

    /// A compact sentence from move facts, for the conversation's context.
    static func sentence(_ facts: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private func positionFacts() -> [String: Any] {
        var moves: [String] = []
        for (index, move) in game.moves.enumerated() {
            moves.append(index % 2 == 0 ? "\(index / 2 + 1). \(move.san)" : move.san)
        }
        var facts: [String: Any] = [
            "student_plays": game.playerSide.rawValue,
            "turn": game.isPlayerTurn ? "student" : (game.outcome == nil ? "coach" : "game over"),
            "moves": moves.suffix(30).joined(separator: " "),
            "fen": game.fen,
        ]
        if let best = analysisCache[game.fen]?.analysis.best {
            let score = game.sideToMove == game.playerSide ? best.score : best.score.negated
            facts["evaluation_for_student"] = score.shortDescription
        }
        if let opening = currentOpening?.name { facts["opening"] = opening }
        if let outcome = game.outcome { facts["result"] = outcome.summary(for: game.playerSide) }
        if let lesson = activeLesson { facts["lesson"] = lesson.title }
        if isSolvingPuzzle { facts["puzzle"] = puzzleFacts() }
        facts["board"] = boardFacts(game.fen)
        return facts
    }

    /// True while the student is working out a lesson puzzle, when the coach must not give the answer away.
    var isSolvingPuzzle: Bool {
        guard let lesson = activeLesson, lesson.kind != .themedGame else { return false }
        return lessonPhase == .solving
    }

    /// What the coach may say during a puzzle: the goal and a nudge toward the right piece, never the move.
    private func puzzleFacts() -> [String: Any] {
        var facts: [String: Any] = [
            "puzzle_in_progress": true,
            "rule": "The student is solving this puzzle. Don't name, show or hint at the answer move, and don't solve it for them. If they ask for help, give the nudge below in your own words; if they want the answer, tell them to press Show answer.",
        ]
        if let lesson = activeLesson {
            facts["lesson"] = lesson.title
            facts["goal"] = lesson.intro
        }
        if let answer = currentLessonAnswer, let from = Squares.parse(answer.prefix(2)),
           let piece = Snapshot(fen: game.fen)?[from] {
            facts["nudge"] = "Look at what your \(piece.kind.rawValue) on \(Squares.name(from)) can do."
        }
        return facts
    }

    private func bestMoveFacts(in fen: String) async -> [String: Any] {
        guard let analysis = await analysis(of: fen, multiPV: 3), let snapshot = Snapshot(fen: fen) else { return ["error": "No analysis."] }
        let studentToMove = snapshot.sideToMove == game.playerSide
        let options: [[String: Any]] = analysis.lines.compactMap { line in
            guard let first = line.moves.first, let san = SANFormatter.san(for: first, from: fen) else { return nil }
            let score = studentToMove ? line.score : line.score.negated
            return ["move": san, "evaluation_for_student": score.shortDescription, "line": SANFormatter.san(for: Array(line.moves.prefix(5)), from: fen).joined(separator: " ")]
        }
        var facts: [String: Any] = ["side_to_move": studentToMove ? "student" : "coach", "top_moves": options]
        if let best = analysis.best, let story = LineStoryteller.story(fen: fen, uci: best.moves, score: best.score),
           let why = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: fen, student: game.playerSide) {
            facts["why_the_best_move_works"] = why
        }
        return facts
    }

    private func moveFacts(_ text: String, in fen: String) async -> [String: Any] {
        guard let uci = parseMove(text, in: fen) else {
            // The student often asks about the other side's options or an earlier moment: try those positions.
            let lastOpponent = game.moves.last { $0.side != game.playerSide }
            let lastStudent = game.moves.last { $0.side == game.playerSide }
            let alternatives: [(String, String)] = [
                lastOpponent.map { ($0.fenBefore, "the position before your last move (\($0.san)), as an alternative to it") },
                lastStudent.map { ($0.fenBefore, "the position before the student's last move (\($0.san)), as an alternative to it") },
            ].compactMap { $0 }
            for (alternative, description) in alternatives where alternative != fen {
                if parseMove(text, in: alternative) != nil {
                    var facts = await moveFacts(text, in: alternative)
                    facts["evaluated_in"] = description
                    return facts
                }
            }
            let side = Snapshot(fen: fen)?.sideToMove == .white ? "White" : "Black"
            return ["error": "\(text) is not a legal move in the current position, where it is \(side)'s turn, nor just before the last two moves.",
                    "board": boardFacts(fen)]
        }
        guard let before = await analysis(of: fen, multiPV: 3), let afterFEN = fenAfter(uci, from: fen) else { return ["error": "No analysis."] }
        let after = await analysis(of: afterFEN, multiPV: 1)
        let assessment = MoveClassifier.assess(before: before, after: after, playedUCI: uci)
        var facts: [String: Any] = [
            "move": SANFormatter.san(for: uci, from: fen) ?? uci,
            "verdict": assessment.quality.title,
            "winning_chances_lost_percent": Int(assessment.loss.rounded()),
        ]
        if let score = after?.best?.score.negated {
            facts["evaluation_after_for_mover"] = score.shortDescription
            // Mate is the one result that must never be misread, so it is said in plain words.
            let moverIsStudent = Snapshot(fen: fen)?.sideToMove == game.playerSide
            if case .mate(let moves) = score, moves < 0, let reply = after?.best?.moves.first,
               let replySAN = SANFormatter.san(for: reply, from: afterFEN) {
                facts["allows_checkmate"] = moverIsStudent
                    ? "Yes. After this move the coach can checkmate the student in \(-moves), starting with \(SpokenNotation.speak(san: replySAN))."
                    : "Yes. After this move the student can checkmate the coach in \(-moves), starting with \(SpokenNotation.speak(san: replySAN))."
            } else if case .mate(let moves) = score, moves > 0 {
                facts["forces_checkmate"] = "Yes, in \(moves)."
            }
        }
        if let best = assessment.bestSAN, assessment.bestUCI != uci {
            facts["best_move_instead"] = best
            facts["best_move_instead_in_words"] = SpokenNotation.speak(san: best)
        }
        let describer = BriefBuilder(notation: settings.teachNotation)
        if let reply = after?.best, let story = LineStoryteller.story(fen: afterFEN, uci: reply.moves, score: reply.score) {
            facts["coach_best_reply"] = SANFormatter.san(for: Array(reply.moves.prefix(4)), from: afterFEN).joined(separator: " ")
            if let why = describer.explanation(of: story, from: afterFEN, student: game.playerSide) { facts["what_the_coach_can_do_then"] = why }
        }
        if let line = after?.best, let story = LineStoryteller.story(fen: fen, uci: [uci] + line.moves, score: line.score.negated),
           let why = describer.explanation(of: story, from: fen, student: game.playerSide) {
            facts["what_the_move_does"] = why
        }
        return facts
    }

    private func threatFacts() async -> [String: Any] {
        // On the opponent's own turn its threat is simply its best move now.
        if !game.isPlayerTurn, game.outcome == nil {
            guard let line = await analysis(of: game.fen, multiPV: 1)?.best,
                  let story = LineStoryteller.story(fen: game.fen, uci: line.moves, score: line.score) else { return ["threat": "none found"] }
            let why = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: game.fen, student: game.playerSide)
            let serious = story.deliversMate || story.materialSwing >= 2
            return [
                "serious": serious,
                "threat": why ?? (serious ? "You can win material." : "Nothing serious."),
                "note": "It is your turn. Warn the student about the danger without naming your move.",
            ]
        }
        guard let passed = Snapshot(fen: game.fen)?.passingTurn()?.fen, let threat = await threatAnalysis(of: game.fen)?.best,
              let story = LineStoryteller.story(fen: passed, uci: threat.moves, score: threat.score) else {
            return ["threat": "none found"]
        }
        let why = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: passed, student: game.playerSide)
        let serious = story.deliversMate || story.materialSwing >= 2
        return [
            "serious": serious,
            "threat": why ?? (serious ? "The opponent would win material." : "Nothing serious."),
            "line": SANFormatter.san(for: Array(threat.moves.prefix(4)), from: passed).joined(separator: " "),
        ]
    }

    private func lastMoveFacts() async -> [String: Any] {
        guard let review = reviews.last else { return ["error": "The student hasn't moved yet this game."] }
        var facts: [String: Any] = [
            "move": review.san,
            "verdict": review.quality.title,
            "rank": review.rankDescription,
            "stockfish_top_moves": review.options.map { "\($0.san) \($0.score.shortDescription)" },
            "coach_said": coach.latest?.text ?? "",
        ]
        if let why = lastStudentMoveWhy, why.ply == review.ply { facts["why"] = why.facts }
        // What follows the move, and what the better move does, so "why was that bad?" has a concrete answer.
        let detail = await moveFacts(review.san, in: review.fen)
        for key in ["what_the_coach_can_do_then", "coach_best_reply", "allows_checkmate", "best_move_instead", "best_move_instead_in_words"] {
            if let value = detail[key] { facts[key] = value }
        }
        if let best = review.options.first, best.uci != review.uci,
           let after = fenAfter(best.uci, from: review.fen), let line = await analysis(of: after, multiPV: 1)?.best,
           let story = LineStoryteller.story(fen: review.fen, uci: [best.uci] + line.moves, score: line.score.negated),
           let idea = BriefBuilder(notation: settings.teachNotation).explanation(of: story, from: review.fen, student: game.playerSide) {
            facts["what_the_better_move_does"] = idea
        }
        return facts
    }

    /// Engine notation for a move given as SAN or as from and to squares, if it is legal in `fen`.
    private func parseMove(_ text: String, in fen: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "0-0", with: "O-O")
        let lower = trimmed.lowercased().replacingOccurrences(of: "-", with: "")
        if lower.count >= 4, lower.count <= 5, let from = Squares.parse(lower.prefix(2)), Squares.parse(lower.dropFirst(2).prefix(2)) != nil,
           GameSession.appliedMove(lower, from: fen) != nil, Snapshot(fen: fen)?[from] != nil {
            return lower
        }
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        for candidate in [trimmed, trimmed.prefix(1).uppercased() + trimmed.dropFirst(), compact, compact.prefix(1).uppercased() + compact.dropFirst()] {
            if let uci = GameSession.uci(forSAN: candidate, from: fen), GameSession.appliedMove(uci, from: fen) != nil { return uci }
        }
        // Spoken forms such as "bishop takes f7 check" or "knight to g5".
        for mention in SpokenMoveParser.mentions(in: trimmed) {
            if let uci = SpokenMoveParser.resolve(mention, in: fen) { return uci }
        }
        // Two squares, as in "queen from f3 takes bishop on g4": the first is where the piece stands, the last where it goes.
        let squares = lower.matches(of: /[a-h][1-8]/).map { String($0.output) }
        if squares.count >= 2, let first = squares.first, let last = squares.last, first != last,
           GameSession.appliedMove(first + last, from: fen) != nil {
            return first + last
        }
        return nil
    }

    private func legalSAN(in fen: String) -> [String] {
        guard let snapshot = Snapshot(fen: fen) else { return [] }
        let scratch = GameSession()
        guard scratch.start(from: fen, playerSide: snapshot.sideToMove) else { return [] }
        return snapshot.squares(of: snapshot.sideToMove).flatMap { square in
            scratch.legalTargets(from: square).compactMap { SANFormatter.san(for: Squares.name(square) + Squares.name($0), from: fen) }
        }
    }

    /// Switches who coaches and reconnects the live voice to match.
    func setCoachMode(_ mode: CoachMode) {
        guard settings.coachMode != mode else { return }
        settings.coachMode = mode
        gameLog.append("Coach mode: \(mode.title)")
        Task { await restartConversation() }
    }

    /// A binding for the coach mode pickers.
    var coachModeBinding: Binding<CoachMode> {
        Binding(get: { self.settings.coachMode }, set: { self.setCoachMode($0) })
    }

    /// Reconnects so a new voice or model takes effect now; a session's voice can't change once it has spoken.
    func restartConversation() async {
        coach.conversation.stop()
        guard boardOpen else { return }
        await startConversationIfEnabled()
    }

    @ObservationIgnored private var reconnectTimes: [Date] = []

    /// Reconnects the live voice after the connection dropped, at most three times in ten minutes.
    private func reconnectConversation() async {
        reconnectTimes = reconnectTimes.filter { Date.now.timeIntervalSince($0) < 600 }
        guard boardOpen, reconnectTimes.count < 3 else {
            gameLog.append("Conversation: not reconnecting; the built-in voice carries on")
            return
        }
        reconnectTimes.append(.now)
        try? await Task.sleep(for: .seconds(2))
        gameLog.append("Conversation: reconnecting after the connection dropped")
        await startConversationIfEnabled()
        if coach.conversationOn {
            coach.conversation.addContext("[Board] The connection dropped for a moment and is back. Current board: \(boardText(game.fen))")
        }
    }

    /// Starts the live conversation when the realtime voice is on and a key is saved.
    func startConversationIfEnabled() async {
        guard settings.liveVoiceActive, RealtimeConversation.hasKey else { return }
        let conversation = coach.conversation
        conversation.model = settings.realtimeModel
        // The reading-only voices don't exist for the live model.
        conversation.voiceName = CoachSettings.realtimeVoices.contains(settings.realtimeVoiceName) ? settings.realtimeVoiceName : "echo"
        conversation.onDisconnected = { [weak self] in
            Task { @MainActor in await self?.reconnectConversation() }
        }
        conversation.toolHandler = { [weak self] name, json in
            let arguments = json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return await self?.conversationTool(name, arguments: arguments) ?? "{}"
        }
        await conversation.start(
            instructions: PromptBuilder.conversationInstructions(
                learningNotation: settings.teachNotation, style: settings.coachStyle,
                memory: notebookStore.notebook.summary(records: library.records, focus: focusAreas)
                    + "\n" + coach.levelGuidance
            ),
            tools: Self.conversationTools
        )
    }

    // MARK: Coach requests

    func requestHint() async {
        guard !watching else { return }
        noteHelp()
        await CoachSession.$context.withValue(coach.epoch) {
            guard canPlayerMove else { return }
            if isSolvingPuzzle, let hint = await nextPuzzleHint() {
                await coach.say(hint)
                return
            }
            let fen = game.fen
            let level = min(3, (hintLevels[fen] ?? 0) + 1)
            hintLevels[fen] = level
            let now = await analysis(of: fen, multiPV: 3)
            // A puzzle is about the student's own chance, so the opponent's threats aren't the hint there.
            let threat = isSolvingPuzzle ? nil : await threatAnalysis(of: fen)
            guard let moment = builder.build(MomentInputs(
                kind: .hint, playerSide: game.playerSide, fen: fen, analysisNow: now, threatAnalysis: threat,
                gameFENs: game.fens, previousOpening: currentOpening, hintLevel: level, recentCoachLines: coach.recentTexts
            ), profile: profileStore.profile) else { return }
            await coach.respond(to: moment, ply: game.moves.count)
        }
    }

    // MARK: Hands on the pieces

    #if os(visionOS)
    func dragChanged(_ value: EntityTargetValue<DragGesture.Value>) {
        pieceDragChanged(
            target: value.entity,
            start: { value.convert(value.startLocation3D, from: .local, to: self.boardScene.boardRoot) },
            location: { value.convert(value.location3D, from: .local, to: self.boardScene.boardRoot) }
        )
    }

    func dragEnded(_ value: EntityTargetValue<DragGesture.Value>) {
        pieceDragEnded(target: value.entity)
    }
    #endif

    /// Moves a held piece; `start` and `location` give the hand's position in the board's space.
    func pieceDragChanged(target: Entity, start: () -> SIMD3<Float>?, location: () -> SIMD3<Float>?) {
        guard let entity = boardScene.pieceEntity(for: target) else { return }
        if drag == nil {
            guard canPlayerMove,
                  let square = boardScene.square(of: entity),
                  game.piece(at: square)?.side == game.playerSide
            else { return }
            guard let start = start() else { return }
            let targets = game.legalTargets(from: square)
            drag = PieceDrag(entity: entity, from: square, grabOffset: entity.position - start, targets: Set(targets))
            coach.clearGuidance()
            if settings.trainingAids {
                boardScene.showMarkers(targets)
            }
            if settings.teachNotation {
                boardScene.showSquareNames(origin: square, targets: [])
            }
        }
        guard let drag, drag.entity === entity else { return }
        guard let hand = location() else { return }
        var position = hand + drag.grabOffset
        // Carrying a piece away replaces a piece chosen by tapping.
        if selectedSquare != nil, simd_distance(position, BoardGeometry.position(of: drag.from)) > 0.012 { clearSelection() }
        position.y = max(BoardGeometry.boardTop + 0.002, position.y)
        entity.position = position
        if settings.teachNotation {
            let square = BoardGeometry.square(at: position)
            let legal = square.map { $0 == drag.from || drag.targets.contains($0) } ?? false
            boardScene.showHover(square: square, piecePosition: position, legal: legal)
        }
    }

    func pieceDragEnded(target: Entity) {
        guard let drag, boardScene.pieceEntity(for: target) === drag.entity else { return }
        self.drag = nil
        boardScene.clearMarkers()
        boardScene.clearSquareNames()
        if let target = BoardGeometry.square(at: drag.entity.position),
           target != drag.from,
           game.isLegal(from: drag.from, to: target) {
            var uci = Squares.name(drag.from) + Squares.name(target)
            if game.piece(at: drag.from)?.kind == .pawn, Squares.rank(target) == 7 || Squares.rank(target) == 0 {
                uci += "q"
            }
            Task { await playerMoved(uci: uci) }
        } else {
            let origin = drag.from
            // A piece that was only touched, as in a tap, goes back quietly.
            if simd_distance(drag.entity.position, BoardGeometry.position(of: origin)) < 0.012 {
                drag.entity.position = BoardGeometry.position(of: origin)
                if selectedSquare == origin { liftSelected() }
                return
            }
            Task {
                await boardScene.animate(drag.entity, to: origin, carry: false)
                boardScene.playSound(.snapBack, on: origin)
            }
        }
    }

    // MARK: Explore

    /// True while the player moves both sides freely from a lesson position, to see what would happen.
    private(set) var isExploring = false { didSet { pauseLessonClock(isExploring || isAskingCoach) } }
    /// The positions played while exploring, the lesson position first, for Undo and Reset.
    @ObservationIgnored private var explorePositions: [String] = []
    /// Where the lesson was when exploring began, to go back to with Done.
    @ObservationIgnored private var exploreReturnFEN: String?

    /// Exploring opens once a lesson position has been solved or its answer shown, so it can't give the answer away.
    var canExplore: Bool {
        activeLesson != nil && !isExploring && !isBusy && (lessonPhase == .solved || lessonPhase == .revealed)
    }

    var canUndoExplore: Bool { isExploring && explorePositions.count > 1 }

    /// Sets the lesson position back up and hands the player both sides.
    func startExploring() async {
        guard canExplore, let lesson = activeLesson, let fen = lesson.fen else { return }
        // A line still playing from the explanation stops, so it doesn't redraw the board under the player.
        previewGeneration += 1
        isPreviewing = false
        exploreReturnFEN = game.fen
        explorePositions = [fen]
        isExploring = true
        coach.stopSpeaking()
        coach.clearGuidance()
        setExplorePosition(fen, lastMove: nil)
        gameLog.append("Exploring from \(fen)")
        await coach.say("Move the pieces for both sides to see what happens. Undo takes a move back, and Done returns to the lesson.")
    }

    /// A move for whichever side is to move.
    private func exploreMove(_ uci: String) async {
        guard let applied = GameSession.appliedMove(uci, from: game.fen) else {
            boardScene.reconcile(with: game.placement)
            return
        }
        isBusy = true
        defer { isBusy = false }
        await boardScene.apply(applied, settling: true, placement: GameSession.placement(of: applied.fenAfter))
        explorePositions.append(applied.fenAfter)
        setExplorePosition(applied.fenAfter, lastMove: applied)
        playCheckSound(after: applied)
        // The side to move is now in hand, so having no legal move while in check is mate.
        if let snapshot = Snapshot(fen: applied.fenAfter), snapshot.isInCheck(snapshot.sideToMove), game.legalMoveUCIs.isEmpty {
            await coach.say("Checkmate.")
        }
    }

    func undoExplore() {
        guard canUndoExplore else { return }
        explorePositions.removeLast()
        setExplorePosition(explorePositions.last ?? game.fen, lastMove: nil)
    }

    func resetExplore() {
        guard isExploring, let first = explorePositions.first else { return }
        explorePositions = [first]
        setExplorePosition(first, lastMove: nil)
    }

    /// Back to the lesson as it was before exploring.
    func finishExploring() {
        guard isExploring, let lesson = activeLesson else { return }
        isExploring = false
        explorePositions = []
        let fen = exploreReturnFEN ?? lesson.fen ?? game.fen
        exploreReturnFEN = nil
        _ = game.start(from: fen, playerSide: lesson.playerSide)
        boardScene.reset(to: game.placement)
        boardScene.showLastMove(nil)
        refreshCheck()
        refreshEvaluation()
    }

    /// Puts `fen` on the board with the side to move in hand, and updates the evaluation from Stockfish.
    private func setExplorePosition(_ fen: String, lastMove: AppliedMove?) {
        let side = Snapshot(fen: fen)?.sideToMove ?? game.playerSide
        _ = game.start(from: fen, playerSide: side)
        boardScene.clearGuidance()
        boardScene.reset(to: game.placement)
        boardScene.showLastMove(lastMove)
        refreshCheck()
        refreshEvaluation()
        Task {
            let lines = await analysis(of: fen, multiPV: 2)?.lines ?? []
            guard isExploring, game.fen == fen else { return }
            refreshEvaluation()
            showBestMoves(lines, from: fen)
        }
    }

    /// Stockfish's two best moves for the side to move, as arrows on the board and in words on the panel.
    private func showBestMoves(_ lines: [EngineLine], from fen: String) {
        guard let snapshot = Snapshot(fen: fen) else { return }
        let side = snapshot.sideToMove == .white ? "White" : "Black"
        var arrows: [GuidanceArrow] = []
        var words: [String] = []
        for (index, line) in lines.prefix(2).enumerated() {
            guard let uci = line.moves.first, let san = SANFormatter.san(for: uci, from: fen),
                  let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)) else { continue }
            arrows.append(GuidanceArrow(from: from, to: to, role: index == 0 ? .idea : .yours))
            let spoken = SpokenNotation.speak(san: san)
            words.append((index == 0 ? "Best for \(side): " : "Next best: ") + spoken + " (\(line.score.shortDescription))")
        }
        if words.isEmpty {
            coach.showSpokenLine(game.outcome.map { $0.summary(for: snapshot.sideToMove) } ?? "No moves left.", source: "Stockfish")
            return
        }
        coach.showSpokenLine(words.joined(separator: ". ") + ".", source: "Stockfish")
        // Drawn after the line is shown, so these arrows replace any the panel line would draw.
        boardScene.clearGuidance()
        boardScene.showGuidance(CoachGuidance(marks: [], arrow: arrows.first, moreArrows: Array(arrows.dropFirst())))
    }

    // MARK: Tap to move

    /// The square of a piece chosen by a tap, waiting for a second tap on the square it should go to.
    private(set) var selectedSquare: Int?

    /// Tap to move: a tap on one of the player's pieces chooses it, a tap on a square it can go to plays the move,
    /// and a tap on the same piece or anywhere else lets it go.
    func tapSquare(_ square: Int) {
        if let selected = selectedSquare, square != selected, game.isLegal(from: selected, to: square), canPlayerMove {
            // The piece leaves from where it is, still raised, rather than being set down first.
            selectedSquare = nil
            boardScene.showSelection(nil)
            var uci = Squares.name(selected) + Squares.name(square)
            if game.piece(at: selected)?.kind == .pawn, Squares.rank(square) == 7 || Squares.rank(square) == 0 {
                uci += "q"
            }
            Task {
                if let entity = boardScene.entity(at: selected) { await boardScene.glide(entity, to: square) }
                await playerMoved(uci: uci)
            }
            return
        }
        let reselect = selectedSquare != square
        clearSelection()
        guard reselect, canPlayerMove, game.piece(at: square)?.side == game.playerSide else { return }
        selectedSquare = square
        coach.clearGuidance()
        boardScene.showSelection(square)
        liftSelected()
    }

    func clearSelection() {
        guard let square = selectedSquare else { return }
        selectedSquare = nil
        boardScene.showSelection(nil)
        if drag == nil, let entity = boardScene.entity(at: square) {
            var lowered = entity.transform
            lowered.translation = BoardGeometry.position(of: square)
            entity.move(to: lowered, relativeTo: entity.parent, duration: 0.12, timingFunction: .easeIn)
        }
    }

    /// The chosen piece rises a little off its square, so it's clear which one is in hand.
    private func liftSelected() {
        guard let square = selectedSquare, let entity = boardScene.entity(at: square) else { return }
        var raised = entity.transform
        raised.translation = BoardGeometry.position(of: square) + [0, 0.012, 0]
        entity.move(to: raised, relativeTo: entity.parent, duration: 0.12, timingFunction: .easeOut)
    }

    // MARK: Helpers

    private var opponentElo: Int? {
        settings.opponentFullStrength ? nil : currentOpponentRating
    }

    private var opponentThinkTime: Int {
        settings.opponentFullStrength ? 1500 : 700
    }

    // MARK: Saved positions

    /// The position a save would keep: the lesson's position while a lesson is on, otherwise the board.
    private var positionToSave: SavedPosition? {
        if let lesson = activeLesson, !isExploring, let fen = lesson.fen {
            let example = lesson.examples.indices.contains(lesson.exampleIndex) ? lesson.examples[lesson.exampleIndex] : nil
            let source = lesson.examples.count > 1 ? "Example \(lesson.exampleIndex + 1) of \(lesson.examples.count)" : "Lesson position"
            let explanation = example?.explanation ?? lesson.explanation?.replacingOccurrences(of: "That's it. ", with: "")
            return SavedPosition(fen: fen, title: lesson.title, source: source, intro: example?.intro,
                                 solutionUCIs: lesson.solutionUCIs, solutionSAN: lesson.solutionSAN,
                                 explanation: explanation, mateIn: lesson.mateIn)
        }
        let fen = game.fen
        guard let snapshot = Snapshot(fen: fen) else { return nil }
        let side = snapshot.sideToMove == .white ? "White" : "Black"
        let opponent = coach.opponentName.map { "your game against \($0)" } ?? "your game"
        return SavedPosition(fen: fen, title: "From \(opponent)", source: "Move \(snapshot.fullmoveNumber), \(side) to move")
    }

    /// Whether the position a save would keep is already saved.
    var currentPositionSaved: Bool {
        positionToSave.map { savedPositions.contains(fen: $0.fen) } ?? false
    }

    /// Keeps the current position under My positions in Learn.
    func saveCurrentPosition() {
        guard let position = positionToSave else { return }
        savedPositions.add(position)
        gameLog.append("Saved position: \(position.title), \(position.source). \(position.fen)")
    }

    /// Sets a saved position up as a one-position lesson. Without a known answer, any move Stockfish rates as
    /// good counts.
    func practice(_ saved: SavedPosition) async {
        var solution = saved.solutionUCIs
        if solution.isEmpty, let lines = await analysis(of: saved.fen, multiPV: 3) {
            solution = GameReviewer.goodMoves(in: lines)
        }
        guard let first = solution.first,
              let san = saved.solutionSAN ?? SANFormatter.san(for: first, from: saved.fen),
              var lesson = Lesson.findAgain(
                  id: "saved-\(saved.id.uuidString)", title: saved.title,
                  intro: saved.intro ?? "A position you saved. Find the best move.",
                  fen: saved.fen, uci: first, san: san,
                  explanation: saved.explanation ?? "That's the move: \(SpokenNotation.speak(san: san)).",
                  mateIn: saved.mateIn)
        else { return }
        lesson.solutionUCIs = solution
        await startLesson(lesson)
    }

    private func analysis(of fen: String, multiPV: Int) async -> EngineAnalysis? {
        if let cached = analysisCache[fen], cached.multiPV >= multiPV {
            return cached.analysis
        }
        guard let result = await engine.analyze(fen: fen, multiPV: multiPV, movetimeMs: 800) else { return nil }
        analysisCache[fen] = CachedAnalysis(analysis: result, multiPV: multiPV)
        return result
    }

    /// Rates the coach's move the way the student's moves are rated, while the student thinks. A chance left on
    /// purpose keeps its rating hidden until the student has replied, so the rating doesn't give it away.
    private func rateCoachMove(_ move: AppliedMove, after: EngineAnalysis?) {
        let ply = game.moves.count
        heldCoachRatingPly = leftChanceOnPurpose ? ply : nil
        Task {
            guard let before = await analysis(of: move.fenBefore, multiPV: 3), game.moves.count >= ply,
                  game.moves.indices.contains(ply - 1), game.moves[ply - 1].uci == move.uci else { return }
            let terminal = game.moves.count == ply ? game.outcome?.terminal : nil
            let assessment = MoveClassifier.assess(before: before, after: after, playedUCI: move.uci, terminal: terminal)
            coachReviews.removeAll { $0.ply >= ply }
            coachReviews.append(MoveReviewer.review(ply: ply, assessment: assessment, before: before, after: after, terminal: terminal))
        }
    }

    /// Whether a coach move's rating is still hidden because the student hasn't replied to it yet.
    func isRatingHeld(_ review: MoveReview) -> Bool {
        review.ply == heldCoachRatingPly && game.moves.count == review.ply
    }

    private func threatAnalysis(of fen: String) async -> EngineAnalysis? {
        guard let passed = Snapshot(fen: fen)?.passingTurn()?.fen else { return nil }
        if let cached = threatCache[passed] { return cached }
        let result = await engine.analyze(fen: passed, multiPV: 1, movetimeMs: 400)
        if let result { threatCache[passed] = result }
        return result
    }

    private func fenAfter(_ uci: String, from fen: String) -> String? {
        guard let position = Position(fen: fen) else { return nil }
        var board = Board(position: position)
        guard SANFormatter.apply(uci: uci, to: &board) != nil else { return nil }
        return board.position.fen
    }

    private func record(_ move: AppliedMove, by player: String) {
        let line = "\(game.moves.count). \(player): \(move.san) (\(move.uci)). Position after: \(move.fenAfter)"
        logger.info("\(line, privacy: .public)")
        gameLog.append(line)
    }

    /// A soft chime when a move gives check, just after the piece lands.
    private func playCheckSound(after move: AppliedMove) {
        guard move.san.hasSuffix("+") else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            boardScene.playSound(.check)
        }
    }

    private func reportDrift(_ corrections: Int, after event: String) {
        guard corrections > 0 else { return }
        logger.error("The board had drifted from the game after \(event, privacy: .public); \(corrections) corrections")
        gameLog.append("The board had drifted from the game after \(event); \(corrections) corrections: \(boardScene.lastCorrections.joined(separator: ", "))")
    }

    private func showGuidance(_ guidance: CoachGuidance?) {
        boardScene.clearGuidance()
        shownGuidance = nil
        guard settings.coachArrows, let guidance else { return }
        boardScene.showGuidance(guidance)
        shownGuidance = guidance
    }

    /// Plays the moves given at launch and shows a held piece's labels, so a position can be checked in screenshots.
    private func applyDemoSetupIfRequested() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "RealChessDemoStand") {
            Task {
                try? await Task.sleep(for: .seconds(5))
                settings.boardTilt = 30
                gameLog.append("Demo stand: tilt 30")
            }
        }
        if let theme = defaults.string(forKey: "RealChessDemoTrainer") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                await startLesson(PracticeGame.trainer(theme: theme, side: .white, rating: 1100))
                await solvePlanForTesting()
            }
        }
        let importCount = defaults.integer(forKey: LaunchOption.demoImport)
        if importCount > 0 { importChessComGames(count: importCount) }
        if let id = defaults.string(forKey: "RealChessDemoCurriculum"), let lesson = curriculum.first(where: { $0.id == "curriculum-\(id)" }) {
            Task {
                try? await Task.sleep(for: .seconds(1))
                await startLesson(lesson)
                guard defaults.bool(forKey: LaunchOption.demoSolve) else { return }
                for _ in 0..<3 where lessonPhase == .solving {
                    try? await Task.sleep(for: .seconds(2))
                    guard let best = await engine.analyze(fen: game.fen, multiPV: 1, movetimeMs: 800)?.best?.moves.first else { break }
                    await playerMoved(uci: best)
                }
                gameLog.append("Demo curriculum lesson ended in phase \(lessonPhase)")
            }
        }
        if let index = Int(defaults.string(forKey: LaunchOption.demoLesson) ?? "") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                while library.isImporting { try? await Task.sleep(for: .seconds(1)) }
                let lessons = library.openLessons
                if lessons.indices.contains(index) { await startLesson(lessons[index]) }
                if defaults.bool(forKey: LaunchOption.demoSolve), let answer = activeLesson?.solutionUCIs.first {
                    await playerMoved(uci: answer)
                }
            }
        }
        guard let moves = defaults.string(forKey: LaunchOption.demoMoves), !moves.isEmpty else { return }
        for uci in moves.split(separator: " ") {
            game.play(uci: String(uci))
        }
        boardScene.reset(to: game.placement)
        refreshBoardDecorations()
        if let pickup = defaults.string(forKey: LaunchOption.demoPickup), let origin = Squares.parse(pickup.prefix(2)) {
            boardScene.showSquareNames(origin: origin, targets: game.legalTargets(from: origin))
            if let over = Squares.parse(pickup.dropFirst(2).prefix(2)), let entity = boardScene.entity(at: origin) {
                let position = BoardGeometry.position(of: over) + [0, 0.05, 0]
                entity.position = position
                boardScene.showHover(square: over, piecePosition: position)
            }
        }
        // For screenshots of the checkmate effect: topples the piece on this square a few seconds after launch.
        if let name = defaults.string(forKey: "RealChessDemoExplode"), let square = Squares.parse(Substring(name)) {
            Task {
                try? await Task.sleep(for: .seconds(4))
                if let piece = game.placement[square] { await boardScene.toppleKing(on: square, side: piece.side) }
            }
        }
        if let spoken = defaults.string(forKey: "RealChessDemoSpoken") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                highlightSpoken(spoken)
            }
        }
        if let uci = defaults.string(forKey: LaunchOption.demoPlayerMove) {
            Task { await playerMoved(uci: uci) }
        }
        if defaults.bool(forKey: LaunchOption.demoReplay) {
            Task {
                try? await Task.sleep(for: .seconds(4))
                await replayLastMove()
            }
        }
    }
}
