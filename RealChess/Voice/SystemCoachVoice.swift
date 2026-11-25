import AVFoundation
import Observation

/// Speaks the coach's words with the best installed system voice.
///
/// Apps cannot select Siri's own voices. The best voices available to apps are the Premium
/// voices the user downloads in Settings > Accessibility > Spoken Content > Voices, plus the
/// user's Personal Voice once authorized.
@MainActor
@Observable
final class SystemCoachVoice: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var isSpeaking = false
    /// How far through the current line the voice is, from 0 to 1, so the text can scroll along.
    private(set) var spokenFraction: Double = 0
    var voiceIdentifier: String?
    var rate: Float = 0.5

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var continuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var currentUtterance: ObjectIdentifier?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// English voices other than novelty voices, best quality first.
    static func availableVoices(languagePrefix: String = "en") -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(languagePrefix) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue { return lhs.quality.rawValue > rhs.quality.rawValue }
                return lhs.name < rhs.name
            }
    }

    static var hasPremiumVoice: Bool {
        availableVoices().contains { $0.quality == .premium }
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        if voice.voiceTraits.contains(.isPersonalVoice) { return "Personal Voice" }
        switch voice.quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }

    static func requestPersonalVoice() async -> Bool {
        await withCheckedContinuation { continuation in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// Speaks `text` and returns when it finishes or is interrupted.
    func speak(_ text: String) async {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? Self.availableVoices().first
        utterance.rate = rate
        utterance.postUtteranceDelay = 0.1
        let identifier = ObjectIdentifier(utterance)
        currentUtterance = identifier
        spokenFraction = 0
        isSpeaking = true
        // The synthesizer doesn't always report the end, for example right after the audio session changed; the
        // game must never wait on it forever.
        let limit = Double(text.count) * 0.09 / Double(max(0.3, rate * 2)) + 3
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            self?.finish(utterance: identifier)
        }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        finish(utterance: currentUtterance)
    }

    private func finish(utterance: ObjectIdentifier?) {
        guard utterance == currentUtterance else { return }
        currentUtterance = nil
        isSpeaking = false
        continuation?.resume()
        continuation = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        let identifier = ObjectIdentifier(utterance)
        let fraction = Double(characterRange.location + characterRange.length) / Double(max(1, utterance.speechString.utf16.count))
        Task { @MainActor in
            guard identifier == self.currentUtterance else { return }
            self.spokenFraction = fraction
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let identifier = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(utterance: identifier) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let identifier = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(utterance: identifier) }
    }
}
