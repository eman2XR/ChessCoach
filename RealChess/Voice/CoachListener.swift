import AVFoundation
import Foundation
import Observation
import os
import Speech

/// Push-to-talk transcription with SpeechAnalyzer, fully on device.
@MainActor
@Observable
final class CoachListener {
    enum ListenerError: LocalizedError {
        case microphoneDenied
        case speechDenied
        case noAudioFormat

        var errorDescription: String? {
            switch self {
            case .microphoneDenied: "Microphone access is off for Real Chess."
            case .speechDenied: "Speech recognition is off for Real Chess."
            case .noAudioFormat: "No audio format is available for transcription."
            }
        }
    }

    private(set) var isListening = false
    private(set) var transcript = ""

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var resultsTask: Task<String, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Listener")

    func start() async throws {
        guard !isListening else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw ListenerError.microphoneDenied }
        guard await Self.speechAuthorized() else { throw ListenerError.speechDenied }

        // English first: the coach and the chess words are English, and other languages mishear them.
        var locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        if locale == nil { locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) }
        let transcriberLocale = locale ?? Locale(identifier: "en-US")
        let transcriber = SpeechTranscriber(locale: transcriberLocale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ListenerError.noAudioFormat
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)

        transcript = ""
        resultsTask = Task { [weak self] in
            var finalized = ""
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        finalized += text
                        self?.transcript = finalized
                    } else {
                        self?.transcript = finalized + text
                    }
                }
            } catch {
                self?.logger.error("Transcription ended with an error: \(error.localizedDescription, privacy: .public)")
            }
            return finalized
        }

        let session = AVAudioSession.sharedInstance()
        #if os(iOS)
        // On a phone, recording would otherwise move the coach's voice to the quiet earpiece.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        #else
        try session.setCategory(.playAndRecord, mode: .default)
        #endif
        try session.setActive(true)

        let input = audioEngine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else { throw ListenerError.noAudioFormat }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: Self.makeTap(converter: converter, format: format, continuation: continuation))
        audioEngine.prepare()
        try audioEngine.start()

        self.analyzer = analyzer
        inputContinuation = continuation
        isListening = true
    }

    /// Stops listening and returns the final transcript.
    func stop() async -> String {
        guard isListening else { return "" }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        inputContinuation?.finish()
        inputContinuation = nil
        do {
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            logger.error("Finishing transcription failed: \(error.localizedDescription, privacy: .public)")
        }
        let finalized = await resultsTask?.value ?? ""
        analyzer = nil
        resultsTask = nil
        isListening = false
        let text = finalized.isEmpty ? transcript : finalized
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func speechAuthorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    /// Builds the tap outside the main actor, because the audio engine calls it on its own thread.
    nonisolated private static func makeTap(
        converter: AVAudioConverter,
        format: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let converted = convert(buffer, with: converter, to: format) else { return }
            continuation.yield(AnalyzerInput(buffer: converted))
        }
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var delivered = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if delivered {
                status.pointee = .noDataNow
                return nil
            }
            delivered = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? output : nil
    }
}
