import AVFoundation
import Foundation
import OSLog

/// Reads the coach's text with Gemini's text-to-speech voices through the Gemini API. The audio arrives as raw
/// 16-bit PCM and is played as it streams in.
@MainActor
@Observable
final class GeminiSpeech: NSObject {
    nonisolated static let baseURL = "https://generativelanguage.googleapis.com/v1beta"
    /// Tried in order when the API's model list can't be read.
    static let fallbackModels = ["gemini-3.1-flash-tts", "gemini-3.1-flash-tts-preview", "gemini-2.5-flash-preview-tts"]
    /// Prebuilt voices that suit a calm older coach, with Google's one-word description of each.
    static let voices: [(name: String, description: String)] = [
        ("Algenib", "Gravelly"),
        ("Charon", "Informative"),
        ("Sadaltager", "Knowledgeable"),
        ("Iapetus", "Clear"),
        ("Umbriel", "Easy-going"),
        ("Orus", "Firm"),
        ("Gacrux", "Mature"),
    ]
    static let defaultVoice = "Algenib"
    /// How the lines are read unless the player describes it differently.
    static let defaultStyle = "a warm, wise older chess coach, relaxed and friendly, speaking at a natural conversational pace"

    enum Failure: LocalizedError {
        case http(Int, String)
        case noAudio
        case resting(Date)

        var errorDescription: String? {
            switch self {
            case .http(let status, let body): "Gemini speech returned status \(status): \(body)"
            case .noAudio: "Gemini speech returned no audio"
            case .resting(let until): "Gemini speech quota is used up until \(until.formatted(date: .omitted, time: .shortened))"
            }
        }
    }

    private static let log = Logger(subsystem: "com.emanuelapple.RealChess", category: "GeminiSpeech")
    private static let modelDefaultsKey = "geminiTTSModel"

    /// After the quota runs out, Gemini isn't asked again until this time, so the system voice answers at once.
    @ObservationIgnored private var restingUntil: Date?
    @ObservationIgnored private let player = PCMStreamPlayer()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var estimatedSeconds = 1.0

    private(set) var isSpeaking = false

    /// How far through the current line the voice is, from 0 to 1, or nil when nothing is playing.
    var spokenFraction: Double? {
        guard isSpeaking else { return nil }
        return player.playedFraction(estimatedSeconds: estimatedSeconds)
    }

    /// Speaks `text` and returns when it has been read out, or when it is stopped.
    func speak(_ text: String, voice: String, key: String, style: String = GeminiSpeech.defaultStyle) async throws {
        stop()
        let mine = generation
        estimatedSeconds = Double(text.split(separator: " ").count) / 2.4 + 0.5
        if let restingUntil, restingUntil > .now { throw Failure.resting(restingUntil) }
        let model = try await Self.ttsModel(key: key)
        guard mine == generation else { return }
        let started = Date.now
        do {
            try await stream(prompt: Self.prompt(text: text, style: style), model: model, voice: voice, key: key, generation: mine)
            Self.record("ok \(model) \(voice) \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s, \(text.count) characters")
        } catch Failure.http(429, let body) {
            // A daily quota comes with a long wait; the time to retry is in the message, else wait ten minutes.
            let until = Date.now.addingTimeInterval(Self.retryDelay(in: body) ?? 600)
            restingUntil = until
            Self.record("quota used up, resting until \(until.formatted(date: .omitted, time: .standard))")
            throw Failure.http(429, body)
        } catch {
            Self.record("failed after \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s: \(error.localizedDescription)")
            throw error
        }
    }

    func stop() {
        generation += 1
        player.stop()
        isSpeaking = false
    }

    /// The line in Gemini's sectioned speech prompt: the profile, scene and director's notes steer the delivery,
    /// and only the transcript is spoken.
    private static func prompt(text: String, style: String) -> String {
        """
        # AUDIO PROFILE: The Coach
        An old man in his seventies: a wise, gentle chess teacher with a low, slightly weathered voice.

        ## THE SCENE
        A quiet study in the evening. He sits across the chessboard from his student.

        ### DIRECTOR'S NOTES
        Style: \(style).
        Pacing: a natural, conversational pace, like talking across the board. Not slow, no drawn-out pauses.

        #### TRANSCRIPT
        \(text)
        """
    }

