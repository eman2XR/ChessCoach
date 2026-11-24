import AVFoundation
import CoachCore
import Foundation
import Observation
import os

/// A live voice conversation with the coach through OpenAI's Realtime API. The student's microphone streams to the
/// model, the model's voice streams back, and the student can interrupt it. The model checks chess facts by calling
/// tools that the app answers with Stockfish.
@MainActor
@Observable
final class RealtimeConversation {
    enum State: Equatable {
        case off
        case connecting
        case listening
        /// The model is working on a reply, possibly checking with the engine.
        case thinking
        case checking
        case speaking
    }

    struct Tool {
        let name: String
        let description: String
        let parameters: [String: Any]
    }

    private(set) var state: State = .off
    private(set) var microphoneOn = true
    /// What the student said last.
    private(set) var studentText = ""
    /// The color the coach plays. Facts sent to the voice are rewritten from its seat, so it speaks of its own
    /// pieces as "my" instead of "your opponent's".
    var coachSide: Side?

    /// Facts get explicit owners ("the coach's queen"); a scripted line is spoken as it stands, so it is put in the
    /// coach's own words ("my queen").
    private func fromCoachSeat(_ text: String) -> String {
        guard let coachSide else { return text }
        return text.hasPrefix("[Say]") ? PerspectiveRewriter.firstPerson(text, coach: coachSide) : PerspectiveRewriter.labeled(text, coach: coachSide)
    }
    /// What the coach is saying or said last.
    private(set) var coachText = ""
    private(set) var lastError: String?
    /// Live microphone level from 0 to 1, and whether the student's speech is being heard and sent.
    private(set) var microphoneLevel: Float = 0
    private(set) var hearingStudent = false

    var model = "gpt-realtime"
    var voiceName = "marin"

    /// Runs a tool call: the tool's name and its arguments as JSON text, returning the result as JSON text.
    @ObservationIgnored var toolHandler: ((String, String) async -> String)?
    /// Called with each finished thing the coach said.
    @ObservationIgnored var onCoachLine: ((String) -> Void)?
    /// Called with what the coach has said so far in the reply being spoken, in step with the audio, whenever it
    /// names a new square; called with an empty string when the reply starts and some time after it ends.
    @ObservationIgnored var onSquaresMentioned: ((String) -> Void)?
    @ObservationIgnored private var mentionedSquares: [Int] = []
    /// Squares already lit for the reply being spoken.
    @ObservationIgnored private var litSquares: [Int] = []
    /// When this reply's audio started playing, to light squares as the voice reaches them.
    @ObservationIgnored private var replyAudioStart: Date?
    @ObservationIgnored private var replyNumber = 0

    /// Called with each finished thing the student said.
    @ObservationIgnored var onStudentLine: ((String) -> Void)?

