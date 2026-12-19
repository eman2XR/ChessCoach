import ChessKit
import CoachCore
import Foundation

// Plays training games on the Mac with the app's coaching code and prints what the coach decides and says.
//
// Usage: swift run CoachLab [--games N] [--student-elo N] [--blunder-rate X] [--opponent-elo N]
//        [--verbosity quiet|normal|chatty] [--plies N] [--think MS] [--hints N] [--questions N]
//        [--llm] [--model ID] [--seed N]

struct LabOptions {
    var games = 2
    var studentElo = 1320
    var blunderRate = 0.15
    var reviewPGN: String?
    var user = "eman2xr"
    var limit = 15
    var verifyCurriculum = false
    var refutation: (fen: String, uci: String)?
    /// The student's side, the position, the question, and the position before the student's last move (or empty).
    var questionFacts: [String]?
    var mistakesReport: (pgn: String, cache: String, out: String)?
    var verifyLesson: String?
    var perspectiveAudit: Int?
    var brief: [String]?
    var notesAudit: (pgn: String, games: Int)?
    /// Print what the live voice would get: each board message it is asked to speak about, and its game notes.
    var voice = false
    var opponentElo = 1500
    var verbosity: Verbosity = .normal
    var maxPlies = 100
    var analysisTime = 250
    var hintEvery = 0
    var questionEvery = 0
    var useLLM = false
    var model: String?
    var seed: UInt64 = 7
    var notation = false
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

struct GameSummary {
    var student: Side
    var plies = 0
    var studentMoves = 0
    var errors: [MoveQuality: Int] = [:]
    var silentOnSeriousError = 0
    var unprompted = 0
    var prompted = 0
    var reminders = 0
    var longestSilence = 0
    var notationLeaks = 0
    var repeatedLines = 0
    var modelReplies = 0
    var discardedModelReplies = 0
    var praise: [String: Int] = [:]
    var praisedObviousMoves = 0
    var commentsInARow = 0
    var result = "unfinished"
}

final class GameRunner {
    private let student: Side
    private let engine: UCIEngine
    private let builder: MomentBuilder
    private let coach: LabCoach
    private let options: LabOptions
    private var random: SeededGenerator
    private var board = Board()
    private var fens: [String]
    private var profile = StudentProfile()
    private var currentOpening: OpeningInfo?
    private var priorThreat: String?
    private var cache: [String: (analysis: EngineAnalysis, multiPV: Int)] = [:]
    private var spoken: [String] = []
    private var studentMovesSinceLine = 0
    private var lastUnpromptedPly: Int?
    private var failed = false
    private var turns: [GameNotes.Turn] = []
    static let knowledge = (try? KnowledgeBase.loadBundled()) ?? .empty
    private(set) var summary: GameSummary

    init(student: Side, engine: UCIEngine, builder: MomentBuilder, coach: LabCoach, options: LabOptions, random: SeededGenerator) {
        self.student = student
        self.engine = engine
        self.builder = builder
        self.coach = coach
        self.options = options
        self.random = random
        fens = [Board().position.fen]
        summary = GameSummary(student: student)
    }

    var fen: String { board.position.fen }
    var sideToMove: Side { board.position.sideToMove == .white ? .white : .black }
    var ply: Int { fens.count - 1 }

    var terminal: TerminalOutcome? {
        switch board.state {
        case .checkmate: .checkmate
        case .draw: .draw
        default: nil
        }
    }

    func run() async -> GameSummary {
        await speak(builder.build(MomentInputs(kind: .gameStart, playerSide: student, fen: fen, gameFENs: fens), profile: profile), unprompted: false)
        if sideToMove == student {
            await prepareTurn(after: nil)
        }
        while terminal == nil && ply < options.maxPlies && !failed {
            if sideToMove == student {
                await studentTurn()
            } else {
                await opponentTurn()
            }
        }
        switch board.state {
        case .checkmate(let color):
            let mated: Side = color == .white ? .white : .black
            summary.result = mated == student ? "Checkmate, your opponent won" : "Checkmate, you won"
        case .draw(let reason): summary.result = "Draw by \(reason.rawValue)"
        default: summary.result = "Stopped after \(ply) plies"
        }
        await speak(builder.build(MomentInputs(kind: .gameOver, playerSide: student, fen: fen, gameFENs: fens, result: summary.result), profile: profile), unprompted: false)
        summary.plies = ply
        if options.voice { printNotes() }
        return summary
    }

