import CoachCore
import Foundation
import RealityKit
import UIKit

/// The look of the board and pieces: Poly Haven's marble set, Numbian's wooden set with its inlaid board, and two
/// sets won in the study: ebony (the wooden set, darkened) and gilded (the marble set with gold pieces).
enum ChessSetStyle: String, CaseIterable, Identifiable {
    case marble
    case wood
    case ebony
    case gilded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .marble: "Marble"
        case .wood: "Wood"
        case .ebony: "Ebony"
        case .gilded: "Gilded"
        }
    }

    /// The model and measurements the set is built from.
    var model: ChessSetStyle {
        switch self {
        case .ebony: .wood
        case .gilded: .marble
        default: self
        }
    }

    /// How the set is won, for the sets that have to be.
    var requirement: String? {
        switch self {
        case .ebony: "Win a weekly tournament"
        case .gilded: "Reach a rating milestone on chess.com"
        default: nil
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
        BoardGeometry.use(style.model)
        let root = try await Entity(named: style.model == .wood ? "WoodSet" : "ChessSet", in: .main)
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
        #if !os(visionOS)
        ContactShadow.add(to: entity)
        #endif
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
        #if os(visionOS)
        let bounds = entity.visualBounds(relativeTo: entity)
        #else
        // The contact shadow is wider than the piece, so it's left out of the piece's size.
        let shadow = entity.findEntity(named: ContactShadow.name)
        let shadowParent = shadow?.parent
        shadow?.removeFromParent()
        let bounds = entity.visualBounds(relativeTo: entity)
        if let shadow, let shadowParent { shadowParent.addChild(shadow) }
        #endif
        let height = min(bounds.extents.y, max(0.035, bounds.extents.y * 0.55))
        let size = SIMD3(bounds.extents.x * 0.85, height, bounds.extents.z * 0.85)
        let center = SIMD3(bounds.center.x, bounds.min.y + height / 2, bounds.center.z)
        entity.components.set(CollisionComponent(shapes: [ShapeResource.generateBox(size: size).offsetBy(translation: center)]))
        entity.components.set(InputTargetComponent())
        entity.components.set(HoverEffectComponent())
    }

    private static func material(named prefix: String, style: ChessSetStyle) async throws -> PhysicallyBasedMaterial {
        var material = style.model == .wood ? try await woodMaterial(named: prefix) : try await marbleMaterial(named: prefix)
        // The won sets are the same models with their own finish.
        switch (style, prefix) {
        case (.ebony, "board"):
            material.baseColor.tint = UIColor(white: 0.6, alpha: 1)
        case (.ebony, "pieces_white"):
            material.baseColor.tint = UIColor(red: 1.0, green: 0.92, blue: 0.78, alpha: 1)
        case (.ebony, "pieces_black"):
            material.baseColor.tint = UIColor(red: 0.22, green: 0.17, blue: 0.15, alpha: 1)
        case (.gilded, "pieces_white"):
            material.baseColor.tint = UIColor(red: 1.0, green: 0.80, blue: 0.42, alpha: 1)
            material.metallic = .init(floatLiteral: 0.9)
            material.roughness = .init(floatLiteral: 0.28)
        case (.gilded, "pieces_black"):
            material.baseColor.tint = UIColor(red: 0.32, green: 0.30, blue: 0.36, alpha: 1)
        default:
            break
        }
        return material
    }

    private static func marbleMaterial(named prefix: String) async throws -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor.texture = .init(try await texture("\(prefix)_basecolor", extension: "jpg", semantic: .color))
        #if !os(visionOS)
        // On a phone the dark pieces are charcoal rather than near black: the light marble, darkened, keeps its
        // veining and leaves enough brightness for the pieces' shape to show.
        if prefix == "pieces_black" {
            material.baseColor.texture = .init(try await texture("pieces_white_basecolor", extension: "jpg", semantic: .color))
            material.baseColor.tint = phoneBlackTint
        }
        #endif
        material.normal = .init(texture: .init(try await texture("\(prefix)_normal", extension: "jpg", semantic: .normal)))
        material.roughness = .init(scale: 1, texture: .init(try await texture("\(prefix)_roughness", extension: "png", semantic: .raw)))
        material.metallic = .init(scale: 1, texture: .init(try await texture("\(prefix)_metallic", extension: "png", semantic: .raw)))
        material.ambientOcclusion = .init(texture: .init(try await texture("\(prefix)_ao", extension: "png", semantic: .raw)))
        if prefix.hasPrefix("pieces") {
            material.clearcoat = .init(floatLiteral: prefix == "pieces_black" ? 0.8 : 0.5)
            material.clearcoatRoughness = .init(floatLiteral: 0.12)
        }
        #if !os(visionOS)
        matte(&material, prefix: prefix)
        #endif
        return material
    }

    #if !os(visionOS)
    /// The charcoal of the dark pieces on a phone.
    static let phoneBlackTint = UIColor(red: 0.30, green: 0.28, blue: 0.27, alpha: 1)

    /// A softer finish for a phone screen, where small glints read as noise: rougher surfaces, little clear coat and
    /// weaker specular highlights.
    private static func matte(_ material: inout PhysicallyBasedMaterial, prefix: String) {
        material.specular = .init(floatLiteral: 0.3)
        if prefix == "pieces_black" {
            // Dark pieces keep a soft sheen: their highlights are what outline them against the dark squares.
            material.roughness.scale = 1.15
            material.clearcoat = .init(floatLiteral: 0.45)
            material.clearcoatRoughness = .init(floatLiteral: 0.25)
        } else if prefix.hasPrefix("pieces") {
            material.roughness.scale = 1.7
            material.clearcoat = .init(floatLiteral: 0.08)
            material.clearcoatRoughness = .init(floatLiteral: 0.45)
            // Light pieces lean ivory so they stand apart from the cool white squares under them.
            if prefix == "pieces_white", material.baseColor.tint == .white {
                material.baseColor.tint = UIColor(red: 1.0, green: 0.95, blue: 0.86, alpha: 1)
            }
        } else {
            // The board is the largest surface, so its reflections of the lights are the most distracting.
            material.roughness.scale = 2.2
            material.specular = .init(floatLiteral: 0.12)
        }
    }
    #endif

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
        #if !os(visionOS)
        matte(&material, prefix: prefix)
        #endif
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

