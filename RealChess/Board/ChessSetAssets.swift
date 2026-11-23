import CoachCore
import Foundation
import RealityKit

/// The look of the board and pieces: Poly Haven's marble set, or Numbian's wooden set with its inlaid board.
enum ChessSetStyle: String, CaseIterable, Identifiable {
    case marble
    case wood

    var id: String { rawValue }

    var title: String {
        switch self {
        case .marble: "Marble"
        case .wood: "Wood"
        }
    }
}

/// Loads the chess set and builds piece entities with physically based materials.
@MainActor
final class ChessSetAssets {
    enum AssetError: LocalizedError {
        case missing(String)

        var errorDescription: String? {
            switch self {
            case .missing(let name): "The chess set is missing \(name)."
            }
        }
    }

    let board: Entity
    let style: ChessSetStyle
    private let templates: [PlacedPiece: Entity]

    private init(board: Entity, style: ChessSetStyle, templates: [PlacedPiece: Entity]) {
        self.board = board
        self.style = style
        self.templates = templates
    }

    static func load(style: ChessSetStyle) async throws -> ChessSetAssets {
        BoardGeometry.use(style)
        let root = try await Entity(named: style == .wood ? "WoodSet" : "ChessSet", in: .main)
        let boardMaterial = try await material(named: "board", style: style)
        let whiteMaterial = try await material(named: "pieces_white", style: style)
        let blackMaterial = try await material(named: "pieces_black", style: style)

        guard let board = root.findEntity(named: "board") else { throw AssetError.missing("board") }
        board.removeFromParent(preservingWorldTransform: true)
        apply(boardMaterial, to: board)
        board.components.set(GroundingShadowComponent(castsShadow: true, receivesShadow: true))

        var templates: [PlacedPiece: Entity] = [:]
        for side in Side.allCases {
            for kind in PieceKind.allCases {
                let name = "\(side.rawValue)_\(kind.rawValue)"
                guard let entity = root.findEntity(named: name) else { throw AssetError.missing(name) }
                entity.removeFromParent(preservingWorldTransform: true)
                apply(side == .white ? whiteMaterial : blackMaterial, to: entity)
                templates[PlacedPiece(kind, side)] = entity
            }
        }
        return ChessSetAssets(board: board, style: style, templates: templates)
    }

    /// A new piece entity whose origin is the center of its base. Only `interactive` pieces can be looked at and
    /// picked up.
    func makePiece(_ piece: PlacedPiece, interactive: Bool) -> Entity {
        guard let template = templates[piece] else { return Entity() }
        let entity = template.clone(recursive: true)
        entity.components.set(GroundingShadowComponent(castsShadow: true))
        entity.components.set(PieceComponent(piece: piece))
        Self.setInteractive(entity, interactive)
        return entity
    }

    /// Turns gaze and pinch on or off for a piece. The collider covers only the lower part of the piece and a
    /// little less than its width, so a tall piece in front doesn't hide a shorter one behind it.
    static func setInteractive(_ entity: Entity, _ interactive: Bool) {
        guard interactive else {
            entity.components.remove(InputTargetComponent.self)
            entity.components.remove(HoverEffectComponent.self)
            entity.components.remove(CollisionComponent.self)
            return
        }
        guard !entity.components.has(InputTargetComponent.self) else { return }
        let bounds = entity.visualBounds(relativeTo: entity)
        let height = min(bounds.extents.y, max(0.035, bounds.extents.y * 0.55))
        let size = SIMD3(bounds.extents.x * 0.85, height, bounds.extents.z * 0.85)
        let center = SIMD3(bounds.center.x, bounds.min.y + height / 2, bounds.center.z)
        entity.components.set(CollisionComponent(shapes: [ShapeResource.generateBox(size: size).offsetBy(translation: center)]))
        entity.components.set(InputTargetComponent())
        entity.components.set(HoverEffectComponent())
    }

    private static func material(named prefix: String, style: ChessSetStyle) async throws -> PhysicallyBasedMaterial {
        style == .wood ? try await woodMaterial(named: prefix) : try await marbleMaterial(named: prefix)
    }

    private static func marbleMaterial(named prefix: String) async throws -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor.texture = .init(try await texture("\(prefix)_basecolor", extension: "jpg", semantic: .color))
        material.normal = .init(texture: .init(try await texture("\(prefix)_normal", extension: "jpg", semantic: .normal)))
        material.roughness = .init(scale: 1, texture: .init(try await texture("\(prefix)_roughness", extension: "png", semantic: .raw)))
        material.metallic = .init(scale: 1, texture: .init(try await texture("\(prefix)_metallic", extension: "png", semantic: .raw)))
        material.ambientOcclusion = .init(texture: .init(try await texture("\(prefix)_ao", extension: "png", semantic: .raw)))
        if prefix.hasPrefix("pieces") {
            material.clearcoat = .init(floatLiteral: prefix == "pieces_black" ? 0.8 : 0.5)
            material.clearcoatRoughness = .init(floatLiteral: 0.12)
        }
        return material
    }

    /// Semi-gloss varnished wood: a soft sheen, well short of the source model's mirror finish.
    private static func woodMaterial(named prefix: String) async throws -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor.texture = .init(try await texture("woodset_\(prefix)_basecolor", extension: "jpg", semantic: .color))
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: 0.45)
        if prefix == "board" {
            material.normal = .init(texture: .init(try await texture("woodset_board_normal", extension: "jpg", semantic: .normal)))
            material.roughness = .init(scale: 1, texture: .init(try await texture("woodset_board_roughness", extension: "png", semantic: .raw)))
            material.ambientOcclusion = .init(texture: .init(try await texture("woodset_board_ao", extension: "png", semantic: .raw)))
        } else {
            material.roughness = .init(floatLiteral: 0.42)
            material.clearcoat = .init(floatLiteral: 0.3)
            material.clearcoatRoughness = .init(floatLiteral: 0.22)
        }
        return material
    }

    private static func texture(_ name: String, extension fileExtension: String, semantic: TextureResource.Semantic) async throws -> TextureResource {
        guard let url = Bundle.main.url(forResource: name, withExtension: fileExtension) else {
            throw AssetError.missing("\(name).\(fileExtension)")
        }
        return try await TextureResource(contentsOf: url, withName: name, options: .init(semantic: semantic))
    }

    private static func apply(_ material: PhysicallyBasedMaterial, to entity: Entity) {
        if var model = entity.components[ModelComponent.self] {
            model.materials = Array(repeating: material, count: max(1, model.materials.count))
            entity.components.set(model)
        }
        for child in entity.children {
            apply(material, to: child)
        }
    }
}