    /// The live voice's notes on the game at this point.
    private func printNotes() {
        let features = Snapshot(fen: fen).map(FeatureExtractor.features(of:))
        let notes = GameNotes.text(GameNotes.Inputs(
            playerSide: student, fen: fen, turns: turns, opening: currentOpening?.name,
            openingIdeas: currentOpening.flatMap { Self.knowledge.ideas(forOpeningNamed: $0.family) },
            endgameGuide: features?.endgameType.flatMap { Self.knowledge.guide(for: $0) },
            lines: terminal == nil ? analysis(fen, multiPV: 3)?.lines ?? [] : []))
        print("       NOTES:\n         " + notes.replacingOccurrences(of: "\n", with: "\n         "))
    }

    // MARK: Turns

    private func studentTurn() async {
        let moveNumber = summary.studentMoves + 1
        if options.hintEvery > 0 && moveNumber % options.hintEvery == 0 {
            for level in 1...3 { await hint(level: level) }
        }
        if options.questionEvery > 0 && moveNumber % options.questionEvery == 0 {
            await ask("what about my knight?")
        }

        let fenBefore = fen
        let uci = chooseStudentMove()
        guard let san = apply(uci) else {
            print("  !! student move \(uci) could not be applied in \(fenBefore)")
            failed = true
            return
        }
        summary.studentMoves += 1
        studentMovesSinceLine += 1

        let before = analysis(fenBefore, multiPV: 3)
        let after = terminal == nil ? analysis(fen, multiPV: 1) : nil
        turns.append(GameNotes.Turn(moveNumber: Int(fenBefore.split(separator: " ").last ?? "1") ?? 1, side: student, san: san,
                                    scoreAfter: after?.best?.score.negated, quality: nil))
        let moment = builder.build(MomentInputs(
            kind: .playerMove, playerSide: student, fen: fen, fenBefore: fenBefore, lastMoveUCI: uci,
            analysisBefore: before, analysisNow: after, priorThreatUCI: priorThreat, terminal: terminal,
            gameFENs: fens, previousOpening: currentOpening, recentCoachLines: coach.recent
        ), profile: profile)

        var label = ""
        if let assessment = moment?.assessment {
            label = String(format: "%@, lost %.0f%%", assessment.quality.rawValue, assessment.loss)
            if assessment.quality.isError { summary.errors[assessment.quality, default: 0] += 1 }
        }
        print(String(format: "%3d. student  %-8@ (%@)", ply, san as NSString, label as NSString))
        if let moment {
            if !moment.mistakeThemes.isEmpty { profile.record(themes: moment.mistakeThemes, phase: moment.phase) }
            if let opening = moment.opening { currentOpening = opening }
        }
        await speak(moment, unprompted: true)
    }

    private func opponentTurn() async {
        let fenBefore = fen
        guard let uci = engine.search(fen: fen, multiPV: 1, movetime: 300, limitElo: options.opponentElo).bestMove,
              let san = apply(uci)
        else {
            print("  !! the opponent had no move in \(fenBefore)")
            failed = true
            return
        }
        print(String(format: "%3d. opponent %-8@", ply, san as NSString))
        turns.append(GameNotes.Turn(moveNumber: Int(fenBefore.split(separator: " ").last ?? "1") ?? 1, side: student.opponent, san: san,
                                    scoreAfter: terminal == nil ? analysis(fen, multiPV: 3)?.best?.score : nil))
        if options.voice, ply % 12 == 0 { printNotes() }
        if terminal == nil {
            await prepareTurn(after: (fenBefore, uci))
        }
    }

    private func prepareTurn(after move: (fenBefore: String, uci: String)?) async {
        let now = analysis(fen, multiPV: 3)
        let threat = threatAnalysis(fen)
        let moment = builder.build(MomentInputs(
            kind: .opponentMove, playerSide: student, fen: fen, fenBefore: move?.fenBefore, lastMoveUCI: move?.uci,
            analysisBefore: move.flatMap { analysis($0.fenBefore, multiPV: 1) },
            analysisNow: now, threatAnalysis: threat, gameFENs: fens, previousOpening: currentOpening,
            recentCoachLines: coach.recent
        ), profile: profile)
        priorThreat = moment?.threat?.uci.first
        if move != nil { await speak(moment, unprompted: true) }
        if let opening = moment?.opening { currentOpening = opening }
    }