    var isConnected: Bool { socket != nil }
    var isSpeaking: Bool { state == .speaking }
    /// True while a reply is being made or played, so board comments wait their turn.
    /// Busy while a reply is being made, its tools are being answered, or its audio is still playing.
    var isBusy: Bool { responseActive || audio.isPlaying || state == .checking || !pendingCalls.isEmpty }

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var receiver: Task<Void, Never>?
    @ObservationIgnored private let audio = ConversationAudio()
    @ObservationIgnored private var responseActive = false
    /// Whether the reply being made or played was asked for by a board event rather than by the student.
    @ObservationIgnored private var replyIsBoardComment = false
    @ObservationIgnored private var nextReplyIsBoardComment = false
    /// Replies the app asked for (a board comment, thinking aloud, a line to say) are one message; a second one only
    /// says the same thing again in other words.
    @ObservationIgnored private var replyIsAppPrompted = false
    @ObservationIgnored private var nextReplyIsAppPrompted = false
    @ObservationIgnored private var lastThirdPersonReminder: Date?
    /// Context items that replace each other, by key, with the ID the server gave the latest one.
    @ObservationIgnored private var keyedItems: [String: String] = [:]
    @ObservationIgnored private var pendingKeyedItems: [(key: String, text: String)] = []
    @ObservationIgnored private var loggedReplacement = false
    /// Whether this reply's audio could be played; when not, its words are spoken with the system voice.
    @ObservationIgnored private var replyAudible = true
    /// Set when this reply's audio stalled: the rest of it is dropped and its words go to the system voice instead.
    @ObservationIgnored private var replyStalled = false
    @ObservationIgnored private var replySaid: String?
    @ObservationIgnored private var replyAudioBytes = 0
    /// The spoken message being played in the current reply. The model sometimes says the same thing twice as
    /// two messages in one reply; only the first is played.
    @ObservationIgnored private var spokenItemID: String?
    @ObservationIgnored private var firstItemText = ""
    @ObservationIgnored private var playedItems: Set<String> = []
    @ObservationIgnored private var droppedItems: Set<String> = []
    @ObservationIgnored private var heldItem: (id: String, text: String, audio: [Data])?
    /// Speaks text with the fallback voice when live audio can't be played.
    @ObservationIgnored var fallbackSpeaker: ((String) async -> Void)?
    /// Called when the connection drops on its own, not when the app stops it.
    @ObservationIgnored var onDisconnected: (() -> Void)?
    @ObservationIgnored private var pendingCalls: [(id: String, name: String, arguments: String)] = []
    @ObservationIgnored private var queuedMessages: [String] = []
    @ObservationIgnored private var instructions = ""
    @ObservationIgnored private var tools: [Tool] = []
    /// Set once the server accepts the session setup; a rejected setup is retried once with only the essentials.
    @ObservationIgnored private var sessionAccepted = false
    @ObservationIgnored private var retriedMinimalSetup = false
    @ObservationIgnored private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Conversation")
    @ObservationIgnored private let gameLog = GameLog()

    // MARK: Key

    static var hasKey: Bool { savedKey != nil }

