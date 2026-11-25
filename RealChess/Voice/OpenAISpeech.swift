import AVFoundation
import Foundation

/// Reads the coach's text with OpenAI's text-to-speech voices. It only reads what it is given, unlike the live
/// voice model, which can add words of its own.
@MainActor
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

    private var player: AVAudioPlayer?
    private var finished: CheckedContinuation<Void, Never>?

    var isSpeaking: Bool { player?.isPlaying == true }

    /// Speaks `text` and returns when it has been read out, or when it is stopped.
    func speak(_ text: String, voice: String, key: String) async throws {
        stop()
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
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        self.player = player
        await withCheckedContinuation { continuation in
            finished = continuation
            if !player.play() { finish() }
        }
    }

    func stop() {
        player?.stop()
        finish()
    }

    private func finish() {
        finished?.resume()
        finished = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finish() }
    }
}
