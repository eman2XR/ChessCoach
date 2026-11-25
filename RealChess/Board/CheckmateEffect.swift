import CoachCore
import RealityKit
import UIKit

/// The checkmated king trembles and bursts: a flash, sparks, shards of the king flying out and bouncing on the
/// board, and a shockwave that makes the other pieces hop as it passes. The king stays hidden until the board is
/// reset for the next game or a take-back.
extension BoardScene {
    func explodeKing(on square: Int, side: Side) async {
        guard let king = pieces[square] else { return }
        let center = BoardGeometry.position(of: square)

        // A last shudder.
        let rest = king.transform
        for _ in 0..<14 {
            var shaken = rest
            shaken.translation += [Float.random(in: -1...1) * 0.0022, 0, Float.random(in: -1...1) * 0.0022]
            shaken.rotation = simd_quatf(angle: Float.random(in: -0.09...0.09), axis: [0, 0, 1]) * rest.rotation
            king.transform = shaken
            try? await Task.sleep(for: .milliseconds(45))
        }
        king.transform = rest
        guard pieces[square] === king else { return }
        king.isEnabled = false
        playSound(.capture, on: square)

        let burstPoint = center + [0, 0.035, 0]
        addFlash(at: burstPoint)
        addSparks(at: burstPoint)
        addShockwave(at: center)
        Task { await hopPieces(from: center, except: square) }
        await flingShards(from: burstPoint, side: side)
        // Afterwards the king lies on its square, toppled, so the board still shows who was mated.
        guard pieces[square] === king else { return }
        var toppled = rest
        toppled.rotation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1]) * rest.rotation
        toppled.translation += [0.012, 0.009, 0]
        king.transform = toppled
        king.isEnabled = true
    }

    private func addFlash(at point: SIMD3<Float>) {
        let flash = ModelEntity(mesh: .generateSphere(radius: 0.02),
                                materials: [UnlitMaterial(color: UIColor(red: 1, green: 0.82, blue: 0.45, alpha: 1))])
        flash.position = point
        flash.components.set(OpacityComponent(opacity: 0.9))
        boardRoot.addChild(flash)
        Task {
            for step in 1...18 {
                let t = Float(step) / 18
                flash.scale = .init(repeating: 1 + t * 4)
                flash.components.set(OpacityComponent(opacity: 0.9 * (1 - t)))
                try? await Task.sleep(for: .milliseconds(16))
            }
            flash.removeFromParent()
        }
    }

    private func addSparks(at point: SIMD3<Float>) {
        let holder = Entity()
        holder.position = point
        var sparks = ParticleEmitterComponent()
        sparks.emitterShape = .sphere
        sparks.emitterShapeSize = [0.01, 0.01, 0.01]
        sparks.speed = 0.32
        sparks.speedVariation = 0.16
        sparks.mainEmitter.birthRate = 0
        sparks.mainEmitter.lifeSpan = 0.9
        sparks.mainEmitter.size = 0.0025
        sparks.mainEmitter.acceleration = [0, -0.5, 0]
        sparks.mainEmitter.blendMode = .additive
        sparks.mainEmitter.color = .evolving(start: .single(UIColor(red: 1, green: 0.9, blue: 0.55, alpha: 1)),
                                             end: .single(UIColor(red: 1, green: 0.35, blue: 0.1, alpha: 0)))
        sparks.burstCount = 450
        sparks.isEmitting = false
        sparks.burst()
        holder.components.set(sparks)
        boardRoot.addChild(holder)
        Task {
            try? await Task.sleep(for: .seconds(2))
            holder.removeFromParent()
        }
    }

    private func addShockwave(at point: SIMD3<Float>) {
        let ring = ModelEntity(mesh: .generateCylinder(height: 0.0008, radius: 0.02),
                               materials: [UnlitMaterial(color: UIColor(red: 1, green: 0.78, blue: 0.4, alpha: 1))])
        ring.position = point + [0, 0.002, 0]
        ring.components.set(OpacityComponent(opacity: 0.6))
        boardRoot.addChild(ring)
        Task {
            for step in 1...30 {
                let t = Float(step) / 30
                ring.scale = [1 + t * 14, 1, 1 + t * 14]
                ring.components.set(OpacityComponent(opacity: 0.6 * (1 - t) * (1 - t)))
                try? await Task.sleep(for: .milliseconds(16))
            }
            ring.removeFromParent()
        }
    }

    /// Each piece jumps a little as the shockwave reaches it.
    private func hopPieces(from center: SIMD3<Float>, except square: Int) async {
        let waveSpeed: Float = 0.6
        await withTaskGroup(of: Void.self) { group in
            for (other, entity) in pieces where other != square {
                let distance = simd_distance(BoardGeometry.position(of: other), center)
                let height = max(0.004, 0.018 - distance * 0.04)
                group.addTask { @MainActor in
                    try? await Task.sleep(for: .seconds(Double(distance / waveSpeed)))
                    let rest = entity.transform
                    for step in 1...16 {
                        let t = Float(step) / 16
                        var lifted = rest
                        lifted.translation.y += height * 4 * t * (1 - t)
                        entity.transform = lifted
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    entity.transform = rest
                }
            }
        }
    }

    /// Shards in the king's color fly out, fall, bounce on the board and fade.
    private func flingShards(from point: SIMD3<Float>, side: Side) async {
        let color = side == .white ? UIColor(red: 0.93, green: 0.88, blue: 0.78, alpha: 1) : UIColor(red: 0.16, green: 0.12, blue: 0.10, alpha: 1)
        let gold = UIColor(red: 0.85, green: 0.66, blue: 0.3, alpha: 1)
        struct Shard {
            let entity: ModelEntity
            var velocity: SIMD3<Float>
            let spin: simd_quatf
        }
        var shards: [Shard] = []
        for index in 0..<40 {
            let size = Float.random(in: 0.003...0.009)
            let entity = ModelEntity(mesh: .generateBox(width: size, height: size * Float.random(in: 0.6...1.6), depth: size * 0.7),
                                     materials: [SimpleMaterial(color: index % 7 == 0 ? gold : color, roughness: 0.35, isMetallic: index % 7 == 0)])
            entity.position = point + SIMD3<Float>(Float.random(in: -0.008...0.008), Float.random(in: -0.015...0.015), Float.random(in: -0.008...0.008))
            entity.components.set(OpacityComponent(opacity: 1))
            boardRoot.addChild(entity)
            let angle = Float.random(in: 0..<(2 * .pi))
            let outward = Float.random(in: 0.12...0.42)
            let velocity = SIMD3<Float>(cos(angle) * outward, Float.random(in: 0.25...0.7), sin(angle) * outward)
            let axis = simd_normalize(SIMD3<Float>(Float.random(in: -1...1), Float.random(in: -1...1), Float.random(in: -1...1)) + [0, 0.001, 0])
            shards.append(Shard(entity: entity, velocity: velocity, spin: simd_quatf(angle: Float.random(in: 0.1...0.45), axis: axis)))
        }
        let frame: Float = 1 / 60
        let gravity: Float = 1.6
        let floor: Float = 0.003
        for step in 0..<150 {
            for index in shards.indices {
                var shard = shards[index]
                shard.velocity.y -= gravity * frame
                var position = shard.entity.position + shard.velocity * frame
                if position.y < floor {
                    position.y = floor
                    shard.velocity.y *= -0.35
                    shard.velocity.x *= 0.55
                    shard.velocity.z *= 0.55
                }
                shard.entity.position = position
                if position.y > floor + 0.0005 { shard.entity.orientation = shard.spin * shard.entity.orientation }
                if step > 90 { shard.entity.components.set(OpacityComponent(opacity: Float(150 - step) / 60)) }
                shards[index] = shard
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
        for shard in shards { shard.entity.removeFromParent() }
    }
}
