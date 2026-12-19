import AVFoundation
import Foundation
import OSLog

/// A spoken question to the coach through a Gemini Live session: the microphone streams to Gemini, which hears the
/// question, answers out loud in the coach's voice with the position in mind, and sends both sides as text so they
/// can be shown. Gemini notices when the student stops talking; `finish` ends the question early.
@MainActor
@Observable
final class GeminiLiveAsk {
    @ObservationIgnored var onSpeechSquare: ((String?) -> Void)?
    private(set) var isListening = false
    private(set) var isSpeaking = false
    /// True after the question is over and before the answer starts, while Gemini works it out.
    private(set) var isWaiting = false
    /// What Gemini has heard of the question so far.
    private(set) var transcript = ""

    private static let log = Logger(subsystem: "com.emanuelapple.RealChess", category: "GeminiLiveAsk")
    private static let endpoint = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    nonisolated private static let inputRate = 16_000.0
    /// How long the student has to be quiet before the question counts as finished.
    private static let endPauseMilliseconds = 2500

    @ObservationIgnored private let player = PCMStreamPlayer()
    @ObservationIgnored private let microphone = AVAudioEngine()
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var listeningSince: Date?
    @ObservationIgnored private var waitingSince: Date?
    @ObservationIgnored private var gaveUp: String?
    /// The audio setup from before the question, put back once it is over.
    @ObservationIgnored private var savedAudio: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?

    /// Asks one question and returns the coach's answer as text once it has been spoken, or nil if nothing was heard.
    /// `context` is the coaching instructions and the position.
    func ask(context: String, voice: String, key: String, models: [String]) async throws -> String? {
        stop()
        let mine = generation
        transcript = ""
        var lastError: Error = GeminiLiveSpeech.Failure.noModel
        for model in models.prefix(3) {
            guard mine == generation else { return nil }
            do {
                return try await session(model: model, context: context, voice: voice, key: key, generation: mine)
            } catch {
                guard mine == generation else { return nil }
                GeminiSpeech.record("ask \(model) failed: \(error.localizedDescription.prefix(200))")
                lastError = error
                // Once the student has started talking, another model would miss the question.
                if !transcript.isEmpty || isSpeaking { break }
            }
        }
        throw lastError
    }

    /// The coach's answer as far as it has been spoken, so a stopped answer can still be logged.
    private(set) var answerSoFar = ""

    /// While listening, ends the question now and lets the coach answer what he heard; while he answers, stops him.
    func finish() {
        if isSpeaking || (isWaiting && !isListening) {
            GeminiSpeech.record("ask stopped by the button; heard: \(transcript.trimmingCharacters(in: .whitespaces)); answer so far: \(answerSoFar.trimmingCharacters(in: .whitespaces))")
            stop()
            return
        }
        guard isListening, let socket else { return }
        // Nothing said yet: there's no question to answer.
        if transcript.trimmingCharacters(in: .whitespaces).isEmpty {
            GeminiSpeech.record("ask stopped before anything was said")
            stop()
            return
        }
        stopMicrophone()
        isWaiting = true
        waitingSince = .now
        GeminiSpeech.record("ask ended by the button after \(transcript.count) characters")
        Task { try? await Self.send(socket, ["realtimeInput": ["audioStreamEnd": true]]) }
    }

    func stop() {
        generation += 1
        onSpeechSquare?(nil)
        stopMicrophone()
        restoreAudio()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        player.stop()
        isSpeaking = false
        isWaiting = false
    }

