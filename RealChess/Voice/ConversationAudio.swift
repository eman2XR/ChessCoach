import AVFoundation
import Foundation
import os

/// Microphone capture and speaker playback for a live voice conversation, on one audio engine with the system's
/// voice processing so the coach doesn't hear itself. Captured audio is converted to 24 kHz 16-bit mono.
final class ConversationAudio: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var micEnabled = true
    private var scheduled = 0
    /// When everything queued so far should have finished playing, used when the player's own completion
    /// callbacks don't arrive (for example after the system reconfigures audio).
    private var playbackEnd = Date.distantPast
    private var configurationObserver: NSObjectProtocol?

    /// Audio is only sent while the student is speaking. The gate opens when the level passes the threshold,
    /// sends the moments just before so the first syllable isn't lost, and closes a second after the voice stops,
    /// followed by a little silence so the server can tell the turn has ended.
    private var gateOpen = false
    private var lastVoice = Date.distantPast
    private var preRoll: [Data] = []
    private static let preRollChunks = 3
    private static let hangover: TimeInterval = 1.0
    private static let speechThreshold: Float = 0.015
    /// Higher while the coach is talking, so its own voice leaking into the microphone doesn't count as speech.
    private static let speechThresholdWhilePlaying: Float = 0.06
    private static let closingSilence = Data(count: 24_000 * 2 * 6 / 10)
    /// Receives the microphone level from 0 to 1 and whether speech is being sent, about twenty times a second.
    var onLevel: (@Sendable (Float, Bool) -> Void)?
    /// Receives problems worth recording, such as the engine stopping.
    var onProblem: (@Sendable (String) -> Void)?
    /// Called when audio was queued but the engine isn't actually playing it; the engine has been rebuilt by then.
    var onStalled: (@MainActor @Sendable () -> Void)?
    private var renderCheckPending = false
    private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "ConversationAudio")

    let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)
    let captureFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)

    /// Receives each chunk of captured audio, on the audio thread.
    var onCapture: (@Sendable (Data) -> Void)?
    /// Called on the main actor when everything scheduled has played.
    var onPlaybackDrained: (@MainActor @Sendable () -> Void)?

    var isRunning: Bool { engine.isRunning }

    func start() throws {
        guard !engine.isRunning else { return }
        guard let playbackFormat, let captureFormat else { throw CocoaError(.featureUnsupported) }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        try session.setActive(true)
        try engine.inputNode.setVoiceProcessingEnabled(true)
        // Voice processing ducks all other audio by default, which silenced the board's sound effects. Duck as
        // little as possible, and only while someone is talking.
        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
            enableAdvancedDucking: true, duckingLevel: .min
        )
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inputFormat, to: captureFormat)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2400, format: inputFormat) { [weak self] buffer, _ in
            self?.capture(buffer)
        }
        engine.prepare()
        try engine.start()
        player.play()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // A plain restart can leave the engine running without playing anything, so it's rebuilt.
            self?.rebuild(reason: "the audio configuration changed")
        }
    }

    /// Starts the engine and player again after the system stopped them.
    @discardableResult
    func restart(reason: String) -> Bool {
        guard isSetUp else { return false }
        do {
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
            player.play()
            onProblem?("audio restarted after \(reason)")
            return true
        } catch {
            onProblem?("audio could not restart after \(reason): \(error.localizedDescription)")
            return false
        }
    }

    /// Tears the audio graph down and builds it again, for when the system changed the audio route or format.
    @discardableResult
    func rebuild(reason: String) -> Bool {
        guard isSetUp else { return false }
        stop()
        engine.detach(player)
        engine.reset()
        lock.withLock {
            scheduled = 0
            playbackEnd = .distantPast
        }
        do {
            try start()
            onProblem?("audio rebuilt after \(reason)")
            return true
        } catch {
            onProblem?("audio could not be rebuilt after \(reason): \(error.localizedDescription)")
            return false
        }
    }

    /// Whether the audio graph has been built; before that the player can't be started or stopped.
    private var isSetUp: Bool { player.engine != nil }

    func stop() {
        guard isSetUp else { return }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setMicrophone(_ enabled: Bool) {
        lock.withLock { micEnabled = enabled }
    }

    /// Queues 24 kHz 16-bit mono audio for playback. Returns false when nothing could be played.
    @discardableResult
    func play(_ pcm: Data) -> Bool {
        guard let playbackFormat else { return false }
        if !engine.isRunning || !player.isPlaying, !restart(reason: "playback found the engine stopped") { return false }
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = frames
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<Int(frames) {
                channel[index] = Float(Int16(littleEndian: samples[index])) / 32768
            }
        }
        let duration = Double(frames) / playbackFormat.sampleRate
        let end = lock.withLock { () -> Date in
            scheduled += 1
            playbackEnd = max(playbackEnd, Date()).addingTimeInterval(duration)
            return playbackEnd
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            let remaining = self.lock.withLock { () -> Int in
                self.scheduled = max(0, self.scheduled - 1)
                return self.scheduled
            }
            if remaining == 0 { self.reportDrained() }
        }
        if !player.isPlaying { player.play() }
        // Shortly after playback starts, make sure the player is really rendering.
        if !renderCheckPending {
            renderCheckPending = true
            let startedAt = player.lastRenderTime.flatMap { $0.isSampleTimeValid ? $0.sampleTime : nil }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.checkRendering(since: startedAt)
            }
        }
        // If the completion callbacks are lost, playback is treated as finished a moment after it should have ended.
        DispatchQueue.main.asyncAfter(deadline: .now() + end.timeIntervalSinceNow + 1.5) { [weak self] in
            self?.expireStalePlayback()
        }
        return true
    }

    /// When audio is queued but the player's clock hasn't moved, the engine is running without producing sound.
    private func checkRendering(since startedAt: AVAudioFramePosition?) {
        renderCheckPending = false
        guard isPlaying else { return }
        let now = player.lastRenderTime.flatMap { $0.isSampleTimeValid ? $0.sampleTime : nil }
        guard now == nil || now == startedAt else { return }
        onProblem?("queued audio isn't playing")
        rebuild(reason: "audio stopped playing")
        if let onStalled { Task { @MainActor in onStalled() } }
    }

    private func expireStalePlayback() {
        let stale = lock.withLock { () -> Bool in
            guard scheduled > 0, Date().timeIntervalSince(playbackEnd) > 1.2 else { return false }
            scheduled = 0
            return true
        }
        if stale {
            onProblem?("playback finished without the player reporting it")
            reportDrained()
        }
    }

    private func reportDrained() {
        guard let drained = onPlaybackDrained else { return }
        Task { @MainActor in drained() }
    }

    /// Drops everything queued for playback, for when the student interrupts.
    func flushPlayback() {
        guard isSetUp else { return }
        player.stop()
        lock.withLock {
            scheduled = 0
            playbackEnd = .distantPast
        }
        player.play()
    }

    var isPlaying: Bool { lock.withLock { scheduled > 0 } }

    private func capture(_ buffer: AVAudioPCMBuffer) {
        guard lock.withLock({ micEnabled }), let converter, let captureFormat else { return }
        let ratio = captureFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: captureFormat, frameCapacity: capacity) else { return }
        let source = SingleBufferSource(buffer)
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in source.next(status) }
        guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return }
        let chunk = Data(bytes: samples[0], count: Int(output.frameLength) * 2)
        let level = rms(samples[0], count: Int(output.frameLength))
        gate(chunk, level: level)
        onLevel?(min(1, level * 8), gateOpen)
    }

    private func gate(_ chunk: Data, level: Float) {
        let threshold = isPlaying ? Self.speechThresholdWhilePlaying : Self.speechThreshold
        let now = Date()
        if level >= threshold { lastVoice = now }
        let speaking = now.timeIntervalSince(lastVoice) < Self.hangover
        if speaking {
            if !gateOpen {
                gateOpen = true
                preRoll.forEach { onCapture?($0) }
                preRoll = []
            }
            onCapture?(chunk)
        } else {
            if gateOpen {
                gateOpen = false
                onCapture?(Self.closingSilence)
            }
            preRoll.append(chunk)
            if preRoll.count > Self.preRollChunks { preRoll.removeFirst() }
        }
    }

    private func rms(_ samples: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<count {
            let value = Float(samples[index]) / 32768
            sum += value * value
        }
        return (sum / Float(count)).squareRoot()
    }
}

/// Hands one buffer to an audio converter, then reports that no more data is available for now.
private final class SingleBufferSource: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