    private func hint(level: Int) async {
        let moment = builder.build(MomentInputs(
            kind: .hint, playerSide: student, fen: fen, analysisNow: analysis(fen, multiPV: 3),
            threatAnalysis: threatAnalysis(fen), gameFENs: fens, previousOpening: currentOpening,
            hintLevel: level, recentCoachLines: coach.recent
        ), profile: profile)
        print("     [student asks for hint level \(level)]")
        await speak(moment, unprompted: false)
    }

    private func ask(_ question: String) async {
        guard let now = analysis(fen, multiPV: 3) else { return }
        var checks: [CandidateCheck] = []
        if let kind = SpokenMoveParser.mentionedPieceKind(in: question) {
            let moves = legalMoves().filter { uci in
                Squares.parse(uci.prefix(2)).flatMap { Snapshot(fen: fen)?[$0] }?.kind == kind
            }
            if let best = engine.analyze(fen: fen, multiPV: 1, movetime: 200, searchMoves: moves)?.best?.moves.first,
               let san = SANFormatter.san(for: best, from: fen),
               let afterFEN = Snapshot(fen: fen)?.applying(uci: best)?.fen {
                let after = analysis(afterFEN, multiPV: 1)
                let assessment = MoveClassifier.assess(before: now, after: after, playedUCI: best)
                let reply = after?.best.flatMap { LineStoryteller.story(fen: afterFEN, uci: $0.moves, score: $0.score) }
                checks.append(CandidateCheck(san: san, uci: best, assessment: assessment, reply: reply))
            }
        }
        let moment = builder.build(MomentInputs(
            kind: .question, playerSide: student, fen: fen, analysisNow: now, threatAnalysis: threatAnalysis(fen),
            gameFENs: fens, previousOpening: currentOpening, question: question, candidates: checks,
            recentCoachLines: coach.recent
        ), profile: profile)
        print("     [student asks: \(question)]")
        await speak(moment, unprompted: false)
    }

    // MARK: Coach

    private func speak(_ moment: CoachMoment?, unprompted: Bool) async {
        guard let moment else { return }
        let outcome = await coach.handle(moment, ply: ply, unprompted: unprompted)
        guard let reply = outcome.reply else {
            if moment.kind == .playerMove, let quality = moment.assessment?.quality, quality.severity >= 3 {
                summary.silentOnSeriousError += 1
                print("       (silent on a \(quality.rawValue): topic \(outcome.brief.topic ?? "none"), concrete \(outcome.brief.isConcrete))  \(moment.fenBefore ?? "")")
            }
            return
        }
        let text = reply.say
        if options.voice {
            let message = "[Board] " + BoardHeader.text(for: moment) + "\n" + PromptBuilder.userMessage(for: outcome.brief)
            print("       VOICE GETS: " + PerspectiveRewriter.labeled(message, coach: student.opponent).replacingOccurrences(of: "\n", with: "\n         "))
        }
        print("       COACH [\(moment.kind.rawValue), \(outcome.decision.rawValue), \(outcome.brief.topic ?? "-"), \(outcome.source)]")
        print("         \"\(text)\"")
        let lights = reply.highlight.compactMap { outcome.brief.ref(id: $0) }.map { "\($0.phrase) (\($0.role.rawValue))" }
        if !lights.isEmpty { print("         lights: \(lights.joined(separator: ", "))") }
        if let from = outcome.brief.ref(id: reply.arrowFrom), let to = outcome.brief.ref(id: reply.arrowTo) {
            print("         arrow: \(from.phrase) -> \(to.phrase)")
        }
        if !outcome.discarded.isEmpty {
            summary.discardedModelReplies += 1
            print("         !! discarded model reply: \(outcome.discarded.joined(separator: "; "))")
        }
        if outcome.source != "Built-in coach" { summary.modelReplies += 1 }
        if ReplyVerifier.containsNotation(text, allowSquares: options.notation) {
            summary.notationLeaks += 1
            print("         !! notation in the reply")
        }
        if spoken.contains(text) {
            summary.repeatedLines += 1
            print("         !! repeated line")
        }
        spoken.append(text)
        if unprompted { summary.unprompted += 1 } else { summary.prompted += 1 }
        if let topic = outcome.brief.topic, topic.hasPrefix("praise") {
            summary.praise[topic, default: 0] += 1
            if moment.isObviousMove || (moment.tookFreePiece && topic != "praise:free_piece") {
                summary.praisedObviousMoves += 1
                print("         !! praise for an obvious move")
            }
        }
        if unprompted, let last = lastUnpromptedPly, ply - last == 1 { summary.commentsInARow += 1 }
        if unprompted { lastUnpromptedPly = ply }
        if outcome.decision == .remind { summary.reminders += 1 }
        if unprompted {
            summary.longestSilence = max(summary.longestSilence, studentMovesSinceLine)
            studentMovesSinceLine = 0
        }
    }

