import Foundation
import OSLog

/// Reads the coach's text with a Gemini Live voice. Each line opens a short Live API session over a WebSocket: the
/// session is told to read the text word for word in the coach's voice, and the audio is played as it streams in.
@MainActor
@Observable
final class GeminiLiveSpeech {
    enum Failure: LocalizedError {
        case noModel
        case closed(String)
        case timedOut
        case noAudio

        var errorDescription: String? {
            switch self {
            case .noModel: "No Gemini Live model is available for this key"
            case .closed(let reason): "The Gemini Live session closed: \(reason)"
            case .timedOut: "Gemini Live took too long to answer"
            case .noAudio: "Gemini Live returned no audio"
            }
        }
    }

    private static let log = Logger(subsystem: "com.emanuelapple.RealChess", category: "GeminiLive")
    private static let modelDefaultsKey = "geminiLiveModel"
    private static let endpoint = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    @ObservationIgnored private let player = PCMStreamPlayer()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var estimatedSeconds = 1.0
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    /// After a failure that will keep happening, such as a used-up quota, Live isn't tried again until this time.
    @ObservationIgnored private var restingUntil: Date?

    private(set) var isSpeaking = false

    var spokenFraction: Double? {
        guard isSpeaking else { return nil }
        return player.playedFraction(estimatedSeconds: estimatedSeconds)
    }

    /// Speaks `text` and returns when it has been read out, or when it is stopped. Each Live model is tried in
    /// turn until one reads the line, and the one that worked is tried first next time.
    func speak(_ text: String, voice: String, key: String, style: String) async throws {
        stop()
        let mine = generation
        if let restingUntil, restingUntil > .now { throw GeminiSpeech.Failure.resting(restingUntil) }
        estimatedSeconds = Double(text.split(separator: " ").count) / 2.4 + 0.5
        let models = await Self.liveModels(key: key)
        guard !models.isEmpty else { throw Failure.noModel }
        var lastError: Error = Failure.noModel
        for model in models.prefix(4) {
            guard mine == generation else { return }
            let started = Date.now
            do {
                try await read(text, model: model, voice: voice, key: key, style: style, generation: mine)
                GeminiSpeech.record("live ok \(model) \(voice) \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s, \(text.count) characters")
                UserDefaults.standard.set(model, forKey: Self.modelDefaultsKey)
                return
            } catch {
                GeminiSpeech.record("live \(model) failed after \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s: \(error.localizedDescription)")
                lastError = error
                let message = error.localizedDescription.lowercased()
                // A refused key fails the same way on every model.
                if message.contains("api key") || message.contains("permission") { break }
                // Without audio started, the next model is worth a try; once the voice was heard, it isn't.
                if isSpeaking { break }
            }
        }
        // Every model refused, so the next lines skip Live for a while instead of waiting on it each time.
        restingUntil = Date.now.addingTimeInterval(20 * 60)
        throw lastError
    }

    func stop() {
        generation += 1
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        player.stop()
        isSpeaking = false
    }

