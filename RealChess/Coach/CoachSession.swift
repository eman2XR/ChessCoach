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
    /// True while the coach is working out what to say, for the thinking face; Claude's calls set it too.
    var isThinking = false

    let voice = SystemCoachVoice()
    let conversation = RealtimeConversation()
    let listener = CoachListener()
    let openAISpeech = OpenAISpeech()
    let geminiSpeech = GeminiSpeech()
    let geminiLive = GeminiLiveSpeech()
    let liveAsk = GeminiLiveAsk()
    /// Writes a line to the game log.
    @ObservationIgnored var onLog: ((String) -> Void)?
    /// How many half-moves have been played, so a line written for an earlier position can be dropped.
    @ObservationIgnored var currentPly: (() -> Int)?

    /// Called when the coach points at something, or stops pointing.
    @ObservationIgnored var onGuidanceChange: ((CoachGuidance?) -> Void)?

    /// The current board in plain facts, added to every board message in the live conversation.
    @ObservationIgnored var boardContext: (() -> String)?
    /// Whether the student is clearly losing, when jokes would be out of place.
    @ObservationIgnored var studentIsLosing: (() -> Bool)?
    /// The last habit tip given and when, so tips don't follow every slip.
    @ObservationIgnored private var lastHabit: (ply: Int, text: String) = (-100, "")
    /// Claude's lines since it was last invited to joke.
    @ObservationIgnored private var linesSinceJoke = 0

    /// The cues for Claude's next line: a joke about every fourth line unless the student is losing, and the
    /// coach's recent lines so it doesn't repeat them.
    func claudeCues() -> String {
        let joke = linesSinceJoke >= 3 && studentIsLosing?() != true
        if joke { linesSinceJoke = 0 }
        // A comment on the student's move came after it, so the model never mistakes it for an earlier warning.
        let recent = lines.filter { $0.source == "Claude" }.suffix(4).map { line in
            line.kind == .playerMove ? line.text + " (said after the student's move, about a move already played)" : line.text
        }
        return levelGuidance + "\n" + CoachMoveChoice.cues(joke: joke, recent: recent)
    }
    /// Tips given in recent sessions, left out so the student hears something new; and a callback when a tip is given.
    @ObservationIgnored var recentTips: () -> Set<String> = { [] }
    @ObservationIgnored var onTip: ((String) -> Void)?
    /// For a student past the beginner stage: opening basics (centre pawns, developing, castling) go without saying.
    /// The opponent's name when the game is against a rival rather than the coach.
    @ObservationIgnored var opponentName: String?

    /// Set for the student's move after they asked for help: praise for it is left out.
    @ObservationIgnored var suppressPraise = false

    /// The student's level and rating, which set what the coach talks about and how simply.
    @ObservationIgnored private(set) var playerLevel: PlayerLevel = .beginner
    @ObservationIgnored private(set) var playerRating = CoachSettings.beginnerRating

    func setLevel(rating: Int) {
        playerRating = rating
        playerLevel = PlayerLevel(rating: rating)
    }

    /// Opening principles and basic praise are left out past the beginner level.
    var skipBasics: Bool { !playerLevel.wantsBasics }

    /// What every prompt that writes the coach's words is told about the student's level.
    var levelGuidance: String { playerLevel.guidance(rating: playerRating) }
    static let basicTopics: Set<String> = ["praise:center", "praise:develop", "praise:castle"]

    /// Shows a better move on the board: the move in engine notation and the position it is played from.
    @ObservationIgnored var onShowMove: ((String, String) async -> Void)?

    @ObservationIgnored var onSpeechSquare: ((String?) -> Void)?
    @ObservationIgnored private var speechID = 0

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

    var isSpeaking: Bool { voice.isSpeaking || conversation.isSpeaking || openAISpeech.isSpeaking || geminiSpeech.isSpeaking || geminiLive.isSpeaking || liveAsk.isSpeaking }

    /// How far through the line being read the voice is, from 0 to 1, or nil when no line is being read.
    var spokenFraction: Double? {
        if openAISpeech.isSpeaking { return openAISpeech.spokenFraction }
        if geminiSpeech.isSpeaking { return geminiSpeech.spokenFraction }
        if geminiLive.isSpeaking { return geminiLive.spokenFraction }
        if voice.isSpeaking { return voice.spokenFraction }
        return nil
    }

    /// The context a piece of work belongs to: the lesson position or game it started in. A line from an older
    /// context than the current one is dropped, so a slow answer about the last lesson is never spoken in the next.
    @TaskLocal static var context: Int?
    /// Bumped whenever the board moves on to a new lesson, position or game.
    @ObservationIgnored private(set) var epoch = 0

    /// Starts a new context: stops speaking and drops anything still being prepared for the old one.
    func newContext() {
        epoch += 1
        stopSpeaking()
        clearGuidance()
    }

    /// Whether the work running now belongs to a context the board has moved past.
    private var isStale: Bool {
        guard let context = Self.context else { return false }
        return context != epoch
    }

    func stopSpeaking() {
        speechID &+= 1
        onSpeechSquare?(nil)
        voice.stop()
        openAISpeech.stop()
        geminiSpeech.stop()
        geminiLive.stop()
        liveAsk.stop()
        conversation.interrupt()
    }

    /// True when the live conversation carries the coach's voice.
    var conversationOn: Bool { settings.liveVoiceActive && conversation.isConnected }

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
    /// Shows a line that has already been spoken by another voice, such as a Gemini Live answer.
    func showSpokenLine(_ text: String, source: String) {
        let line = CoachLine(text: Self.clean(text), kind: .question, source: source)
        lines.append(line)
        onLine?(line)
    }

    func say(_ text: String, source: String = "Built-in coach") async {
        guard !isStale else { return }
        await waitForConversation()
        guard !isStale else { return }
        if conversationOn {
            await speakInConversation("[Say] \(text)")
            return
        }
        let text = Self.clean(text)
        let line = CoachLine(text: text, kind: .question, source: source)
        if source == "Claude" { linesSinceJoke += 1 }
        lines.append(line)
        onLine?(line)
        await speak(text)
    }

    /// Strips markup a model sometimes leaves in, such as line breaks written as HTML in any form.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "<\\s*/?\\s*[a-zA-Z]+\\s*/?\\s*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Gives a live conversation that is still connecting a few seconds, so the system voice doesn't start a line
    /// that the conversation's audio setup would then cut off.
    private func waitForConversation() async {
        guard settings.liveVoiceActive else { return }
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
        lastHabit = (-100, "")
        memory = CoachMemory()
        stopSpeaking()
        clearGuidance()
    }

    private func deliver(_ moment: CoachMoment, ply: Int, unprompted: Bool) async {
        guard !isStale else { return }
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
        // Kept so a line dropped for arriving late leaves no trace of having been given.
        let habitBefore = lastHabit
        let adviceBefore = lastAdvice
        let avoid = memory.strategyTopicsToAvoid(at: ply, verbosity: settings.verbosity).union(recentTips())
        var brief = BriefBuilder.build(from: moment, recentLines: recentTexts, notation: settings.teachNotation, focus: focus, avoid: avoid)
        // A habit tip is worth hearing now and then, not after every slip: at most one every ten half-moves, and
        // never the same one twice in a row.
        // Advanced players get no habit tips at all.
        if !playerLevel.wantsHabitTips { brief.habit = nil }
        if let habit = brief.habit {
            if ply - lastHabit.ply < 10 || habit == lastHabit.text {
                brief.habit = nil
            } else {
                lastHabit = (ply, habit)
            }
        }
        // A move the coach just helped with gets no praise; other comments on it still come.
        if moment.kind == .playerMove, suppressPraise, brief.topic?.hasPrefix("praise") == true {
            suppressPraise = false
            return
        }
        if moment.kind == .playerMove { suppressPraise = false }
        let decision = unprompted ? CoachPolicy(verbosity: settings.verbosity).decide(brief, memory: memory, ply: ply) : .speak
        guard decision != .silent else { return }
        if let topic = brief.topic, topic.hasPrefix("strategy") || topic.hasPrefix("principle") || topic == "hint" {
            let squares = Set(brief.refs.filter { $0.role == .idea || $0.role == .yours }.map(\.square))
            var moves: Set<String> = []
            if let arrow = brief.arrow, let from = brief.ref(id: arrow.fromID), let to = brief.ref(id: arrow.toID) {
                moves.insert(Squares.name(from.square) + Squares.name(to.square))
            }
            noteAdvice(squares: squares, moves: moves, ply: ply)
        }
        brief.isReminder = decision == .remind
        // With Claude as the coach, Claude already says why it plays a move when it's worth it, so the generic
        // "what does my move want?" comment on its own moves is left out.
        if settings.claudeChoosesMoves, brief.kind == .opponentMove, brief.topic?.hasPrefix("opponent_idea") == true { return }

        await waitForConversation()
        if conversationOn {
            // The voice is the opponent: it thinks before its moves, so it doesn't puzzle over its own move afterwards.
            if brief.kind == .opponentMove, brief.topic?.hasPrefix("opponent_idea") == true { return }
            memory.record(topic: brief.topic, ply: ply, unprompted: unprompted)
            if let topic = brief.topic, topic.hasPrefix("strategy:") { onTip?(topic) }
            onGuidanceChange?(nil)
            var message = "[Board] " + Self.header(for: moment) + "\n" + PromptBuilder.userMessage(for: brief)
            if let board = boardContext?() { message += "\nBoard now: " + board }
            // The app replays the better move on the board itself, so the voice never has to find the right position.
            if let uci = brief.suggestionUCI, let fen = brief.suggestionFEN, brief.kind == .playerMove {
                message += "\nbetter_move_shown_on_the_board: \(brief.suggestion ?? uci)"
                Task { await onShowMove?(uci, fen) }
            }
            await speakInConversation(message)
            return
        }

        isThinking = true
        let (reply, source) = await makeReply(for: brief)
        isThinking = false
        guard !isStale else { return }
        // A slow comment on a position the student has already moved on from would only confuse them. Greetings,
        // hints and answers, which aren't about a single move, are never dropped.
        if unprompted, let now = currentPly?(), now != ply {
            onLog?("Dropped a late line about half-move \(ply); the board is at \(now)")
            lastHabit = habitBefore
            lastAdvice = adviceBefore
            return
        }

        // The coach is also the opponent, so its pieces are "my" pieces, as the live voice says them.
        // The coach speaks as the opponent, unless the game is against a rival, who is named instead.
        let spoken = opponentName.map { PerspectiveRewriter.named(reply.say, opponent: $0) }
            ?? PerspectiveRewriter.firstPerson(reply.say, coach: moment.playerSide.opponent)
        let text = Self.clean(spoken)
        guard !text.isEmpty else { return }
        memory.record(topic: brief.topic, ply: ply, unprompted: unprompted)
        if let topic = brief.topic, topic.hasPrefix("strategy:") { onTip?(topic) }
        variant += 1
        // A missed chance is about the position before the student's move, so it is shown by replaying that
        // position rather than with marks on the current board.
        let aboutEarlierPosition = brief.kind == .playerMove && brief.topic?.hasPrefix("missed") == true
        onGuidanceChange?(aboutEarlierPosition ? nil : guidance(for: reply, brief: brief))
        let line = CoachLine(text: text, kind: moment.kind, source: source)
        if source == "Claude" { linesSinceJoke += 1 }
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
        while ContinuousClock.now < deadline && !isStale && !Task.isCancelled {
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

    /// A plain first line for a board update: who moved, how good it was, and where the game stands.
    static func header(for moment: CoachMoment) -> String {
        BoardHeader.text(for: moment)
    }

    private func speak(_ text: String) async {
        #if DEBUG
        let started = Date()
        GeminiSpeech.record("SAY start (board at half-move \(currentPly?() ?? -1)): \(text)")
        defer { GeminiSpeech.record(String(format: "SAY end after %.1fs (board at half-move %d)", Date().timeIntervalSince(started), currentPly?() ?? -1)) }
        #endif
        guard !isStale, !Task.isCancelled, !listener.isListening else { return }
        speechID &+= 1
        let id = speechID
        onSpeechSquare?(nil)
        let line = SpokenBoardLine(text, pointAtPieces: settings.coachArrows && onSpeechSquare != nil)
        guard !line.cues.isEmpty, settings.coachArrows else {
            await speakNow(text)
            return
        }
        // System speech reports character ranges. Streaming voices estimate progress
        // from rendered audio, so keep the ring visible for a short phrase.
        let tracker = Task { @MainActor [weak self] in
            var previous: String?
            while let self, self.speechID == id, !Task.isCancelled {
                if let progress = self.spokenFraction {
                    let square = line.square(at: progress)
                    if square != previous {
                        self.onSpeechSquare?(square)
                        previous = square
                    }
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
        defer {
            tracker.cancel()
            if speechID == id { onSpeechSquare?(nil) }
        }
        await speakNow(line.speech)
    }

    private func speakNow(_ text: String) async {
        guard !isStale else { return }
        // While the student is talking to the coach, a line that arrives is shown but not read over them.
        guard !listener.isListening else { return }
        // With Claude as the coach, OpenAI's voice reads the text exactly; the system voice is the fallback.
        if settings.claudeChoosesMoves, settings.claudeReadsWithOpenAIVoice,
           let key = KeychainStore.read(KeychainStore.openAIAccount), !key.isEmpty {
            for voiceName in [settings.realtimeVoiceName, "ash"] {
                guard !isStale else { return }
                do {
                    let style = settings.coachVoiceStyle.trimmingCharacters(in: .whitespacesAndNewlines)
                    try await openAISpeech.speak(text, voice: voiceName, key: key, style: style.isEmpty ? OpenAISpeech.defaultStyle : style)
                    return
                } catch {
                    onLog?("OpenAI speech with the \(voiceName) voice failed: \(error.localizedDescription)")
                }
            }
        }
        guard !isStale else { return }
        // A saved Gemini key reads every line with a Gemini voice: a Live session first, then the speech model,
        // whose free daily quota is small.
        if let key = KeychainStore.read(KeychainStore.geminiAccount)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            let style = settings.coachVoiceStyle.trimmingCharacters(in: .whitespacesAndNewlines)
            let manner = style.isEmpty ? GeminiSpeech.defaultStyle : style
            do {
                try await geminiLive.speak(text, voice: settings.geminiVoiceName, key: key, style: manner)
                return
            } catch {
                onLog?("Gemini Live with the \(settings.geminiVoiceName) voice failed: \(error.localizedDescription)")
            }
            guard !isStale else { return }
            do {
                try await geminiSpeech.speak(text, voice: settings.geminiVoiceName, key: key, style: manner)
                return
            } catch {
                onLog?("Gemini speech with the \(settings.geminiVoiceName) voice failed: \(error.localizedDescription)")
            }
        }
        guard !isStale else { return }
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
        // Claude through the same endpoint as the coach's moves: GenAIBridge in this app, or the Anthropic API.
        let claude: (any CoachBrain)? = ClaudeClient.saved(endpoint: settings.claudeEndpoint, model: settings.claudeModel).map {
            ClaudeBrain(client: $0, coach: settings.claudeChoosesMoves && opponentName == nil ? conversation.coachSide : nil, cues: claudeCues())
        }
        // With Claude as the coach, Claude writes the words whatever the brain setting says.
        if settings.claudeChoosesMoves { return [claude].compactMap { $0 } }
        // Otherwise Claude explains only with an Anthropic key, as before, and Gemini with a saved Gemini key.
        let keyed = KeychainStore.read(KeychainStore.anthropicAccount) != nil ? claude : nil
        let gemini: (any CoachBrain)? = GeminiClient.saved().map { GeminiBrain(client: $0, cues: claudeCues()) }
        switch settings.brain {
        case .automatic, .claude:
            return [keyed, gemini].compactMap { $0 }
        case .onDevice:
            return OnDeviceBrain.isAvailable ? [OnDeviceBrain()] : []
        case .templates:
            return []
        }
    }
}

/// Keep the original transcript for review. Audio can point instead of reading
/// a piece's address, but must still say destinations and explicit instructions.
struct SpokenBoardLine {
    struct Cue: Equatable {
        let name: String
        let offset: Int
    }

    let speech: String
    let cues: [Cue]

    init(_ text: String, pointAtPieces: Bool = false) {
        var result = ""
        var events: [Cue] = []
        var cursor = text.startIndex
        let ranks = ["one", "two", "three", "four", "five", "six", "seven", "eight"]
        let pattern = /(?i)\b(?:(the|your|my|our|his|her|their|white['’]s|black['’]s) (king|queen|rook|bishop|knight|pawn) on )?([a-h])[\u{20}\-]?([1-8]|one|two|three|four|five|six|seven|eight)\b/
        for match in text.matches(of: pattern) {
            let (_, owner, piece, file, rank) = match.output
            let number = Int(rank) ?? ranks.firstIndex(of: rank.lowercased()).map { $0 + 1 }
            guard let number else { continue }
            // "a five minute game" and "a 3 second pause" are not coordinates.
            if file.lowercased() == "a", text[file.endIndex..<rank.startIndex] == " ", owner == nil {
                let previous = text[..<file.startIndex].split(whereSeparator: { !$0.isLetter }).last?.lowercased()
                if !["to", "from", "on", "at", "takes", "square", "play", "covers", "guards"].contains(previous ?? "") {
                    continue
                }
            }
            result += text[cursor..<match.range.lowerBound]
            let address = file.lowercased() + String(number)
            if pointAtPieces, let owner, let piece {
                result += owner + " "
                events.append(Cue(name: address, offset: result.utf16.count))
                result += "highlighted " + piece
            } else {
                let addressStart = file.startIndex
                result += text[match.range.lowerBound..<addressStart]
                events.append(Cue(name: address, offset: result.utf16.count))
                result += text[addressStart..<match.range.upperBound]
            }
            cursor = match.range.upperBound
        }
        result += text[cursor...]
        speech = result
        cues = events
    }

    func square(at fraction: Double) -> String? {
        let length = Double(max(1, speech.utf16.count))
        let position = fraction * length
        guard let cue = cues.last(where: { Double($0.offset) <= position + 2 }),
              position - Double(cue.offset) <= 40 else { return nil }
        return cue.name
    }
}
