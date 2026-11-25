import RealityKit
import simd

/// Flat shapes drawn on the board: arrows with an outline, knight arrows that bend like the move, and rings.
@MainActor
enum BoardShapes {
    /// An arrow lying flat in board space from `start` to `end` (x and z), optionally bending at `corner`.
    static func arrowMesh(start: SIMD2<Float>, corner: SIMD2<Float>?, end: SIMD2<Float>,
                          shaftWidth: Float, headLength: Float, headWidth: Float) -> MeshResource? {
        let points = [start] + (corner.map { [$0] } ?? []) + [end]
        guard let last = points.last, let beforeLast = points.dropLast().last else { return nil }
        let finalDirection = simd_normalize(last - beforeLast)
        let headBase = last - finalDirection * headLength

        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        func quad(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) {
            let base = UInt32(positions.count)
            positions += [a, b, c, d].map { SIMD3($0.x, 0, $0.y) }
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }

        var segmentEnds = Array(points.dropFirst())
        segmentEnds[segmentEnds.count - 1] = headBase
        var from = start
        for (index, to) in segmentEnds.enumerated() {
            let direction = simd_normalize(to - from)
            let side = SIMD2(-direction.y, direction.x) * (shaftWidth / 2)
            // An inner segment runs on past the corner by half a width, covering the bend; the next one starts where
            // that cover ends, so no part of the arrow is drawn twice (overlaps flicker).
            let isInner = index < segmentEnds.count - 1
            let extended = isInner ? to + direction * (shaftWidth / 2) : to
            quad(from - side, from + side, extended + side, extended - side)
            if isInner {
                let next = simd_normalize(segmentEnds[index + 1] - to)
                from = to + next * (shaftWidth / 2)
            } else {
                from = to
            }
        }

        let side = SIMD2(-finalDirection.y, finalDirection.x) * (headWidth / 2)
        let base = UInt32(positions.count)
        positions += [headBase - side, headBase + side, last].map { SIMD3($0.x, 0, $0.y) }
        indices += [base, base + 1, base + 2]
        return mesh(named: "arrow", positions: positions, indices: indices)
    }

    /// A flat ring around the origin.
    static func ringMesh(inner: Float, outer: Float, segments: Int = 48) -> MeshResource? {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for index in 0..<segments {
            let angle = Float(index) / Float(segments) * 2 * .pi
            positions.append([cos(angle) * inner, 0, sin(angle) * inner])
            positions.append([cos(angle) * outer, 0, sin(angle) * outer])
        }
        for index in 0..<segments {
            let a = UInt32(index * 2), b = a + 1
            let c = UInt32(((index + 1) % segments) * 2), d = c + 1
            indices += [a, b, d, a, d, c]
        }
        return mesh(named: "ring", positions: positions, indices: indices)
    }

    /// Builds a mesh visible from above and below.
    private static func mesh(named name: String, positions: [SIMD3<Float>], indices: [UInt32]) -> MeshResource? {
        var twoSided = indices
        for triangle in stride(from: 0, to: indices.count, by: 3) {
            twoSided += [indices[triangle], indices[triangle + 2], indices[triangle + 1]]
        }
        var descriptor = MeshDescriptor(name: name)
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(Array(repeating: SIMD3<Float>(0, 1, 0), count: positions.count))
        descriptor.primitives = .triangles(twoSided)
        return try? MeshResource.generate(from: [descriptor])
    }
}
