import CoachCore
import RealityKit
import UIKit

/// The checkmated king falls over: a slight wobble, he tips over the edge of his base, falls, bounces once and lies
/// still on his side with his crown on the board. He stays down until the board is reset for the next game or a
/// take-back.
extension BoardScene {
    func toppleKing(on square: Int, side: Side) async {
        guard let king = pieces[square] else { return }
        let rest = king.transform
        // His contact shadow belongs under a standing piece, and it would also widen his measured base.
        #if !os(visionOS)
        king.findEntity(named: ContactShadow.name)?.isEnabled = false
        #endif
        // Measured in the board's frame: the model's own axes are turned, so its height isn't its local y.
        let bounds = king.visualBounds(recursive: true, relativeTo: king.parent, excludeInactive: true)
        let baseRadius = max(0.008, max(bounds.extents.x, bounds.extents.z) / 2)
        let height = max(0.04, bounds.extents.y)
        // He falls sideways from the player's view, toward the middle of the board.
        let direction: Float = Squares.file(square) < 4 ? 1 : -1
        let pivot = SIMD3<Float>(rest.translation.x + direction * baseRadius, bounds.min.y, rest.translation.z)
        // Lying down, he rests on the rim of his base and his crown, which is narrower, so he ends a little past flat.
        let crownRadius = baseRadius * 0.4
        let lying = Float.pi / 2 + atan2(baseRadius - crownRadius, height)

        /// The king turned `angle` radians over the edge of his base.
        func pose(_ angle: Float) -> Transform {
            let turn = simd_quatf(angle: -direction * angle, axis: [0, 0, 1])
            var transform = rest
            transform.translation = pivot + turn.act(rest.translation - pivot)
            transform.rotation = turn * rest.rotation
            return transform
        }

        func animate(_ duration: Double, _ angle: (Float) -> Float) async -> Bool {
            let steps = max(1, Int(duration * 60))
            for step in 1...steps {
                guard pieces[square] === king else { return false }
                king.transform = pose(angle(Float(step) / Float(steps)))
                try? await Task.sleep(for: .milliseconds(16))
            }
            return true
        }

        // A slight wobble.
        guard await animate(0.4, { t in 0.05 * sin(t * .pi * 3) * (1 - t) }) else { return }
        // He tips, slowly at first, then falls.
        guard await animate(0.75, { t in lying * t * t * t }) else { return }
        playSound(.capture, on: square)
        // One small bounce, and still.
        guard await animate(0.22, { t in lying - 0.1 * sin(t * .pi) }) else { return }
        guard pieces[square] === king else { return }
        king.transform = pose(lying)
    }
}