    // MARK: Board

    private func chooseStudentMove() -> String {
        let legal = legalMoves()
        if Double.random(in: 0..<1, using: &random) < options.blunderRate, let pick = legal.randomElement(using: &random) {
            return pick
        }
        return engine.search(fen: fen, multiPV: 1, movetime: 150, limitElo: options.studentElo).bestMove ?? legal.first ?? ""
    }

    private func legalMoves() -> [String] {
        let side = board.position.sideToMove
        return board.position.pieces.filter { $0.color == side }.flatMap { piece in
            board.legalMoves(forPieceAt: piece.square).map { target in
                var uci = piece.square.notation + target.notation
                if piece.kind == .pawn, target.rank.value == 8 || target.rank.value == 1 { uci += "q" }
                return uci
            }
        }
    }

    private func apply(_ uci: String) -> String? {
        var copy = board
        guard let move = SANFormatter.apply(uci: uci, to: &copy) else { return nil }
        board = copy
        fens.append(board.position.fen)
        return move.san
    }

    private func analysis(_ fen: String, multiPV: Int) -> EngineAnalysis? {
        if let cached = cache[fen], cached.multiPV >= multiPV { return cached.analysis }
        guard let result = engine.analyze(fen: fen, multiPV: multiPV, movetime: options.analysisTime) else { return nil }
        cache[fen] = (result, multiPV)
        return result
    }

    private func threatAnalysis(_ fen: String) -> EngineAnalysis? {
        guard let passed = Snapshot(fen: fen)?.passingTurn()?.fen else { return nil }
        return analysis(passed, multiPV: 1)
    }
}

// MARK: Main

setvbuf(stdout, nil, _IOLBF, 0)
var options = LabOptions()
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    func value() -> String { arguments.isEmpty ? "" : arguments.removeFirst() }
    switch flag {
    case "--games": options.games = Int(value()) ?? options.games
    case "--student-elo": options.studentElo = Int(value()) ?? options.studentElo
    case "--blunder-rate": options.blunderRate = Double(value()) ?? options.blunderRate
    case "--opponent-elo": options.opponentElo = Int(value()) ?? options.opponentElo
    case "--verbosity": options.verbosity = Verbosity(rawValue: value()) ?? options.verbosity
    case "--plies": options.maxPlies = Int(value()) ?? options.maxPlies
    case "--think": options.analysisTime = Int(value()) ?? options.analysisTime
    case "--hints": options.hintEvery = Int(value()) ?? 0
    case "--questions": options.questionEvery = Int(value()) ?? 0
    case "--llm": options.useLLM = true
    case "--model": options.model = value()
    case "--seed": options.seed = UInt64(value()) ?? options.seed
    case "--notation": options.notation = true
    case "--voice": options.voice = true
    case "--print-conversation-instructions":
        print(PromptBuilder.conversationInstructions(learningNotation: true, style: PromptBuilder.CoachStyle(rawValue: value()) ?? .grandmaster))
        exit(0)
    case "--verify-curriculum": options.verifyCurriculum = true
    case "--explain-refutation": options.refutation = (value(), value())
    case "--question-facts": options.questionFacts = [value(), value(), value(), value()]
    case "--mistakes-report": options.mistakesReport = (value(), value(), value())
    case "--verify-lesson": options.verifyLesson = value()
    case "--perspective-audit": options.perspectiveAudit = Int(value()) ?? 5
    case "--brief": options.brief = [value(), value(), value()]
    case "--notes-audit": options.notesAudit = (value(), Int(value()) ?? 3)
    case "--plan":
        printTrainingPlan(libraryPath: value())
        exit(0)
    case "--review-pgn": options.reviewPGN = value()
    case "--user": options.user = value()
    case "--limit": options.limit = Int(value()) ?? options.limit
    default: print("Unknown option \(flag)")
    }
}

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
let networks = root.appendingPathComponent("RealChess/Resources/Engine")