    private func read(_ text: String, model: String, voice: String, key: String, style: String, generation mine: Int) async throws {
        guard var components = URLComponents(string: Self.endpoint) else { return }
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = components.url else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        defer {
            task.cancel(with: .normalClosure, reason: nil)
            if socket === task { socket = nil }
        }

        let instruction = """
        You are the voice of a chess coach: \(style). You only read text aloud. When you receive text, say exactly \
        those words, in that order, and nothing else: no greeting, no answer, no comment, no extra words. Speak at \
        a normal conversational speed, the way people talk, without slowing down or pausing long between sentences.
        """
        try await send(task, [
            "setup": [
                "model": "models/\(model)",
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]],
                ],
                "systemInstruction": ["parts": [["text": instruction]]],
                // A transcript of what the voice actually said, to catch a line it didn't read as written.
                "outputAudioTranscription": [String: Any](),
            ],
        ])
        var said = ""
        var ready = false
        var started = false
        var turnDone = false
        // Waiting on the socket can last forever if the connection goes quiet, and every later line waits behind
        // this one, so a watchdog closes it: no audio within 10 seconds, 8 seconds of silence once it has started,
        // or 60 seconds in all.
        let opened = Date.now
        // Shared with the watchdog by reference, so it sees the audio arrive.
        let watch = WatchState()
        let watchdog = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                let now = Date.now
                if (!watch.started && now.timeIntervalSince(opened) > 10) || now.timeIntervalSince(watch.lastMessage) > 8
                    || now.timeIntervalSince(opened) > 60 {
                    watch.timedOut = true
                    task.cancel(with: .normalClosure, reason: nil)
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        while !turnDone {
            guard mine == generation else { return }
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                guard mine == generation else { return }
                if watch.timedOut { throw Failure.timedOut }
                let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                throw Failure.closed(reason.isEmpty ? error.localizedDescription : reason)
            }
            watch.lastMessage = .now
            let data: Data = switch message {
            case .data(let data): data
            case .string(let string): Data(string.utf8)
            @unknown default: Data()
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if object["setupComplete"] != nil, !ready {
                ready = true
                try await send(task, [
                    "clientContent": [
                        // Framed as a script to read, so the model doesn't take the line as something said to it
                        // and answer it.
                        "turns": [["role": "user", "parts": [["text": Self.script(text)]]]],
                        "turnComplete": true,
                    ],
                ])
                continue
            }
            guard let content = object["serverContent"] as? [String: Any] else { continue }
            if let piece = (content["outputTranscription"] as? [String: Any])?["text"] as? String { said += piece }
            let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts {
                guard let inline = part["inlineData"] as? [String: Any],
                      let encoded = inline["data"] as? String,
                      let audio = Data(base64Encoded: encoded) else { continue }
                let rate = Self.sampleRate(fromMIME: inline["mimeType"] as? String ?? "")
                try player.enqueue(pcm16: audio, sampleRate: rate)
                if !started {
                    started = true
                    watch.started = true
                    isSpeaking = true
                }
            }
            if content["turnComplete"] as? Bool == true || content["generationComplete"] as? Bool == true {
                turnDone = true
            }
        }
        guard mine == generation else { return }
        guard started else { throw Failure.noAudio }
        lastFidelity = Self.fidelity(said: said, text: text)
        #if DEBUG
        GeminiSpeech.record(String(format: "live said (%.0f%% of the line): %@", lastFidelity * 100, said.trimmingCharacters(in: .whitespacesAndNewlines)))
        #endif
        await player.finishAndWait()
        if mine == generation { isSpeaking = false }
    }

    /// How much of the line the voice actually said, from 0 to 1: the share of the line's letters found, in order,
    /// in the transcript. 1 when there is no transcript to compare.
    private(set) var lastFidelity: Double = 1

    static func fidelity(said: String, text: String) -> Double {
        // Letters and digits only: the transcript's spacing and punctuation don't match the text's.
        func letters(_ string: String) -> [Character] { Array(string.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let spoken = letters(said)
        let wanted = letters(text)
        guard !spoken.isEmpty, !wanted.isEmpty else { return 1 }
        // The longest common subsequence, as a share of the line.
        var previous = [Int](repeating: 0, count: spoken.count + 1)
        for character in wanted {
            var current = [Int](repeating: 0, count: spoken.count + 1)
            for (index, other) in spoken.enumerated() {
                current[index + 1] = character == other ? previous[index] + 1 : max(previous[index + 1], current[index])
            }
            previous = current
        }
        return Double(previous[spoken.count]) / Double(wanted.count)
    }

    /// The line as a script for the voice to read out, word for word.
    static func script(_ text: String) -> String {
        "Read the following text aloud exactly as written, word for word, and say nothing else. It is not a question "
            + "or a message to you; don't answer or comment on it.\n\nTEXT:\n\(text)"
    }

    private func send(_ task: URLSessionWebSocketTask, _ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private static func sampleRate(fromMIME mime: String) -> Double {
        for field in mime.split(separator: ";") {
            let pair = field.split(separator: "=")
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == "rate", let rate = Double(pair[1]) {
                return rate
            }
        }
        return 24_000
    }

    /// Gemini's Live voice models, best first: the one that last worked, then the rest by version. Found once from
    /// the API's model list and kept for the session.
    private static var cachedModels: [String]?

    static func liveModels(key: String) async -> [String] {
        var ranked = cachedModels ?? []
        if ranked.isEmpty, let url = URL(string: "\(GeminiSpeech.baseURL)/models?pageSize=1000") {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let models = object["models"] as? [[String: Any]] {
                let excluded = ["transcribe", "translate", "thinking", "robotics", "image", "embedding"]
                ranked = models
                    .filter { ($0["supportedGenerationMethods"] as? [String])?.contains("bidiGenerateContent") == true }
                    .compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
                    .filter { name in
                        name.hasPrefix("gemini-") && (name.contains("live") || name.contains("native-audio"))
                            && !excluded.contains { name.contains($0) }
                    }
                    .sorted { rank($0) > rank($1) }
                cachedModels = ranked
                GeminiSpeech.record("live models to try: \(ranked.joined(separator: ", "))")
            }
        }
        if let worked = UserDefaults.standard.string(forKey: modelDefaultsKey), ranked.contains(worked) {
            ranked.removeAll { $0 == worked }
            ranked.insert(worked, at: 0)
        }
        return ranked
    }

    /// Prefers native-audio Flash models with the highest version, then released models over previews.
    private static func rank(_ name: String) -> Double {
        let version = name.split(separator: "-").compactMap { Double($0) }.first ?? 0
        var score = version * 100
        if name.contains("native-audio") { score += 20 }
        if name.contains("flash") { score += 10 }
        if !name.contains("preview") { score += 1 }
        return score
    }
}

/// What a line's watchdog needs to see of its progress.
@MainActor
private final class WatchState {
    var started = false
    var lastMessage = Date.now
    var timedOut = false
}