#if !os(visionOS)
/// A soft dark patch under each piece on a phone, where the piece meets the board. The phone's soft light washes out
/// the cast shadows, and without this the pieces look as if they float.
@MainActor
enum ContactShadow {
    static let name = "ContactShadow"
    private static var material: UnlitMaterial?

    /// `piece` must not have a parent yet: its own transform is then the board's frame, which is where the patch
    /// is laid out, flat and level whatever axes the model was made with.
    static func add(to piece: Entity) {
        guard piece.parent == nil, piece.findEntity(named: name) == nil, let material = shadowMaterial() else { return }
        let bounds = piece.visualBounds(relativeTo: nil)
        let size = max(bounds.extents.x, bounds.extents.z) * 1.55
        let patch = ModelEntity(mesh: .generatePlane(width: size, depth: size), materials: [material])
        patch.name = name
        piece.addChild(patch)
        // Just above the board, centered under the base, lying flat.
        patch.setOrientation(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), relativeTo: nil)
        patch.setScale([1, 1, 1], relativeTo: nil)
        patch.setPosition([bounds.center.x, bounds.min.y + 0.0006, bounds.center.z], relativeTo: nil)
    }

    /// A radial falloff from about 55% black in the middle to clear at the edge.
    private static func shadowMaterial() -> UnlitMaterial? {
        if let material { return material }
        let size = 128
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Double(x) + 0.5) / Double(size) * 2 - 1
                let dy = (Double(y) + 0.5) / Double(size) * 2 - 1
                let r = min(1, (dx * dx + dy * dy).squareRoot())
                let fall = max(0, 1 - r)
                let alpha = 0.55 * fall * fall * (3 - 2 * fall)
                pixels[(y * size + x) * 4 + 3] = UInt8(alpha * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let texture = try? TextureResource(image: image, options: .init(semantic: .color)) else { return nil }
        var unlit = UnlitMaterial()
        unlit.color = .init(tint: .white, texture: .init(texture))
        unlit.blending = .transparent(opacity: .init(floatLiteral: 1))
        material = unlit
        return unlit
    }
}
#endif
