import CoachCore
import RealityKit
import UIKit

/// A small walnut shelf in the back corner of the table with what the player has won: gold and silver cups for
/// tournaments and brass plaques for rating milestones, newest at the front.
extension BoardScene {
    static let shelfName = "TrophyShelf"
    private static let gold = UIColor(red: 0.93, green: 0.74, blue: 0.32, alpha: 1)
    private static let silver = UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
    private static let walnut = UIColor(red: 0.30, green: 0.18, blue: 0.10, alpha: 1)
    private static let brass = UIColor(red: 0.80, green: 0.64, blue: 0.36, alpha: 1)

    /// Shows the trophies on the shelf; with none, there is no shelf.
    func showTrophies(_ trophies: [Trophy]) {
        root.findEntity(named: Self.shelfName)?.removeFromParent()
        guard !trophies.isEmpty else { return }
        let shelf = Entity()
        shelf.name = Self.shelfName
        let shown = Array(trophies.sorted { $0.date > $1.date }.prefix(6))
        let width = Float(max(2, shown.count)) * 0.024 + 0.016
        let plank = ModelEntity(mesh: .generateBox(width: width, height: 0.008, depth: 0.05, cornerRadius: 0.002),
                                materials: [SimpleMaterial(color: Self.walnut, roughness: 0.55, isMetallic: false)])
        plank.position = [0, 0.004, 0]
        shelf.addChild(plank)
        for (index, trophy) in shown.enumerated() {
            let item = trophy.kind == .milestone ? Self.plaque(trophy) : Self.cup(trophy.kind == .tournamentWin ? Self.gold : Self.silver)
            item.position = [width / 2 - 0.02 - Float(index) * 0.024, 0.008, 0]
            shelf.addChild(item)
        }
        root.addChild(shelf)
        placeTrophyShelf()
    }

    /// Keeps the shelf just behind the board's far right corner as the board is resized.
    func placeTrophyShelf() {
        guard let shelf = root.findEntity(named: Self.shelfName) else { return }
        let half = BoardGeometry.boardWidth * standScale / 2
        shelf.position = [half + 0.02, 0, -half - 0.06]
    }

    private static func cup(_ color: UIColor) -> Entity {
        let metal = SimpleMaterial(color: color, roughness: 0.22, isMetallic: true)
        let cup = Entity()
        let base = ModelEntity(mesh: .generateBox(width: 0.018, height: 0.005, depth: 0.018, cornerRadius: 0.001), materials: [metal])
        base.position = [0, 0.0025, 0]
        let stem = ModelEntity(mesh: .generateCylinder(height: 0.012, radius: 0.0025), materials: [metal])
        stem.position = [0, 0.011, 0]
        let bowl = ModelEntity(mesh: .generateCylinder(height: 0.014, radius: 0.009), materials: [metal])
        bowl.position = [0, 0.024, 0]
        let rim = ModelEntity(mesh: .generateSphere(radius: 0.0095), materials: [metal])
        rim.position = [0, 0.018, 0]
        rim.scale = [1, 0.55, 1]
        cup.addChild(base)
        cup.addChild(stem)
        cup.addChild(rim)
        cup.addChild(bowl)
        return cup
    }

    private static func plaque(_ trophy: Trophy) -> Entity {
        let plaque = Entity()
        let board = ModelEntity(mesh: .generateBox(width: 0.02, height: 0.026, depth: 0.004, cornerRadius: 0.001),
                                materials: [SimpleMaterial(color: walnut.withAlphaComponent(1), roughness: 0.5, isMetallic: false)])
        board.position = [0, 0.013, 0]
        let plate = ModelEntity(mesh: .generateBox(width: 0.015, height: 0.009, depth: 0.001),
                                materials: [SimpleMaterial(color: brass, roughness: 0.3, isMetallic: true)])
        plate.position = [0, 0.016, 0.0025]
        plaque.addChild(board)
        plaque.addChild(plate)
        // The rating, small, on the brass plate.
        let rating = trophy.title.split(separator: " ").first.map(String.init) ?? ""
        let text = MeshResource.generateText(rating, extrusionDepth: 0.0002, font: .systemFont(ofSize: 0.005, weight: .bold),
                                             containerFrame: .zero, alignment: .center, lineBreakMode: .byClipping)
        let label = ModelEntity(mesh: text, materials: [UnlitMaterial(color: walnut)])
        let bounds = label.visualBounds(relativeTo: nil)
        label.position = [-bounds.center.x, 0.0135, 0.0032]
        plaque.addChild(label)
        // Leaning back a little, like a plaque on a stand.
        plaque.orientation = simd_quatf(angle: -0.2, axis: [1, 0, 0])
        return plaque
    }
}
