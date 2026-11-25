import AVFoundation
import Foundation

/// Reads the coach's text with OpenAI's text-to-speech voices. It only reads what it is given, unlike the live
/// voice model, which can add words of its own.
@MainActor
@Observable
final class OpenAISpeech: NSObject, AVAudioPlayerDelegate {
    static let endpoint = URL(string: "https://api.openai.com/v1/audio/speech")
    static let model = "gpt-4o-mini-tts"

    enum Failure: LocalizedError {
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .http(let status, let body): "OpenAI speech returned status \(status): \(body)"
            }
        }
    }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var finished: CheckedContinuation<Void, Never>?
    /// Bumped by every new line and every stop, so a line still downloading when it was superseded never plays.
    @ObservationIgnored private var generation = 0

    /// True while a line is playing, so the coach's face can talk.
    private(set) var isSpeaking = false

    /// Speaks `text` and returns when it has been read out, or when it is stopped.
    func speak(_ text: String, voice: String, key: String) async throws {
        stop()
        let mine = generation
        guard let url = Self.endpoint else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.model,
            "voice": voice,
            "input": text,
            "response_format": "mp3",
            "instructions": "Speak as a calm, warm chess coach sitting across the board, at a natural pace.",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.http(status, String(decoding: data.prefix(200), as: UTF8.self)) }
        // Stopped or replaced while it downloaded: the newer line wins, this one is dropped.
        guard mine == generation else { return }
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        self.player = player
        await withCheckedContinuation { continuation in
            finished = continuation
            if player.play() { isSpeaking = true } else { finish() }
        }
    }

    func stop() {
        generation += 1
        player?.stop()
        player = nil
        finish()
    }

    private func finish() {
        isSpeaking = false
        finished?.resume()
        finished = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finish() }
    }
}