    private func session(model: String, context: String, voice: String, key: String, generation mine: Int) async throws -> String? {
        guard var components = URLComponents(string: Self.endpoint) else { return nil }
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = components.url else { return nil }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        defer {
            stopMicrophone()
            task.cancel(with: .normalClosure, reason: nil)
            if socket === task { socket = nil }
        }
        try await Self.send(task, [
            "setup": [
                "model": "models/\(model)",
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]],
                ],
                "systemInstruction": ["parts": [["text": context]]],
                // The question ends only after a long pause, so thinking aloud mid-sentence doesn't cut it short.
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "endOfSpeechSensitivity": "END_SENSITIVITY_LOW",
                        "silenceDurationMs": Self.endPauseMilliseconds,
                    ],
                ],
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any](),
            ],
        ])
        var answer = ""
        var cueCount = 0
        var audioBytes = 0
        var pending: [(time: Double, name: String)] = []
        let tracker = Task { @MainActor [weak self] in
            while let self, mine == self.generation, !Task.isCancelled {
                if let cue = pending.first, let time = self.player.playbackSeconds, time >= cue.time {
                    pending.removeFirst()
                    self.onSpeechSquare?(cue.name)
                    try? await Task.sleep(for: .milliseconds(300))
                } else {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        defer {
            tracker.cancel()
            if mine == generation { onSpeechSquare?(nil) }
        }
        answerSoFar = ""
        var heardAudio = false
        let started = Date.now
        listeningSince = nil
        waitingSince = nil
        gaveUp = nil
        // Waiting on the socket can last forever if Gemini goes quiet, so a watchdog closes it when a limit passes:
        // nothing said within 12 seconds, no answer 20 seconds after the question, or two minutes in all.
        let watchdog = Task { @MainActor [weak self] in
            var lastTranscript = ""
            var lastChange = Date.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, mine == self.generation else { return }
                let now = Date.now
                // A pause after some words means the question is probably over: show the coach thinking.
                if self.transcript != lastTranscript {
                    lastTranscript = self.transcript
                    lastChange = now
                } else if !self.transcript.isEmpty, self.isListening, !self.isWaiting,
                          now.timeIntervalSince(lastChange) > Double(Self.endPauseMilliseconds) / 1000 + 0.5 {
                    self.isWaiting = true
                    self.waitingSince = now
                }
                var reason: String?
                if let since = self.listeningSince, self.isListening, self.transcript.isEmpty, now.timeIntervalSince(since) > 12 {
                    reason = "nothing heard"
                } else if let since = self.waitingSince, !self.isSpeaking, now.timeIntervalSince(since) > 20 {
                    reason = "no answer"
                } else if now.timeIntervalSince(started) > 120 {
                    reason = "too long"
                }
                if let reason {
                    self.gaveUp = reason
                    task.cancel(with: .normalClosure, reason: nil)
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        while true {
            guard mine == generation else { return nil }
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                // Stopped from the button: no question to answer and nothing to apologize for.
                guard mine == generation else { return nil }
                if let gaveUp {
                    GeminiSpeech.record("ask gave up: \(gaveUp)")
                    isWaiting = false
                    restoreAudio()
                    if gaveUp == "nothing heard" { return nil }
                    throw GeminiLiveSpeech.Failure.timedOut
                }
                let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                throw GeminiLiveSpeech.Failure.closed(reason.isEmpty ? error.localizedDescription : reason)
            }
            let data: Data = switch message {
            case .data(let data): data
            case .string(let string): Data(string.utf8)
            @unknown default: Data()
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if object["setupComplete"] != nil {
                try startMicrophone(sending: task)
                listeningSince = .now
                GeminiSpeech.record("ask listening with \(model) after \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s")
                continue
            }
            guard let content = object["serverContent"] as? [String: Any] else { continue }
            if let heard = (content["inputTranscription"] as? [String: Any])?["text"] as? String {
                transcript += heard
            }
            if let said = (content["outputTranscription"] as? [String: Any])?["text"] as? String {
                answer += said
                answerSoFar = answer
                let cues = SpokenBoardLine(answer).cues
                // Anchor mentions to the queued 24 kHz mono PCM, not network time.
                for cue in cues.dropFirst(cueCount) {
                    pending.append((max(0, Double(audioBytes) / 48_000 - 0.25), cue.name))
                }
                cueCount = cues.count
            }
            let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts {
                guard let inline = part["inlineData"] as? [String: Any],
                      let encoded = inline["data"] as? String,
                      let audio = Data(base64Encoded: encoded) else { continue }
                if !heardAudio {
                    // The coach is answering, so the microphone stops and doesn't pick up his voice.
                    heardAudio = true
                    stopMicrophone()
                    isWaiting = false
                    isSpeaking = true
                    let wait = waitingSince.map { String(format: "%.1f", Date.now.timeIntervalSince($0)) } ?? "?"
                    GeminiSpeech.record("ask answer started \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s in, \(wait)s after the question ended")
                }
                try player.enqueue(pcm16: audio, sampleRate: 24_000)
                audioBytes += audio.count
            }
            if content["turnComplete"] as? Bool == true, heardAudio { break }
        }
        guard mine == generation else { return nil }
        if heardAudio { await player.finishAndWait() }
        if mine == generation { isSpeaking = false }
        restoreAudio()
        GeminiSpeech.record("ask done in \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s; heard \(transcript.count) characters, answered \(answer.count)")
        let spoken = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return spoken.isEmpty ? nil : spoken
    }

    /// Streams the microphone to the session as 16 kHz, 16-bit mono audio.
    private func startMicrophone(sending task: URLSessionWebSocketTask) throws {
        let audioSession = AVAudioSession.sharedInstance()
        if savedAudio == nil { savedAudio = (audioSession.category, audioSession.mode, audioSession.categoryOptions) }
        // Plain recording, not voice chat: voice-chat processing turns all of the app's sound down, and echo
        // cancelling isn't needed because the microphone closes as soon as the coach starts answering.
        try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try audioSession.setActive(true)
        let input = microphone.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.inputRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: target) else { return }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat,
                         block: Self.makeTap(converter: converter, target: target, inputRate: inputFormat.sampleRate, task: task))
        microphone.prepare()
        try microphone.start()
        isListening = true
    }

    /// The microphone callback, built outside the main actor because it runs on the audio thread.
    nonisolated private static func makeTap(converter: AVAudioConverter, target: AVAudioFormat, inputRate: Double,
                                            task: URLSessionWebSocketTask) -> AVAudioNodeTapBlock {
        return { @Sendable buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.inputRate / inputRate) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var supplied = false
            nonisolated(unsafe) let source = buffer
            converter.convert(to: converted, error: nil) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return source
            }
            guard converted.frameLength > 0, let samples = converted.int16ChannelData?[0] else { return }
            let chunk = Data(bytes: samples, count: Int(converted.frameLength) * 2).base64EncodedString()
            Task {
                try? await send(task, ["realtimeInput": ["audio": ["data": chunk, "mimeType": "audio/pcm;rate=16000"]]])
            }
        }
    }

    private func restoreAudio() {
        guard let saved = savedAudio else { return }
        savedAudio = nil
        try? AVAudioSession.sharedInstance().setCategory(saved.category, mode: saved.mode, options: saved.options)
    }

    private func stopMicrophone() {
        guard isListening else { return }
        microphone.inputNode.removeTap(onBus: 0)
        microphone.stop()
        isListening = false
    }

    nonisolated private static func send(_ task: URLSessionWebSocketTask, _ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }
}