    /// The saved key with anything that can't be part of a key removed, such as invisible characters from a paste.
    static var savedKey: String? {
        #if DEBUG
        // For automated tests in the simulator, the key can come from the launch environment instead of the keychain.
        if let key = ProcessInfo.processInfo.environment["REALCHESS_OPENAI_KEY"].map(cleanedKey), !key.isEmpty { return key }
        #endif
        return KeychainStore.read(KeychainStore.openAIAccount).map(cleanedKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func cleanedKey(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") })
    }

    /// For example "ending in 81IA, 164 characters", to check the saved key without showing it.
    static var savedKeyDescription: String? {
        savedKey.map { "ending in \($0.suffix(4)), \($0.count) characters" }
    }

    // MARK: Lifecycle

    /// Connects, configures the session and starts streaming the microphone.
    func start(instructions: String, tools: [Tool]) async {
        guard socket == nil else { return }
        guard let key = Self.savedKey else {
            note("no OpenAI key is saved")
            return
        }
        guard let url = URL(string: "wss://api.openai.com/v1/realtime?model=\(model)") else { return }
        self.instructions = instructions
        self.tools = tools
        state = .connecting
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        receiver = Task { [weak self] in await self?.receiveLoop(task) }
        gameLog.append("Conversation: connecting to \(model) with voice \(voiceName)")
    }

    func stop() {
        receiver?.cancel()
        receiver = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        audio.stop()
        responseActive = false
        pendingCalls = []
        queuedMessages = []
        sessionAccepted = false
        retriedMinimalSetup = false
        state = .off
    }

    func setMicrophone(_ on: Bool) {
        microphoneOn = on
        audio.setMicrophone(on)
        if !on { Task { try? await send(["type": "input_audio_buffer.clear"]) } }
    }

    /// Stops the coach mid-sentence.
    func interrupt() {
        audio.flushPlayback()
        if responseActive { Task { try? await send(["type": "response.cancel"]) } }
        if state == .speaking { state = .listening }
    }

    /// Something happened on the board that the coach should speak about. Waits if the coach or the student is
    /// already mid-turn.
    func comment(_ message: String) {
        guard isConnected else { return }
        let message = fromCoachSeat(message)
        if isBusy {
            // A comment about an older board moment is stale once something new happens; the student's own
            // questions are answered in full first.
            if replyIsBoardComment {
                interrupt()
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    await sendMessage(message)
                }
            } else {
                queuedMessages = [message]
            }
            return
        }
        Task { await sendMessage(message) }
    }

    /// Adds something to the conversation the coach should know, such as a move it just made, without asking it
    /// to say anything. With a key, the item replaces the last one with the same key, so stale boards and old notes
    /// don't pile up in the model's context and push out what was said earlier in the game.
    func addContext(_ message: String, replacing key: String? = nil) {
        guard isConnected else { return }
        let message = fromCoachSeat(message)
        if let key { pendingKeyedItems.append((key, message)) }
        Task {
            try? await send([
                "type": "conversation.item.create",
                "item": ["type": "message", "role": self.appMessageRole, "content": [["type": "input_text", "text": message]]],
            ])
        }
    }

    /// When the voice says "the student" or "the coach" out loud, it is reminded quietly, without being asked to
    /// reply, so the rest of the game is spoken to the student directly.
    private func remindIfSpokeInThirdPerson(_ said: String) {
        guard said.range(of: #"\bthe (student|coach)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return }
        gameLog.append("Conversation: the coach said \"the student\" or \"the coach\" out loud")
        if let last = lastThirdPersonReminder, Date.now.timeIntervalSince(last) < 120 { return }
        lastThirdPersonReminder = .now
        addContext("Reminder for you only, not to be answered or mentioned: you just spoke about \"the student\" or \"the coach\" as if someone else were listening. The person across the board is the student and you are the coach: say \"you\" and \"your\" to them and \"I\" and \"my\" for yourself, from now on.")
    }

    // MARK: Session

    private func configure(minimal: Bool = false) async {
        let toolDefinitions: [[String: Any]] = tools.map {
            ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
        }
        if minimal {
            try? await send([
                "type": "session.update",
                "session": [
                    "type": "realtime",
                    "instructions": instructions,
                    "tools": toolDefinitions,
                    "tool_choice": "auto",
                    "audio": ["output": ["voice": voiceName]],
                ],
            ])
            return
        }
        do {
            try await send([
                "type": "session.update",
                "session": [
                    "type": "realtime",
                    "instructions": instructions,
                    "tools": toolDefinitions,
                    "tool_choice": "auto",
                    "audio": [
                        "input": [
                            "format": ["type": "audio/pcm", "rate": 24_000],
                            "transcription": ["model": "gpt-4o-mini-transcribe"],
                            "turn_detection": ["type": "semantic_vad", "eagerness": "medium", "create_response": true, "interrupt_response": true],
                        ],
                        "output": [
                            "format": ["type": "audio/pcm", "rate": 24_000],
                            "voice": voiceName,
                        ],
                    ],
                ],
            ])
        } catch {
            note("could not configure the session: \(error.localizedDescription)")
        }
        await startAudio()
    }

    private func startAudio() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            note("microphone access is off; turn it on in Settings > Apps > Real Chess")
            return
        }
        audio.onCapture = { [weak self] chunk in
            let encoded = chunk.base64EncodedString()
            Task { @MainActor in try? await self?.send(["type": "input_audio_buffer.append", "audio": encoded]) }
        }
        audio.onLevel = { [weak self] level, hearing in
            Task { @MainActor in
                guard let self else { return }
                if abs(self.microphoneLevel - level) > 0.03 { self.microphoneLevel = level }
                if self.hearingStudent != hearing { self.hearingStudent = hearing }
            }
        }
        audio.onProblem = { [weak self] problem in
            Task { @MainActor in self?.gameLog.append("Conversation audio: \(problem)") }
        }
        audio.onStalled = { [weak self] in
            // The engine was rebuilt; this reply's words are spoken by the system voice so they aren't lost.
            guard let self, !self.replyStalled else { return }
            self.replyStalled = true
            self.replyAudible = false
            self.gameLog.append("Conversation: live audio stalled; rebuilt the audio and used the system voice for this reply")
            if let said = self.replySaid, !said.isEmpty {
                Task { await self.fallbackSpeaker?(said) }
            }
        }
        audio.onPlaybackDrained = { [weak self] in
            guard let self, !self.responseActive else { return }
            self.state = .listening
            self.flushQueue()
            let reply = self.replyNumber
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, self.replyNumber == reply, !self.isBusy else { return }
                self.litSquares = []
                self.onSquaresMentioned?("")
            }
        }
        do {
            try audio.start()
            audio.setMicrophone(microphoneOn)
            state = .listening
        } catch {
            note("the microphone could not start: \(error.localizedDescription)")
        }
    }

    /// The role the app's own messages are sent with: system, so the model never takes them for the student's
    /// words, unless the server refuses it.
    @ObservationIgnored private var appMessageRole = "system"
    @ObservationIgnored private var lastAppMessage: String?

    private func playChunk(_ chunk: Data) {
        let played = audio.play(chunk)
        if replyAudioStart == nil { replyAudioStart = Date() }
        if replyAudioBytes == 0 {
            gameLog.append("Conversation: reply audio started, engine \(audio.isRunning ? "running" : "stopped"), played \(played)")
        }
        replyAudioBytes += chunk.count
        if !played { replyAudible = false }
        state = .speaking
    }

    /// Plays a held second message if it says something new, or drops it and ends the reply if it repeats the first.
    private func decideHeldItem() {
        guard let held = heldItem else { return }
        heldItem = nil
        let first = String(firstItemText.prefix(160))
        let opening = String(held.text.prefix(60))
        let firstIsPreamble = firstItemText.count < 90
        let repeats = (replyIsAppPrompted && !firstIsPreamble) || ReplyVerifier.similarity(first, opening) >= 0.45
            || (!opening.isEmpty && first.localizedCaseInsensitiveContains(opening.prefix(25)))
        if repeats {
            droppedItems.insert(held.id)
            gameLog.append("Conversation: dropped a second message that repeated the first")
            Task { try? await send(["type": "response.cancel"]) }
        } else {
            playedItems.insert(held.id)
            coachText += " " + held.text
            held.audio.forEach(playChunk)
        }
    }

    private func sendMessage(_ text: String) async {
        do {
            lastAppMessage = text
            try await send([
                "type": "conversation.item.create",
                "item": ["type": "message", "role": appMessageRole, "content": [["type": "input_text", "text": text]]],
            ])
            nextReplyIsBoardComment = text.hasPrefix("[Board]")
            nextReplyIsAppPrompted = ["[Board]", "[Think]", "[Say]"].contains { text.hasPrefix($0) }
            // The facts name owners ("the student's bishop") only so the voice knows whose piece is whose.
            let speakDirectly = "Talk to the student directly, across the board: \"you\" and \"your bishop\" for them and their pieces, \"I\" and \"my queen\" for you and yours. The facts say \"the student\" and \"the coach\" only to show who owns what; never say \"the student\", \"the coach\", \"the facts\" or \"the position notes\" out loud."
            if text.hasPrefix("[Think]") {
                // Thinking out loud before a move: one message, ending on exactly the chosen move. No tools: a tool
                // call would split the thought into two replies, and the move is played on the board right after.
                try await send(["type": "response.create", "response": [
                    "instructions": "\(instructions)\n\nRight now you are about to play a move, given in the last system message. Think out loud about it as that message asks, in one single message, and end by naming exactly that move in words. Start straight with the thought itself, not with \"let me think\" or a comment on the student's move. Don't name any other move as the one you play, and don't talk about earlier moves. \(speakDirectly)",
                    "tool_choice": "none",
                ]])
            } else if text.hasPrefix("[Say]") {
                // A scripted line is read as the coach's own words, and nothing is added to it.
                let words = text.dropFirst("[Say]".count).trimmingCharacters(in: .whitespaces)
                try await send(["type": "response.create", "response": [
                    "instructions": "\(instructions)\n\nRight now, say exactly these words as your own, in your usual voice, and nothing else: \(words)\nDon't add anything of your own: no hints, pieces, squares or moves.",
                    "tool_choice": "none",
                ]])
            } else if text.hasPrefix("[Board]") {
                // A board comment repeats the engine's facts in plain words; anything added is a guess.
                try await send(["type": "response.create", "response": [
                    "instructions": "\(instructions)\n\nRight now, comment on the last [Board] message in one or two short sentences. Use only what it tells you, retold the way you'd say it across the board: no other moves, squares, pieces or \"what if\" positions. If it says what the student could have done, say it was before their move. \(speakDirectly)",
                ]])
            } else {
                try await send(["type": "response.create"])
            }
            responseActive = true
            state = .thinking
        } catch {
            note("could not send: \(error.localizedDescription)")
        }
    }

    private func flushQueue() {
        guard !isBusy, !queuedMessages.isEmpty else { return }
        let message = queuedMessages.removeFirst()
        Task { await sendMessage(message) }
    }

    private func send(_ event: [String: Any]) async throws {
        guard let socket else { return }
        let data = try JSONSerialization.data(withJSONObject: event)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    // MARK: Events

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let text: String? = switch message {
                case .string(let string): string
                case .data(let data): String(data: data, encoding: .utf8)
                @unknown default: nil
                }
                if let text { await handle(text) }
            } catch {
                let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                note("connection ended: \(error.localizedDescription) \(reason)")
                if socket === task {
                    stop()
                    // The app reconnects; until then the built-in voice carries on.
                    onDisconnected?()
                }
                return
            }
        }
    }

    /// Handles the current event names and the older beta ones.
    private func handle(_ text: String) async {
        guard let data = text.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "conversation.item.added", "conversation.item.created", "conversation.item.done":
            // The server's ID for a keyed context item; the one it replaces is deleted.
            if let item = event["item"] as? [String: Any], let id = item["id"] as? String,
               let text = (item["content"] as? [[String: Any]])?.first?["text"] as? String,
               let index = pendingKeyedItems.firstIndex(where: { $0.text == text }) {
                let key = pendingKeyedItems.remove(at: index).key
                if let old = keyedItems[key] {
                    Task { try? await send(["type": "conversation.item.delete", "item_id": old]) }
                    if !loggedReplacement {
                        loggedReplacement = true
                        gameLog.append("Conversation: replaced the previous \(key) item in the context")
                    }
                }
                keyedItems[key] = id
            }
        case "session.created":
            keyedItems = [:]
            pendingKeyedItems = []
            gameLog.append("Conversation: session created")
            await configure()
        case "session.updated":
            sessionAccepted = true
            let session = event["session"] as? [String: Any]
            let voice = ((session?["audio"] as? [String: Any])?["output"] as? [String: Any])?["voice"] as? String ?? "?"
            gameLog.append("Conversation: ready with voice \(voice)")
        case "input_audio_buffer.speech_started":
            audio.flushPlayback()
            nextReplyIsBoardComment = false
            nextReplyIsAppPrompted = false
            state = .listening
        case "conversation.item.input_audio_transcription.completed":
            let said = (event["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !said.isEmpty {
                studentText = said
                onStudentLine?(said)
            }
        case "response.created":
            responseActive = true
            spokenItemID = nil
            firstItemText = ""
            playedItems = []
            droppedItems = []
            heldItem = nil
            replyIsBoardComment = nextReplyIsBoardComment
            nextReplyIsBoardComment = false
            replyIsAppPrompted = nextReplyIsAppPrompted
            nextReplyIsAppPrompted = false
            coachText = ""
            replyAudible = true
            replyStalled = false
            replySaid = nil
            replyAudioBytes = 0
            mentionedSquares = []
            litSquares = []
            replyAudioStart = nil
            replyNumber += 1
            onSquaresMentioned?("")
            state = .thinking
        case "response.output_audio.delta", "response.audio.delta":
            guard let delta = event["delta"] as? String, let chunk = Data(base64Encoded: delta) else { break }
            let item = event["item_id"] as? String ?? spokenItemID ?? "reply"
            if spokenItemID == nil {
                spokenItemID = item
                playedItems.insert(item)
            }
            if droppedItems.contains(item) || replyStalled { break }
            if playedItems.contains(item) {
                playChunk(chunk)
            } else if heldItem == nil || heldItem?.id == item {
                // A further message in the same reply waits until its first words show whether it repeats the first.
                heldItem = (item, heldItem?.text ?? "", (heldItem?.audio ?? []) + [chunk])
            }
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            guard let delta = event["delta"] as? String else { break }
            let item = event["item_id"] as? String ?? spokenItemID ?? "reply"
            if playedItems.contains(item) || spokenItemID == nil {
                if item == spokenItemID || spokenItemID == nil { firstItemText += delta }
                coachText += delta
                noteSquares(in: coachText)
            } else if heldItem?.id == item {
                heldItem?.text += delta
                if (heldItem?.text.count ?? 0) >= 40 { decideHeldItem() }
            }
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            let item = event["item_id"] as? String ?? spokenItemID ?? "reply"
            if heldItem?.id == item {
                heldItem?.text = event["transcript"] as? String ?? heldItem?.text ?? ""
                decideHeldItem()
            }
            guard playedItems.contains(item) || spokenItemID == nil else { break }
            let said = (event["transcript"] as? String ?? coachText).trimmingCharacters(in: .whitespacesAndNewlines)
            replySaid = said
            if !said.isEmpty {
                onCoachLine?(said)
                remindIfSpokeInThirdPerson(said)
                if !replyAudible || replyAudioBytes == 0 {
                    gameLog.append("Conversation: live audio was not playable (\(replyAudioBytes) bytes); using the system voice")
                    Task { await fallbackSpeaker?(said) }
                }
            }
        case "response.function_call_arguments.done":
            if let id = event["call_id"] as? String, let name = event["name"] as? String {
                pendingCalls.append((id, name, event["arguments"] as? String ?? "{}"))
            }
        case "response.done":
            if heldItem != nil { decideHeldItem() }
            responseActive = false
            if !pendingCalls.isEmpty {
                await runPendingCalls()
            } else if !audio.isPlaying {
                state = .listening
                flushQueue()
            }
        case "error":
            let message = (event["error"] as? [String: Any])?["message"] as? String ?? "Unknown error"
            note("error event: \(message)")
            if appMessageRole == "system", message.localizedCaseInsensitiveContains("role") {
                // Fall back to sending the app's messages as the user, and send the refused one again.
                appMessageRole = "user"
                gameLog.append("Conversation: system messages were refused; sending app messages as the user")
                if let last = lastAppMessage { Task { await sendMessage(last) } }
            }
            if message.contains("active response") { responseActive = true }
            if !sessionAccepted, !retriedMinimalSetup, message.contains("session") {
                retriedMinimalSetup = true
                gameLog.append("Conversation: the session setup was rejected; retrying with the essentials")
                await configure(minimal: true)
            }
        default:
            break
        }
    }

    /// Answers the model's tool calls with the engine, then lets it continue.
    private func runPendingCalls() async {
        let calls = pendingCalls
        pendingCalls = []
        state = .checking
        for call in calls {
            let output = fromCoachSeat(await toolHandler?(call.name, call.arguments) ?? "{\"error\": \"no handler\"}")
            gameLog.append("Conversation tool \(call.name) \(call.arguments): \(output.prefix(300))")
            try? await send([
                "type": "conversation.item.create",
                "item": ["type": "function_call_output", "call_id": call.id, "output": output],
            ])
        }
        try? await send(["type": "response.create"])
        responseActive = true
        state = .thinking
        let reply = replyNumber
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.replyNumber == reply, self.isConnected else { return }
            self.gameLog.append("Conversation: no reply 5 seconds after a tool call; asking again")
            try? await self.send(["type": "response.create"])
        }
    }

    /// Finds square names such as "f3" in what the coach has said so far and reports new ones.
    private func noteSquares(in text: String) {
        let found = text.matches(of: /\b([a-h][1-8])\b/).compactMap { Squares.parse($0.output.1) }
        let new = found.filter { !mentionedSquares.contains($0) }
        guard !new.isEmpty else { return }
        mentionedSquares += new
        // The words arrive ahead of the audio; light each square when playback reaches the audio received with it.
        let position = Double(replyAudioBytes) / 48_000
        let fireAt = (replyAudioStart ?? Date()).addingTimeInterval(max(0, position - 0.2))
        let reply = replyNumber
        let spoken = text
        Task { @MainActor [weak self] in
            let delay = fireAt.timeIntervalSinceNow
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, self.replyNumber == reply else { return }
            self.litSquares += new
            self.onSquaresMentioned?(spoken)
        }
    }

    private func note(_ problem: String) {
        lastError = problem
        logger.error("Conversation: \(problem, privacy: .public)")
        gameLog.append("Conversation: \(problem)")
    }
}
