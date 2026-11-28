import RealityKit

/// The board's sound effects, played from the spot on the board where they happen.
@MainActor
final class BoardSounds {
    enum Effect: String, CaseIterable {
        case move
        case capture
        case check
        case gameOver = "game_over"
        case snapBack = "snap_back"

        /// Level in decibels at full volume, so a piece landing is a soft tap beside the voice.
        var baseGain: Double {
            switch self {
            case .move: -6
            case .capture: -5
            case .check: -4
            case .gameOver: -5
            case .snapBack: -9
            }
        }
    }

    var isEnabled = true
    /// From 0 to 1, on top of each effect's own level, which sits well under the coach's voice.
    var volume = 0.7
    private var resources: [Effect: AudioFileResource] = [:]
    private var loadedStyle: ChessSetStyle?

    /// Loads the sounds for `style`: felted taps for the marble set, hardwood clacks for the wooden one.
    func load(for style: ChessSetStyle) async {
        guard loadedStyle != style else { return }
        loadedStyle = style
        let prefix = style.model == .wood ? "wood_" : ""
        for effect in Effect.allCases {
            resources[effect] = try? await AudioFileResource(named: "\(prefix)\(effect.rawValue).wav")
        }
    }

    /// Plays `effect` from `position` in `parent`'s space.
    func play(_ effect: Effect, at position: SIMD3<Float>, in parent: Entity) {
        guard isEnabled, let resource = resources[effect] else { return }
        let emitter = Entity()
        emitter.position = position
        emitter.components.set(SpatialAudioComponent(gain: effect.baseGain + 20 * log10(max(volume, 0.02)), directivity: .beam(focus: 0)))
        parent.addChild(emitter)
        let controller = emitter.playAudio(resource)
        controller.completionHandler = { [weak emitter] in
            emitter?.removeFromParent()
        }
    }
}
