import AVFoundation
import Foundation

/// Reads the coach's text with OpenAI's text-to-speech voices. It only reads what it is given, unlike the live
/// voice model, which can add words of its own. The audio is streamed and played as it arrives, so the coach starts
/// talking after the first fraction of a second instead of after the whole line has been made.
@MainActor
@Observable
final class OpenAISpeech: NSObject {
    static let endpoint = URL(string: "https://api.openai.com/v1/audio/speech")
    static let model = "gpt-4o-mini-tts"
    /// The raw format OpenAI streams: 24 kHz, 16-bit, mono.
    static let sampleRate = 24_000.0
    /// How the lines are read unless the player describes it differently: a calm, wise old coach.
    static let defaultStyle = """
    Voice: an older man, a wise and gentle chess teacher in his seventies who has seen every kind of game, \
    sitting across the board in a quiet study. Tone: calm, soothing and kind, with quiet warmth and a little \
    gentle humour, never excited, never like an announcer. Pacing: slow and unhurried, with soft pauses between \
    sentences, as if he has all the time in the world. Lower, softer delivery; let the key idea land with a \
    slight emphasis. A mistake is met with patience, as something to learn from. Pronounce chess words \
    naturally: "knight to f3", "castles", "en passant".
    """

    enum Failure: LocalizedError {
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .http(let status, let body): "OpenAI speech returned status \(status): \(body)"
            }
        }
    }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var finished: CheckedContinuation<Void, Never>?
    /// Bumped by every new line and every stop, so audio from a line that was superseded is never played.
    @ObservationIgnored private var generation = 0

    /// True while a line is playing, so the coach's face can talk.
    private(set) var isSpeaking = false
    /// Audio received for the current line, in frames, whether the whole line has arrived, and a guess at its
    /// length from its words, used until it has.
    @ObservationIgnored private var receivedFrames = 0
    @ObservationIgnored private var streamDone = false
    @ObservationIgnored private var estimatedSeconds = 1.0

    /// How far through the current line the voice is, from 0 to 1, or nil when nothing is playing.
    var spokenFraction: Double? {
        guard isSpeaking, let nodeTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: nodeTime) else { return nil }
        let played = Double(playerTime.sampleTime) / Self.sampleRate
        let received = Double(receivedFrames) / Self.sampleRate
        let total = streamDone ? received : max(received, estimatedSeconds)
        return min(1, max(0, played / max(0.1, total)))
    }

    /// Speaks `text` and returns when it has been read out, or when it is stopped.
    func speak(_ text: String, voice: String, key: String, style: String = OpenAISpeech.defaultStyle) async throws {
        stop()
        let mine = generation
        receivedFrames = 0
        streamDone = false
        // A calm voice reads about two and a half words a second.
        estimatedSeconds = Double(text.split(separator: " ").count) / 2.4 + 0.5
        guard let url = Self.endpoint, let format else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.model,
            "voice": voice,
            "input": text,
            "response_format": "pcm",
            "instructions": style,
        ])
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > 300 { break }
            }
            throw Failure.http(status, String(decoding: body, as: UTF8.self))
        }
        try startEngine(format: format)

        // A tenth of a second of audio per buffer: small enough to start quickly, large enough to play smoothly.
        let chunkBytes = Int(Self.sampleRate / 10) * 2
        var pending = Data()
        var scheduled = 0
        for try await byte in bytes {
            guard mine == generation else { return }
            pending.append(byte)
            if pending.count >= chunkBytes {
                schedule(pending, format: format)
                scheduled += 1
                pending.removeAll(keepingCapacity: true)
                if scheduled == 1 {
                    node.play()
                    isSpeaking = true
                }
            }
        }
        guard mine == generation else { return }
        streamDone = true
        if pending.count >= 2 {
            schedule(pending, format: format)
            scheduled += 1
        }
        guard scheduled > 0 else { return }
        if !node.isPlaying {
            node.play()
            isSpeaking = true
        }
        // An empty last buffer marks the end: its completion means everything before it has been played.
        await withCheckedContinuation { continuation in
            finished = continuation
            guard let end = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1) else {
                finish()
                return
            }
            end.frameLength = 0
            node.scheduleBuffer(end, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.finish()
                }
            }
        }
    }

    func stop() {
        generation += 1
        node.stop()
        finish()
    }

    private func startEngine(format: AVAudioFormat) throws {
        if !connected {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            connected = true
        }
        if !engine.isRunning { try engine.start() }
    }

    /// Turns 16-bit samples into a float buffer and queues it for playback.
    private func schedule(_ data: Data, format: AVAudioFormat) {
        let frames = data.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        receivedFrames += frames
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<frames { channel[index] = Float(Int16(littleEndian: samples[index])) / 32_768 }
        }
        node.scheduleBuffer(buffer)
    }

    private func finish() {
        isSpeaking = false
        finished?.resume()
        finished = nil
    }
}