    private func stream(prompt: String, model: String, voice: String, key: String, generation mine: Int) async throws {
        guard let url = URL(string: "\(Self.baseURL)/models/\(model):streamGenerateContent?alt=sse") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 400 { break }
            }
            Self.log.error("Gemini speech failed with status \(status): \(body, privacy: .public)")
            if status == 404 { UserDefaults.standard.removeObject(forKey: Self.modelDefaultsKey) }
            throw Failure.http(status, body)
        }
        var started = false
        for try await line in bytes.lines {
            guard mine == generation else { return }
            guard line.hasPrefix("data:") else { continue }
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            for chunk in Self.audioChunks(in: Data(json.utf8)) {
                try player.enqueue(pcm16: chunk.data, sampleRate: chunk.sampleRate)
                if !started {
                    started = true
                    isSpeaking = true
                }
            }
        }
        guard mine == generation else { return }
        guard started else { throw Failure.noAudio }
        await player.finishAndWait()
        if mine == generation { isSpeaking = false }
    }

    /// The wait Gemini asks for, from text like "retry in 5m20.1s".
    private static func retryDelay(in body: String) -> TimeInterval? {
        guard let range = body.range(of: #"retry in ([0-9hms.]+)"#, options: .regularExpression) else { return nil }
        var total: TimeInterval = 0
        var number = ""
        for character in body[range].dropFirst("retry in ".count) {
            if character.isNumber || character == "." {
                number.append(character)
            } else if let value = Double(number) {
                total += value * (character == "h" ? 3600 : character == "m" ? 60 : 1)
                number = ""
            }
        }
        return total > 0 ? total : nil
    }

    /// Keeps a short record of each request in a file, for checking on a device why the system voice was used.
    nonisolated static func record(_ line: String) {
        #if DEBUG
        guard let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("gemini-speech.txt") else { return }
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        let entry = Data("\(stamp) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: entry)
            try? handle.close()
        } else {
            try? entry.write(to: url)
        }
        #endif
    }

    /// The base64 audio parts of one streamed response, with the sample rate from each part's MIME type.
    private static func audioChunks(in data: Data) -> [(data: Data, sampleRate: Double)] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = object["candidates"] as? [[String: Any]] else { return [] }
        var chunks: [(Data, Double)] = []
        for candidate in candidates {
            let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts {
                guard let inline = part["inlineData"] as? [String: Any],
                      let encoded = inline["data"] as? String,
                      let audio = Data(base64Encoded: encoded) else { continue }
                let mime = inline["mimeType"] as? String ?? ""
                chunks.append((audio, sampleRate(fromMIME: mime)))
            }
        }
        return chunks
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

    /// The newest Flash text-to-speech model the key can use, found once from the API's model list and remembered.
    private static func ttsModel(key: String) async throws -> String {
        if let saved = UserDefaults.standard.string(forKey: modelDefaultsKey) { return saved }
        var chosen = fallbackModels[0]
        if let url = URL(string: "\(baseURL)/models?pageSize=1000") {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let models = object["models"] as? [[String: Any]] {
                let names = models.compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
                let tts = names.filter { $0.contains("tts") }
                log.info("Gemini text-to-speech models: \(tts.joined(separator: ", "), privacy: .public)")
                let ranked = tts.sorted { rank($0) > rank($1) }
                if let best = ranked.first { chosen = best }
            }
        }
        log.info("Using Gemini text-to-speech model \(chosen, privacy: .public)")
        UserDefaults.standard.set(chosen, forKey: modelDefaultsKey)
        return chosen
    }

    /// Prefers higher version numbers, then Flash over Pro for speed, then released models over previews.
    private static func rank(_ name: String) -> Double {
        let version = name.split(separator: "-").compactMap { Double($0) }.first ?? 0
        var score = version * 100
        if name.contains("flash") { score += 10 }
        if !name.contains("preview") { score += 1 }
        return score
    }
}

/// Plays mono 16-bit PCM as it arrives, converting it to float buffers for an audio player node.
@MainActor
final class PCMStreamPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var receivedFrames = 0
    private var streamDone = false
    private var finished: CheckedContinuation<Void, Never>?
    private var generation = 0

    func enqueue(pcm16 data: Data, sampleRate: Double) throws {
        if format?.sampleRate != sampleRate {
            guard let newFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else { return }
            if format != nil { engine.disconnectNodeOutput(node) } else { engine.attach(node) }
            engine.connect(node, to: engine.mainMixerNode, format: newFormat)
            format = newFormat
        }
        guard let format else { return }
        if !engine.isRunning { try engine.start() }
        let frames = data.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<frames { channel[index] = Float(Int16(littleEndian: samples[index])) / 32_768 }
        }
        receivedFrames += frames
        node.scheduleBuffer(buffer)
        if !node.isPlaying { node.play() }
    }

    /// Waits until everything queued has been played.
    func finishAndWait() async {
        streamDone = true
        guard let format, receivedFrames > 0 else { return }
        let mine = generation
        await withCheckedContinuation { continuation in
            finished = continuation
            guard let end = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1) else {
                resumeFinished()
                return
            }
            end.frameLength = 0
            node.scheduleBuffer(end, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.resumeFinished()
                }
            }
        }
    }

    func stop() {
        generation += 1
        node.stop()
        receivedFrames = 0
        streamDone = false
        resumeFinished()
    }

    var playbackSeconds: Double? {
        guard let format, let nodeTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: nodeTime) else { return nil }
        return Double(playerTime.sampleTime) / format.sampleRate
    }

    func playedFraction(estimatedSeconds: Double) -> Double? {
        guard let format, let played = playbackSeconds else { return nil }
        let received = Double(receivedFrames) / format.sampleRate
        let total = streamDone ? received : max(received, estimatedSeconds)
        return min(1, max(0, played / max(0.1, total)))
    }

    private func resumeFinished() {
        finished?.resume()
        finished = nil
    }
}
