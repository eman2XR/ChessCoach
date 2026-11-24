import CoachCore
import Foundation
import Observation
import os

/// One thing the coach said.
struct CoachLine: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let kind: MomentKind
    let source: String
}

/// A square the coach lights up.
struct GuidanceMark: Equatable {
    let square: Int
    let role: HighlightRole
}

/// The coach's arrow.
struct GuidanceArrow: Equatable {
    let from: Int
    let to: Int
    let role: HighlightRole
}

/// What the coach points at while it speaks.
struct CoachGuidance: Equatable {
    var marks: [GuidanceMark]
    var arrow: GuidanceArrow?
    /// Further arrows, for moves the coach names while it speaks.
    var moreArrows: [GuidanceArrow] = []
}

/// Decides whether to speak, phrases the moment in plain words, points at the pieces involved, and speaks.
@MainActor
@Observable
final class CoachSession {
    private(set) var lines: [CoachLine] = []
    private(set) var isThinking = false

    let voice = SystemCoachVoice()
    let conversation = RealtimeConversation()
    let listener = CoachListener()

    /// Called when the coach points at something, or stops pointing.
    @ObservationIgnored var onGuidanceChange: ((CoachGuidance?) -> Void)?

    /// The current board in plain facts, added to every board message in the live conversation.
    @ObservationIgnored var boardContext: (() -> String)?
    /// Tips given in recent sessions, left out so the student hears something new; and a callback when a tip is given.
    @ObservationIgnored var recentTips: () -> Set<String> = { [] }
    @ObservationIgnored var onTip: ((String) -> Void)?
    /// For a student past the beginner stage: opening basics (centre pawns, developing, castling) go without saying.
    @ObservationIgnored var skipBasics = false
    static let basicTopics: Set<String> = ["praise:center", "praise:develop", "praise:castle"]

    /// Shows a better move on the board: the move in engine notation and the position it is played from.
    @ObservationIgnored var onShowMove: ((String, String) async -> Void)?

    /// Called with the squares the coach names while speaking in the live conversation.
    @ObservationIgnored var onSquaresMentioned: ((String) -> Void)? {
        didSet { conversation.onSquaresMentioned = onSquaresMentioned }
    }

    /// Called for every line the coach says.
    @ObservationIgnored var onLine: ((CoachLine) -> Void)?

    @ObservationIgnored private var memory = CoachMemory()

    /// Advice the coach just gave: the pieces it pointed at and any moves it suggested.
    private struct Advice {
        let ply: Int
        let squares: Set<Int>
        let moves: Set<String>
    }
    @ObservationIgnored private var lastAdvice: Advice?

    /// Remembers a move or pieces the coach suggested, so it doesn't explain the same idea again when the student
    /// follows it.
    func noteAdvice(squares: Set<Int>, moves: Set<String>, ply: Int) {
        lastAdvice = Advice(ply: ply, squares: squares, moves: moves)
    }

    /// Whether the student's move follows advice from the last couple of moves.
    private func followsAdvice(_ moment: CoachMoment, ply: Int) -> Bool {
        guard let advice = lastAdvice, ply - advice.ply <= 3, let uci = moment.lastMoveUCI,
              let from = Squares.parse(uci.prefix(2)) else { return false }
        return advice.moves.contains(uci) || advice.squares.contains(from)
    }
    /// The strategy idea the current lesson is about, raised first when it fits the position.
    @ObservationIgnored var focus: String?
    @ObservationIgnored private var variant = Int.random(in: 0..<1000)
    @ObservationIgnored private let settings: CoachSettings
    @ObservationIgnored private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Coach")

    init(settings: CoachSettings) {
        self.settings = settings
        conversation.onCoachLine = { [weak self] text in
            guard let self else { return }
            let line = CoachLine(text: text, kind: .question, source: "OpenAI realtime")
            self.lines.append(line)
            self.onLine?(line)
        }
        conversation.fallbackSpeaker = { [weak self] text in
            await self?.speak(text)
        }
        conversation.onStudentLine = { [weak self] text in
            self?.onLine?(CoachLine(text: text, kind: .question, source: "You"))
        }
    }

    var latest: CoachLine? { lines.last }

    var isSpeaking: Bool { voice.isSpeaking || conversation.isSpeaking }

    func stopSpeaking() {
        voice.stop()
        conversation.interrupt()
    }

    /// True when the live conversation carries the coach's voice.
    var conversationOn: Bool { settings.useRealtimeVoice && conversation.isConnected }

    var recentTexts: [String] { lines.suffix(3).map(\.text) }

    /// Considers speaking about something the student did not ask about. Often stays silent.
    func consider(_ moment: CoachMoment, ply: Int) async {
        await deliver(moment, ply: ply, unprompted: true)
    }