do {
    let engine = try UCIEngine(
        executable: root.appendingPathComponent("build/lab/stockfish"),
        bigNetwork: networks.appendingPathComponent("nn-1111cefa1111.nnue"),
        smallNetwork: networks.appendingPathComponent("nn-37f18f62d772.nnue")
    )
    let builder = MomentBuilder(book: try? OpeningBook.loadBundled(), knowledge: (try? KnowledgeBase.loadBundled()) ?? .empty)
    if let audit = options.notesAudit {
        notesAudit(pgnPath: audit.pgn, user: options.user, games: audit.games, engine: engine,
                   knowledge: (try? KnowledgeBase.loadBundled()) ?? .empty, samples: 9)
        exit(0)
    }
    if let args = options.brief {
        // The facts the live voice gets about the student's move: --brief FEN_BEFORE UCI [FEN_BEFORE_COACH_MOVE]
        let fenBefore = args[0], uci = args[1]
        guard let snapshot = Snapshot(fen: fenBefore), let fen = snapshot.applying(uci: uci)?.fen else { print("Illegal move"); exit(1) }
        let before = EngineAnalysis(fen: fenBefore, lines: engine.search(fen: fenBefore, multiPV: 3, movetime: 800).lines)
        let now = EngineAnalysis(fen: fen, lines: engine.search(fen: fen, multiPV: 3, movetime: 800).lines)
        let fens = (args[2].isEmpty ? [] : [args[2]]) + [fenBefore, fen]
        guard let moment = builder.build(MomentInputs(kind: .playerMove, playerSide: snapshot.sideToMove, fen: fen, fenBefore: fenBefore,
                                                      lastMoveUCI: uci, analysisBefore: before, analysisNow: now, gameFENs: fens),
                                         profile: StudentProfile()) else { print("No moment"); exit(1) }
        let brief = BriefBuilder.build(from: moment, recentLines: [], notation: true)
        print("quality \(moment.assessment?.quality.rawValue ?? "-"), obvious \(moment.isObviousMove), free piece \(moment.tookFreePiece), topic \(brief.topic ?? "-")")
        print(PerspectiveRewriter.labeled(PromptBuilder.userMessage(for: brief), coach: snapshot.sideToMove.opponent))
        if let suggestion = brief.suggestion { print("better move: \(suggestion)") }
        exit(0)
    }
    if let games = options.perspectiveAudit {
        perspectiveAudit(games: games, engine: engine, builder: builder)
        exit(0)
    }
    if let report = options.mistakesReport {
        await writeMistakesReport(pgnPath: report.pgn, user: options.user, limit: options.limit, cachePath: report.cache, outPath: report.out, engine: engine, builder: builder)
        exit(0)
    }
    if let path = options.verifyLesson {
        exit(verifyLessonFile(path, engine: engine) == 0 ? 0 : 1)
    }
    if let question = options.questionFacts, question.count == 4 {
        // The facts the coach is given to answer a spoken question, worked out with the engine.
        let student: Side = question[0] == "black" ? .black : .white
        var positions = [QuestionFacts.Position(fen: question[1], label: "the position on the board now")]
        // The position before the student's last move, as "FEN|uci".
        let before = question[3].split(separator: "|").map(String.init)
        if before.count == 2 {
            positions.append(QuestionFacts.Position(fen: before[0], label: "the position before it", move: (before[1], "your last move")))
        }
        nonisolated(unsafe) let lab = engine
        let facts = await QuestionFacts.lines(question: question[2], positions: positions, student: student, searchScale: 1.5) { fen, multiPV, movetime in
            let search = lab.search(fen: fen, multiPV: multiPV, movetime: movetime)
            return search.lines.isEmpty ? nil : EngineAnalysis(fen: fen, lines: search.lines)
        }
        for fact in facts { print("- " + PerspectiveRewriter.labeled(fact, coach: student.opponent)) }
        exit(0)
    }
    if let (fen, uci) = options.refutation {
        // What the engine answers to a move, in the words the coach would use.
        guard let after = Snapshot(fen: fen)?.applying(uci: uci)?.fen else { print("Illegal move"); exit(1) }
        let search = engine.search(fen: after, multiPV: 1, movetime: 1500)
        if let line = search.lines.first, let story = LineStoryteller.story(fen: after, uci: line.moves, score: line.score) {
            let side = Snapshot(fen: fen)!.sideToMove
            let text = BriefBuilder(notation: true).explanation(of: story, from: after, student: side) ?? "(no explanation)"
            print("line \(SANFormatter.san(for: Array(line.moves.prefix(6)), from: after).joined(separator: " ")) \(line.score.shortDescription)")
            print(text)
            print(PerspectiveRewriter.firstPerson(text, coach: side.opponent))
        }
        exit(0)
    }
    if options.verifyCurriculum {
        await verifyCurriculum(engine: engine)
        engine.shutDown()
        exit(0)
    }
    if let path = options.reviewPGN {
        await reviewPGN(at: path, user: options.user, limit: options.limit, engine: engine, builder: builder)
        engine.shutDown()
        exit(0)
    }
    let llm = options.useLLM ? LabLLM.fromEnvironment(model: options.model) : nil
    if options.useLLM && llm == nil { print("No Floodgate proxy found in the environment; using the built-in coach.") }
    print("CoachLab: \(options.games) games, student \(options.studentElo) with \(Int(options.blunderRate * 100))% random moves, opponent \(options.opponentElo), verbosity \(options.verbosity.rawValue), coach \(llm.map { "\($0.name) (\($0.model))" } ?? "built-in")")

    var random = SeededGenerator(state: options.seed)
    var summaries: [GameSummary] = []
    for index in 0..<options.games {
        let student: Side = index % 2 == 0 ? .white : .black
        print("\n=== Game \(index + 1): student plays \(student.rawValue) ===")
        let runner = GameRunner(
            student: student, engine: engine, builder: builder,
            coach: LabCoach(verbosity: options.verbosity, llm: llm, notation: options.notation), options: options,
            random: SeededGenerator(state: random.next())
        )
        summaries.append(await runner.run())
    }
    engine.shutDown()

    print("\n=== Summary ===")
    for (index, summary) in summaries.enumerated() {
        let errors = MoveQuality.allCases.filter { $0.isError }.map { "\($0.rawValue) \(summary.errors[$0] ?? 0)" }.joined(separator: ", ")
        print("Game \(index + 1) (\(summary.student.rawValue)): \(summary.result), \(summary.studentMoves) student moves; errors: \(errors)")
        let praise = summary.praise.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        print(String(format: "  pace: %.1f unprompted comments per 10 half-moves, %d right after another, praise: %@, %d for obvious moves",
                     Double(summary.unprompted) * 10 / Double(max(1, summary.plies)), summary.commentsInARow, praise as NSString, summary.praisedObviousMoves))
        print("  coach: \(summary.unprompted) unprompted, \(summary.prompted) prompted, \(summary.reminders) reminders, longest silence \(summary.longestSilence) student moves, silent on \(summary.silentOnSeriousError) mistakes or blunders")
        print("  checks: \(summary.notationLeaks) notation leaks, \(summary.repeatedLines) repeated lines, \(summary.modelReplies) model replies, \(summary.discardedModelReplies) discarded")
    }
} catch {
    print("CoachLab failed: \(error)")
    exit(1)
}

/// Prints the training plan the app would build from a saved game library, and checks the bundled puzzles.
func printTrainingPlan(libraryPath: String) {
    struct Stored: Decodable { var records: [GameRecord] }
    let puzzles = Puzzle.loadBundled()
    let broken = puzzles.filter { puzzle in
        guard let first = puzzle.line.first else { return true }
        return SANFormatter.san(for: first, from: puzzle.fen) == nil
    }
    print("\(puzzles.count) puzzles, \(broken.count) with an illegal first move")
    guard let data = FileManager.default.contents(atPath: libraryPath),
          let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
        print("Could not read \(libraryPath)")
        return
    }
    for area in TrainingPlan.focusAreas(from: stored.records, puzzles: puzzles, rating: 1100) {
        print("\n## \(area.title) (\(area.ownPositions) from your games, \(area.puzzles) puzzles)")
        print(area.reason)
        print("Tip: \(area.tip)")
        for index in 0..<area.lesson.exampleCount {
            let example = area.lesson.example(index)
            print("  \(index + 1). \(example.intro)")
            print("     answer \(example.solutionSAN ?? "?"): \(example.explanation ?? "")")
        }
    }
}
