import CoachCore
import RealityKit

/// Measurements of the chess set on the board, in meters, in board space: Y up, White on +Z, files a to h along +X,
/// origin at the center of the board's underside. Both sets share the square size; the board's height and width
/// depend on the set.
enum BoardGeometry {
    static let squareSize: Float = 0.057888
    nonisolated(unsafe) static var boardTop: Float = 0.017350
    nonisolated(unsafe) static var boardWidth: Float = 0.553238

    /// Switches to the measurements of `style`, from tools/blender/process_*_set.py.
    static func use(_ style: ChessSetStyle) {
        switch style.model {
        case .marble, .ebony, .gilded:
            boardTop = 0.017350
            boardWidth = 0.553238
        case .wood:
            boardTop = 0.034352
            boardWidth = 0.513818
        }
    }
    /// Height pieces travel at when the opponent moves them.
    static let carryHeight: Float = 0.045

    /// Center of a square on the board surface.
    static func position(of square: Int) -> SIMD3<Float> {
        let file = Float(Squares.file(square))
        let rank = Float(Squares.rank(square))
        return [(file - 3.5) * squareSize, boardTop, (3.5 - rank) * squareSize]
    }

    /// The square under a point, or nil when the point is off the board.
    static func square(at point: SIMD3<Float>) -> Int? {
        let file = Int((point.x / squareSize + 3.5).rounded())
        let rank = Int((3.5 - point.z / squareSize).rounded())
        return Squares.make(file: file, rank: rank)
    }
}

/// Marks an entity as a chess piece.
struct PieceComponent: Component {
    var piece: PlacedPiece
}