    /// Answers a hint or a question, or announces the start or end of the game.
    func respond(to moment: CoachMoment, ply: Int) async {
        await deliver(moment, ply: ply, unprompted: false)
    }

    /// Speaks a sample line with the current voice settings, without adding it to the transcript.
    func speakSample(_ text: String) async {
        if conversationOn {
            await speakInConversation("[Say] \(text)")
        } else {
            await speak(text)
        }
    }

    /// Speaks a fixed line.
    func say(_ text: String) async {
        await waitForConversation()
        if conversationOn {
            await speakInConversation("[Say] \(text)")
            return
        }
        let line = CoachLine(text: text, kind: .question, source: "Built-in coach")
        lines.append(line)
        onLine?(line)
        await speak(text)
    }

    /// Gives a live conversation that is still connecting a few seconds, so the system voice doesn't start a line
    /// that the conversation's audio setup would then cut off.
    private func waitForConversation() async {
        guard settings.useRealtimeVoice else { return }
        let deadline = ContinuousClock.now + .seconds(6)
        while conversation.state == .connecting, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    func clearGuidance() {
        onGuidanceChange?(nil)
    }

    func reset() {
        lines = []
        memory = CoachMemory()
        stopSpeaking()
        clearGuidance()
    }

    private func deliver(_ moment: CoachMoment, ply: Int, unprompted: Bool) async {
        if skipBasics, unprompted, let topic = BriefBuilder.build(from: moment, recentLines: [], notation: settings.teachNotation, focus: focus).topic,
           Self.basicTopics.contains(topic) || topic.hasPrefix("principle") {
            return
        }
        if moment.kind == .playerMove {
            let followed = followsAdvice(moment, ply: ply)
            lastAdvice = nil
            // Taking the coach's advice deserves no second lecture on the same idea; only a real blunder is worth words.
            if followed, unprompted, moment.assessment?.quality != .blunder { return }
        }
        let avoid = memory.strategyTopicsToAvoid(at: ply, verbosity: settings.verbosity).union(recentTips())
        var brief = BriefBuilder.build(from: moment, recentLines: recentTexts, notation: settings.teachNotation, focus: focus, avoid: avoid)
        let decision = unprompted ? CoachPolicy(verbosity: settings.verbosity).decide(brief, memory: memory, ply: ply) : .speak
        guard decision != .silent else { return }
        // A coach at the board doesn't talk on every move: unprompted comments are spaced out, unless it matters.
        let matters = moment.assessment?.quality == .blunder || brief.severity >= 4
            || brief.topic == "praise:only_move" || brief.topic == "praise:tactic"
        if unprompted, !matters, memory.spoke(within: 3, of: ply) { return }
        if let topic = brief.topic, topic.hasPrefix("strategy") || topic.hasPrefix("principle") || topic == "hint" {
            let squares = Set(brief.refs.filter { $0.role == .idea || $0.role == .yours }.map(\.square))
            var moves: Set<String> = []
            if let arrow = brief.arrow, let from = brief.ref(id: arrow.fromID), let to = brief.ref(id: arrow.toID) {
                moves.insert(Squares.name(from.square) + Squares.name(to.square))
            }
            noteAdvice(squares: squares, moves: moves, ply: ply)
        }
        brief.isReminder = decision == .remind

        await waitForConversation()
        if conversationOn {
            // The voice is the opponent: it thinks before its moves, so it doesn't puzzle over its own move afterwards.
            if brief.kind == .opponentMove, brief.topic?.hasPrefix("opponent_idea") == true { return }
            memory.record(topic: brief.topic, ply: ply, unprompted: unprompted)
            if let topic = brief.topic, topic.hasPrefix("strategy:") { onTip?(topic) }
            onGuidanceChange?(nil)
            var message = "[Board] " + Self.header(for: moment) + "\n" + PromptBuilder.userMessage(for: brief)
            if let board = boardContext?() { message += "\nBoard now: " + board }
            if let uci = brief.suggestionUCI, brief.kind == .playerMove { message += "\nbetter_move_uci: \(uci)" }
            await speakInConversation(message)
            return
        }

        isThinking = true
        let (reply, source) = await makeReply(for: brief)
        isThinking = false

        let text = reply.say.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        memory.record(topic: brief.topic, ply: ply, unprompted: unprompted)
        if let topic = brief.topic, topic.hasPrefix("strategy:") { onTip?(topic) }
        variant += 1
        // A missed chance is about the position before the student's move, so it is shown by replaying that
        // position rather than with marks on the current board.
        let aboutEarlierPosition = brief.kind == .playerMove && brief.topic?.hasPrefix("missed") == true
        onGuidanceChange?(aboutEarlierPosition ? nil : guidance(for: reply, brief: brief))
        let line = CoachLine(text: text, kind: moment.kind, source: source)
        lines.append(line)
        onLine?(line)
        await speak(text)
        if let uci = brief.suggestionUCI, let fen = brief.suggestionFEN, brief.kind == .playerMove {
            await onShowMove?(uci, fen)
        }
    }

    /// The opponent thinks out loud before moving; returns once it has finished speaking.
    func thinkAloud(_ message: String) async {
        await speakInConversation(message)
    }

    /// Sends a message into the live conversation and waits until the coach has finished answering it.
    private func speakInConversation(_ message: String) async {
        conversation.comment(message)
        // Scripted lines such as lesson intros can be long; board comments shouldn't hold up the game for long.
        let deadline = ContinuousClock.now + .seconds(message.hasPrefix("[Say]") ? 30 : 15)
        try? await Task.sleep(for: .milliseconds(300))
        // Done means quiet for a moment: between a tool call and the answer the coach is briefly idle.
        var quietSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            if conversation.isBusy {
                quietSince = nil
            } else if let since = quietSince, ContinuousClock.now - since >= .milliseconds(700) {
                return
            } else if quietSince == nil {
                quietSince = .now
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    /// A plain first line for a board update: who moved, what, and how Stockfish rates it, so the voice reacts to
    /// the right side's move in the right tone.
    static func header(for moment: CoachMoment) -> String {
        guard let san = moment.lastMove else { return "" }
        let words = SpokenNotation.speak(san: san)
        switch moment.kind {
        case .playerMove:
            if moment.isObviousMove {
                return "The student just played \(words), a natural move anyone would make (a recapture, getting out of check, or saving a piece). Don't praise it."
            }
            if moment.tookFreePiece {
                return "The student just played \(words), taking a piece that was free. A few plain words at most; no big praise."
            }
            guard let quality = moment.assessment?.quality else { return "The student just played \(words)." }
            let tone: String = switch quality {
            case .great: "A great find, the only good move here: praise it warmly and say what made it strong."
            case .best: "Stockfish's top choice: a short word of approval, with the reason if it wasn't routine."
            case .excellent, .book: "A sound move: a few words of approval at most."
            case .good: "A decent move."
            default: "It was not a good move: don't praise it or open with \"nice\" or \"good\"; say kindly what it missed."
            }
            return "The student just played \(words). Stockfish's verdict: \(quality.title.lowercased()). \(tone)"
        case .opponentMove:
            return "You, the coach, just played \(words). This is about your own move and the position after it; the student hasn't moved. Don't praise anyone for it, and never call your own move nice or good."
        default:
            return ""
        }
    }

    private func speak(_ text: String) async {
        voice.voiceIdentifier = settings.voiceIdentifier
        voice.rate = settings.speechRate
        await voice.speak(text)
    }

    private func makeReply(for brief: CoachBrief) async -> (CoachReply, String) {
        for brain in brains() {
            do {
                var reply = try await brain.reply(to: brief)
                reply.say = PromptBuilder.cleaned(reply.say)
                let problems = ReplyVerifier.problems(with: reply, for: brief)
                if problems.isEmpty { return (reply, brain.name) }
                logger.notice("Discarded a reply from \(brain.name, privacy: .public): \(problems.joined(separator: ", "), privacy: .public)")
            } catch {
                logger.error("\(brain.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return (PlainCoach.reply(for: brief, variant: variant), "Built-in coach")
    }

    private func guidance(for reply: CoachReply, brief: CoachBrief) -> CoachGuidance? {
        let marks = reply.highlight.compactMap { brief.ref(id: $0) }.map { GuidanceMark(square: $0.square, role: $0.role) }
        var arrow: GuidanceArrow?
        if let from = brief.ref(id: reply.arrowFrom), let to = brief.ref(id: reply.arrowTo), from.square != to.square {
            arrow = GuidanceArrow(from: from.square, to: to.square, role: brief.arrow?.role ?? from.role)
        }
        guard !marks.isEmpty || arrow != nil else { return nil }
        return CoachGuidance(marks: marks, arrow: arrow)
    }

    private func brains() -> [any CoachBrain] {
        let claude: (any CoachBrain)? = KeychainStore.read(KeychainStore.anthropicAccount).map {
            ClaudeBrain(apiKey: $0, model: settings.claudeModel)
        }
        switch settings.brain {
        case .automatic, .claude:
            return [claude].compactMap { $0 }
        case .onDevice:
            return OnDeviceBrain.isAvailable ? [OnDeviceBrain()] : []
        case .templates:
            return []
        }
    }
}
