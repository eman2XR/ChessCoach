import CoachCore
import RealityKit
import UIKit

/// The board, its pieces, captured pieces, coordinates, highlights, labels and arrows.
@MainActor
final class BoardScene {
    /// Positioned at the bottom of the volume.
    let root = Entity()
    /// Board space; turned half a circle when the player has Black.
    let boardRoot = Entity()
    /// Holds the board at the chosen size and tilt; the coach panel stays upright outside it.
    let stand = Entity()
    private(set) var standScale: Float = 1
    private var standTilt: Float = 0

    static let labelColor = UIColor(white: 0.93, alpha: 1)
    static let originLabelColor = UIColor(red: 1.00, green: 0.80, blue: 0.35, alpha: 1)
    static let lastMoveColor = UIColor(red: 0.96, green: 0.86, blue: 0.36, alpha: 1)
    static let hoverColor = UIColor(red: 0.55, green: 0.80, blue: 1.00, alpha: 1)
    static let illegalHoverColor = UIColor(white: 0.45, alpha: 1)

    private var assets: ChessSetAssets?
    var pieces: [Int: Entity] = [:]
    private var captured: [Side: [Entity]] = [.white: [], .black: []]
    private var markers: [Entity] = []
    private var speechRing: Entity?

    /// Independent of guidance so a spoken square never removes a demonstration arrow.
    func pointDuringSpeech(at square: Int?) {
        speechRing?.removeFromParent()
        speechRing = nil
        guard let square else { return }
        let ring = makeRing(on: square, color: .systemCyan)
        ring.position.y += 0.001
        boardRoot.addChild(ring)
        speechRing = ring
    }

    private var guidance: [Entity] = []
    private var coordinateLabels: [Entity] = []
    private var squareLabels: [Entity] = []
    private var lastMoveMarks: [Entity] = []
    private var hoverLabel: Entity?
    private var hoverMark: Entity?
    private var hoverSquare: Int?
    /// What the last reconcile had to fix, for the log.
    private(set) var lastCorrections: [String] = []
    private var panel: Entity?
    private var evaluationBar: (root: Entity, player: ModelEntity, opponent: ModelEntity)?
    private var evaluationLabel: Entity?
    private var checkMark: Entity?
    private var viewerSide: Side = .white

    let sounds = BoardSounds()

    init() {
        root.name = "BoardSceneRoot"
        boardRoot.name = "BoardRoot"
        root.addChild(stand)
        stand.addChild(boardRoot)
        addLights()
    }

    var hasAssets: Bool { assets != nil }

    func loadAssetsIfNeeded(style: ChessSetStyle) async throws {
        guard assets == nil else { return }
        await sounds.load(for: style)
        let loaded = try await ChessSetAssets.load(style: style)
        assets = loaded
        boardRoot.addChild(loaded.board)
    }

    /// Swaps the board and pieces for another set, keeping the position.
    func changeStyle(to style: ChessSetStyle, placement: [Int: PlacedPiece]) async throws {
        guard let current = assets, current.style != style else { return }
        let loaded = try await ChessSetAssets.load(style: style)
        await sounds.load(for: style)
        current.board.removeFromParent()
        assets = loaded
        boardRoot.addChild(loaded.board)
        reset(to: placement)
    }

    func orient(for side: Side) {
        viewerSide = side
        boardRoot.orientation = simd_quatf(angle: side == .white ? 0 : .pi, axis: [0, 1, 0])
        for entity in pieces.values {
            ChessSetAssets.setInteractive(entity, isPlayerPiece(entity))
        }
    }

    /// The player sits on the side the board is turned toward, and only their pieces respond to gaze.
    private func isPlayerPiece(_ entity: Entity) -> Bool {
        entity.components[PieceComponent.self]?.piece.side == viewerSide
    }

    private func makePiece(_ piece: PlacedPiece, with assets: ChessSetAssets) -> Entity {
        assets.makePiece(piece, interactive: piece.side == viewerSide)
    }

    /// Stands the coach panel behind the far edge of the board, above the back rank, leaning back toward the player.
    func attachPanel(_ newPanel: Entity) {
        panel?.removeFromParent()
        newPanel.orientation = simd_quatf(angle: -0.26, axis: [1, 0, 0])
        root.addChild(newPanel)
        panel = newPanel
        placePanel()
    }

    /// Scales the board and tilts it toward the player around its near edge, which stays where it is.
    func setStand(scale: Float, tilt: Float) {
        standScale = scale
        standTilt = tilt
        let edge = BoardGeometry.boardWidth * scale / 2
        let pivot = Transform(translation: [0, 0, edge]).matrix
        let back = Transform(translation: [0, 0, -edge]).matrix
        let turn = Transform(rotation: simd_quatf(angle: tilt, axis: [1, 0, 0])).matrix
        let size = Transform(scale: [scale, scale, scale]).matrix
        stand.transform = Transform(matrix: pivot * turn * back * size)
        placePanel()
        placeTrophyShelf()
    }

    /// Stands the panel behind the board's far edge, raised as far as the tilt lifts that edge.
    private func placePanel() {
        let width = BoardGeometry.boardWidth * standScale
        let farEdge = width / 2 - width * cos(standTilt)
        panel?.position = [0, 0.32 + width * sin(standTilt), farEdge - 0.17]
    }

    // MARK: Pieces

    // A reset during an animation supersedes the pending promotion, castle and reconciliation.
    private var placementGeneration: UInt = 0

    /// Rebuilds every piece without animation, including the captured pieces beside the board.
    func reset(to placement: [Int: PlacedPiece]) {
        pointDuringSpeech(at: nil)
        placementGeneration &+= 1
        showCheck(on: nil)
        clearGuidance()
        clearMarkers()
        clearSquareNames()
        for entity in pieces.values { entity.removeFromParent() }
        for entity in captured.values.flatMap({ $0 }) { entity.removeFromParent() }
        pieces = [:]
        captured = [.white: [], .black: []]
        guard let assets else { return }
        for (square, piece) in placement {
            let entity = makePiece(piece, with: assets)
            entity.position = BoardGeometry.position(of: square)
            boardRoot.addChild(entity)
            pieces[square] = entity
        }
        for (piece, count) in missingPieces(from: placement) {
            for _ in 0..<count {
                let entity = assets.makePiece(piece, interactive: false)
                let capturer = piece.side.opponent
                entity.position = capturedSlot(for: capturer, index: captured[capturer, default: []].count)
                boardRoot.addChild(entity)
                captured[capturer, default: []].append(entity)
            }
        }
    }

    /// Animates a move. With `settling` the moving piece is already near its square, because the player carried it there.
    /// Returns the number of corrections needed afterwards to make the board match the game.
    @discardableResult
    func apply(_ move: AppliedMove, settling: Bool, placement: [Int: PlacedPiece]) async -> Int {
        let generation = placementGeneration
        clearMarkers()
        if let capturedSquare = move.capturedSquare, let victim = pieces.removeValue(forKey: capturedSquare) {
            let slot = capturedSlot(for: move.side, index: captured[move.side, default: []].count)
            captured[move.side, default: []].append(victim)
            ChessSetAssets.setInteractive(victim, false)
            var transform = victim.transform
            transform.translation = slot
            victim.move(to: transform, relativeTo: boardRoot, duration: settling ? 0.3 : 0.5, timingFunction: .easeInOut)
        }
        if let mover = pieces.removeValue(forKey: move.from) {
            pieces[move.to] = mover
            await animate(mover, to: move.to, carry: !settling)
            guard generation == placementGeneration else { return 0 }
            playSound(move.capturedSquare == nil ? .move : .capture, on: move.to)
            if let promotion = move.promotion, let assets {
                mover.removeFromParent()
                let promoted = makePiece(PlacedPiece(promotion, move.side), with: assets)
                promoted.position = BoardGeometry.position(of: move.to)
                boardRoot.addChild(promoted)
                pieces[move.to] = promoted
            }
        }
        if let rook = move.rookMove, let rookEntity = pieces.removeValue(forKey: rook.from) {
            pieces[rook.to] = rookEntity
            await animate(rookEntity, to: rook.to, carry: true)
            guard generation == placementGeneration else { return 0 }
            playSound(.move, on: rook.to)
        }
        return reconcile(with: placement)
    }

    // MARK: Check

    /// The square of a king in check tinted red, pulsing gently; nil removes it.
    func showCheck(on kingSquare: Int?) {
        checkMark?.removeFromParent()
        checkMark = nil
        guard let kingSquare else { return }
        var material = UnlitMaterial(color: Self.color(for: .danger))
        material.blending = .transparent(opacity: .init(floatLiteral: 0.7))
        let size = BoardGeometry.squareSize * 0.98
        let glow = ModelEntity(mesh: .generateBox(width: size, height: 0.0014, depth: size, cornerRadius: 0.003), materials: [material])
        glow.position = BoardGeometry.position(of: kingSquare) + [0, 0.0009, 0]
        var bigger = glow.transform
        bigger.scale = [0.82, 1, 0.82]
        if let pulse = try? AnimationResource.generate(with: FromToByAnimation<Transform>(
            from: glow.transform, to: bigger, duration: 0.7, timing: .easeInOut, bindTarget: .transform,
            repeatMode: .autoReverse
        )) {
            glow.playAnimation(pulse.repeat())
        }
        boardRoot.addChild(glow)
        checkMark = glow
    }

    // MARK: Evaluation bar

    /// A bar along the player's left edge of the board, like chess.com's: the player's color fills it from the near
    /// end in proportion to their winning chances. Nil hides it.
    func showEvaluation(playerChance: Double?, label: String, playerSide: Side) {
        guard let playerChance else {
            evaluationBar?.root.isEnabled = false
            evaluationLabel?.removeFromParent()
            evaluationLabel = nil
            return
        }
        let length = BoardGeometry.squareSize * 8
        let bar = evaluationBar ?? makeEvaluationBar(length: length)
        evaluationBar = bar
        bar.root.isEnabled = true
        // Beside the board's left edge, which depends on the set.
        bar.root.position = [-(BoardGeometry.boardWidth / 2 + 0.016), 0.005, 0]
        let light = UIColor(white: 0.92, alpha: 1)
        let dark = UIColor(white: 0.12, alpha: 1)
        bar.player.model?.materials = [SimpleMaterial(color: playerSide == .white ? light : dark, roughness: 0.5, isMetallic: false)]
        bar.opponent.model?.materials = [SimpleMaterial(color: playerSide == .white ? dark : light, roughness: 0.5, isMetallic: false)]

        let share = Float(min(0.97, max(0.03, playerChance / 100)))
        var near = bar.player.transform
        near.scale = [1, 1, share]
        near.translation = [0, 0, length / 2 - share * length / 2]
        bar.player.move(to: near, relativeTo: bar.root, duration: 0.6, timingFunction: .easeInOut)
        var far = bar.opponent.transform
        far.scale = [1, 1, 1 - share]
        far.translation = [0, 0, -length / 2 + (1 - share) * length / 2]
        bar.opponent.move(to: far, relativeTo: bar.root, duration: 0.6, timingFunction: .easeInOut)

        evaluationLabel?.removeFromParent()
        let text = textEntity(label, size: 0.014, color: Self.labelColor)
        let holder = Entity()
        holder.addChild(text)
        holder.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        holder.position = bar.root.position + [0, 0.006, length / 2 + 0.02]
        stand.addChild(holder)
        evaluationLabel = holder
    }

    private func makeEvaluationBar(length: Float) -> (root: Entity, player: ModelEntity, opponent: ModelEntity) {
        let holder = Entity()
        holder.name = "EvaluationBar"
        holder.position = [-(BoardGeometry.boardWidth / 2 + 0.016), 0.005, 0]
        let mesh = MeshResource.generateBox(width: 0.016, height: 0.008, depth: length, cornerRadius: 0.002)
        let player = ModelEntity(mesh: mesh, materials: [SimpleMaterial(color: .white, isMetallic: false)])
        let opponent = ModelEntity(mesh: mesh, materials: [SimpleMaterial(color: .black, isMetallic: false)])
        holder.addChild(player)
        holder.addChild(opponent)
        // On the stand, so it scales and tilts with the board without turning when the player has black.
        stand.addChild(holder)
        return (holder, player, opponent)
    }

    // MARK: Showing a better move

    /// Shows the position `before`, draws `move` and plays it, then puts the board back. Green shows a better
    /// move; red shows the move the player made in one of their games.
    func previewMove(_ move: AppliedMove, before: [Int: PlacedPiece], restore current: [Int: PlacedPiece], lastMove: AppliedMove?,
                     role: HighlightRole = .idea) async {
        clearGuidance()
        reset(to: before)
        showLastMove(nil)
        let arrow = makeArrow(from: move.from, to: move.to, color: Self.color(for: role), opacity: 0.6)
        boardRoot.addChild(arrow)
        guidance.append(arrow)
        try? await Task.sleep(for: .seconds(1.2))
        await apply(move, settling: false, placement: GameSession.placement(of: move.fenAfter))
        try? await Task.sleep(for: .seconds(1.8))
        clearGuidance()
        reset(to: current)
        showLastMove(lastMove)
    }

    /// Plays `moves` from `before` one at a time, each first shown as an arrow in its role's color, then puts
    /// `current` back. Stops at once, leaving the board alone, when `isCurrent` turns false because the board moved on.
    func previewLine(_ moves: [AppliedMove], before: [Int: PlacedPiece], restore current: [Int: PlacedPiece], lastMove: AppliedMove?,
                     roles: [HighlightRole], finalArrow: GuidanceArrow? = nil, isCurrent: @MainActor () -> Bool) async {
        guard isCurrent() else { return }
        clearGuidance()
        reset(to: before)
        showLastMove(nil)
        // Slow enough to follow by eye while the coach talks: each arrow is held before its piece moves, and the
        // board rests after each move.
        try? await Task.sleep(for: .seconds(1.0))
        for (index, move) in moves.enumerated() {
            guard isCurrent() else { return }
            clearGuidance()
            let arrow = makeArrow(from: move.from, to: move.to, color: Self.color(for: roles.indices.contains(index) ? roles[index] : .idea), opacity: 0.7)
            boardRoot.addChild(arrow)
            guidance.append(arrow)
            try? await Task.sleep(for: .seconds(1.8))
            guard isCurrent() else { return }
            await apply(move, settling: false, placement: GameSession.placement(of: move.fenAfter))
            try? await Task.sleep(for: .seconds(1.4))
        }
        // A threat is pointed at, not played: it only happens if the other side allows it.
        if let finalArrow, isCurrent() {
            clearGuidance()
            let arrow = makeArrow(from: finalArrow.from, to: finalArrow.to, color: Self.color(for: finalArrow.role), opacity: 0.7)
            boardRoot.addChild(arrow)
            guidance.append(arrow)
            try? await Task.sleep(for: .seconds(2.2))
        }
        try? await Task.sleep(for: .seconds(1.8))
        guard isCurrent() else { return }
        clearGuidance()
        reset(to: current)
        showLastMove(lastMove)
    }

    /// Plays a sound from a square on the board surface.
    func playSound(_ effect: BoardSounds.Effect, on square: Int) {
        sounds.play(effect, at: BoardGeometry.position(of: square), in: boardRoot)
    }

    /// Plays a sound from above the middle of the board.
    func playSound(_ effect: BoardSounds.Effect) {
        sounds.play(effect, at: [0, 0.15, 0], in: root)
    }

    /// A key light from above the player's left shoulder with shadows, and a softer cool fill from the far right,
    /// so dark pieces keep their shape against a dark board.
    private func addLights() {
        let key = Entity()
        key.name = "KeyLight"
        // A phone adds soft environment light, so its direct lights are gentler (see PhoneLighting).
        #if os(visionOS)
        let keyIntensity: Float = 2800
        let fillIntensity: Float = 1300
        #else
        let keyIntensity: Float = 2400
        let fillIntensity: Float = 350
        #endif
        key.components.set(DirectionalLightComponent(color: .white, intensity: keyIntensity))
        key.components.set(DirectionalLightComponent.Shadow(maximumDistance: 1.5, depthBias: 1.0))
        key.look(at: [0, 0, 0], from: [-0.45, 0.9, 0.7], relativeTo: root)
        root.addChild(key)

        let fill = Entity()
        fill.name = "FillLight"
        fill.components.set(DirectionalLightComponent(color: UIColor(red: 0.88, green: 0.92, blue: 1.0, alpha: 1), intensity: fillIntensity))
        fill.look(at: [0, 0, 0], from: [0.7, 0.45, -0.5], relativeTo: root)
        root.addChild(fill)

        #if !os(visionOS)
        // On a phone a low light from the far side of the board draws a bright edge around each piece, so dark
        // pieces stand out from dark squares.
        let rim = Entity()
        rim.name = "RimLight"
        rim.components.set(DirectionalLightComponent(color: UIColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 1), intensity: 1500))
        rim.look(at: [0, 0, 0], from: [0.15, 0.3, -1], relativeTo: root)
        root.addChild(rim)
        #endif
    }

    /// Shows the position before `move` with its two squares tinted, pauses, and plays the move again.
    func replay(_ move: AppliedMove, before: [Int: PlacedPiece], after: [Int: PlacedPiece]) async {
        reset(to: before)
        showLastMove(move)
        try? await Task.sleep(for: .seconds(1))
        await apply(move, settling: false, placement: after)
    }

    /// Moves a piece to a square: lifted and carried for the opponent, a short settle for the player.
    func animate(_ entity: Entity, to square: Int, carry: Bool) async {
        let target = BoardGeometry.position(of: square)
        if carry {
            var lifted = entity.transform
            lifted.translation.y = BoardGeometry.boardTop + BoardGeometry.carryHeight
            await move(entity, to: lifted, duration: 0.2, timing: .easeOut)
            var over = lifted
            over.translation.x = target.x
            over.translation.z = target.z
            await move(entity, to: over, duration: 0.4, timing: .easeInOut)
        }
        var placed = entity.transform
        placed.translation = target
        await move(entity, to: placed, duration: carry ? 0.18 : 0.12, timing: .easeIn)
    }

    func pieceEntity(for entity: Entity) -> Entity? {
        var current: Entity? = entity
        while let candidate = current {
            if candidate.components.has(PieceComponent.self) { return candidate }
            current = candidate.parent
        }
        return nil
    }

    func square(of entity: Entity) -> Int? {
        pieces.first { $0.value === entity }?.key
    }

    func entity(at square: Int) -> Entity? {
        pieces[square]
    }

    /// Makes the board match the game: the right piece on every square, standing on its square.
    /// Returns how many corrections were needed; above zero means the board had drifted from the game.
    @discardableResult
    func reconcile(with placement: [Int: PlacedPiece]) -> Int {
        var corrections = 0
        lastCorrections = []
        for (square, entity) in pieces where entity.components[PieceComponent.self]?.piece != placement[square] {
            entity.removeFromParent()
            pieces[square] = nil
            corrections += 1
            lastCorrections.append("wrong piece on \(Squares.name(square))")
        }
        if let assets {
            for (square, piece) in placement where pieces[square] == nil {
                let entity = makePiece(piece, with: assets)
                entity.position = BoardGeometry.position(of: square)
                boardRoot.addChild(entity)
                pieces[square] = entity
                corrections += 1
                lastCorrections.append("missing piece on \(Squares.name(square))")
            }
        }
        for (square, entity) in pieces {
            let target = BoardGeometry.position(of: square)
            if simd_distance(entity.position, target) > 0.003 {
                let kind = entity.components[PieceComponent.self].map { "\($0.piece.side.rawValue) \($0.piece.kind.rawValue)" } ?? "?"
                lastCorrections.append(String(format: "%@ on %@ off by %.1f mm (y %.1f mm)", kind, Squares.name(square),
                                              simd_distance(entity.position, target) * 1000, (entity.position.y - target.y) * 1000))
                entity.position = target
                corrections += 1
            }
        }
        return corrections
    }

    // MARK: Notation

    /// Files and ranks along the near and left edges, readable from the player's seat.
    func showCoordinates(_ visible: Bool) {
        coordinateLabels.forEach { $0.removeFromParent() }
        coordinateLabels = []
        // The wooden board has its letters and numbers inlaid in the frame.
        guard visible, assets?.style.model != .wood else { return }
        let edge = BoardGeometry.squareSize * 4 + 0.033
        let near: Float = viewerSide == .white ? edge : -edge
        let left: Float = viewerSide == .white ? -edge : edge
        for file in 0..<8 {
            let label = makeFlatLabel(Squares.fileName(file), size: 0.017, color: Self.labelColor, plate: false)
            label.position = [(Float(file) - 3.5) * BoardGeometry.squareSize, BoardGeometry.boardTop + 0.0012, near]
            boardRoot.addChild(label)
            coordinateLabels.append(label)
        }
        for rank in 0..<8 {
            let label = makeFlatLabel("\(rank + 1)", size: 0.017, color: Self.labelColor, plate: false)
            label.position = [left, BoardGeometry.boardTop + 0.0012, (3.5 - Float(rank)) * BoardGeometry.squareSize]
            boardRoot.addChild(label)
            coordinateLabels.append(label)
        }
    }

    /// Names the square a held piece came from and every square it can reach. Names sit in the middle of empty
    /// squares, and at the near edge of squares with a piece to capture.
    func showSquareNames(origin: Int, targets: [Int]) {
        clearSquareNames()
        let toward: Float = viewerSide == .white ? 1 : -1
        for square in [origin] + targets {
            let occupied = square != origin && pieces[square] != nil
            let color = square == origin ? Self.originLabelColor : Self.labelColor
            let label = makeFlatLabel(Squares.name(square), size: occupied ? 0.014 : 0.02, color: color, plate: true)
            let offset: Float = occupied ? toward * BoardGeometry.squareSize * 0.33 : 0
            label.position = BoardGeometry.position(of: square) + [0, 0.0012, offset]
            boardRoot.addChild(label)
            squareLabels.append(label)
        }
    }

    /// Tints the square under the held piece, blue when the piece may go there and grey when it may not, and names
    /// it on the square itself.
    func showHover(square: Int?, piecePosition: SIMD3<Float>, legal: Bool = true) {
        if square != hoverSquare {
            clearHover()
            hoverSquare = square
            if let square {
                let label = makeFlatLabel(Squares.name(square), size: 0.02, color: .white, plate: true)
                label.position = BoardGeometry.position(of: square) + [0, 0.0016, 0]
                boardRoot.addChild(label)
                hoverLabel = label

                var material = UnlitMaterial(color: legal ? Self.hoverColor : Self.illegalHoverColor)
                material.blending = .transparent(opacity: .init(floatLiteral: legal ? 0.45 : 0.35))
                let size = BoardGeometry.squareSize * 0.96
                let mark = ModelEntity(mesh: .generateBox(width: size, height: 0.0006, depth: size), materials: [material])
                mark.position = BoardGeometry.position(of: square) + [0, 0.0005, 0]
                boardRoot.addChild(mark)
                hoverMark = mark
            }
        }
    }

    func clearSquareNames() {
        squareLabels.forEach { $0.removeFromParent() }
        squareLabels = []
        clearHover()
    }

    private func clearHover() {
        hoverLabel?.removeFromParent()
        hoverMark?.removeFromParent()
        hoverLabel = nil
        hoverMark = nil
        hoverSquare = nil
    }

    // MARK: Highlights

    /// Tints the two squares of the last move.
    func showLastMove(_ move: AppliedMove?) {
        lastMoveMarks.forEach { $0.removeFromParent() }
        lastMoveMarks = []
        guard let move else { return }
        var material = UnlitMaterial(color: Self.lastMoveColor)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.38))
        let size = BoardGeometry.squareSize * 0.96
        for square in [move.from, move.to] {
            let mark = ModelEntity(mesh: .generateBox(width: size, height: 0.0006, depth: size), materials: [material])
            mark.position = BoardGeometry.position(of: square) + [0, 0.0004, 0]
            boardRoot.addChild(mark)
            lastMoveMarks.append(mark)
        }
    }

    /// Carries a piece to a square for a move made by tapping, in one smooth glide that the renderer animates: it
    /// leaves from wherever it is, slightly raised once chosen, travels at that height and settles onto the square.
    func glide(_ entity: Entity, to square: Int, duration: Double = 0.3) async {
        var over = entity.transform
        let end = BoardGeometry.position(of: square)
        over.translation = SIMD3<Float>(end.x, max(entity.position.y, end.y + 0.012), end.z)
        entity.move(to: over, relativeTo: boardRoot, duration: duration, timingFunction: .easeInOut)
        try? await Task.sleep(for: .seconds(duration))
        var placed = over
        placed.translation = end
        entity.move(to: placed, relativeTo: boardRoot, duration: 0.1, timingFunction: .easeIn)
        try? await Task.sleep(for: .seconds(0.12))
        entity.position = end
    }

    /// Tints the square of the piece chosen by a tap, or clears the tint.
    func showSelection(_ square: Int?) {
        boardRoot.findEntity(named: "SelectionMark")?.removeFromParent()
        guard let square else { return }
        var material = UnlitMaterial(color: UIColor(red: 0.95, green: 0.78, blue: 0.3, alpha: 1))
        material.blending = .transparent(opacity: .init(floatLiteral: 0.55))
        let size = BoardGeometry.squareSize * 0.96
        let mark = ModelEntity(mesh: .generateBox(width: size, height: 0.0006, depth: size), materials: [material])
        mark.name = "SelectionMark"
        mark.position = BoardGeometry.position(of: square) + [0, 0.0006, 0]
        boardRoot.addChild(mark)
    }

    func showMarkers(_ squares: [Int]) {
        clearMarkers()
        var material = UnlitMaterial(color: .white)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.55))
        for square in squares {
            let marker = ModelEntity(mesh: .generateCylinder(height: 0.0012, radius: 0.0085), materials: [material])
            marker.position = BoardGeometry.position(of: square) + [0, 0.0008, 0]
            boardRoot.addChild(marker)
            markers.append(marker)
        }
    }

    func clearMarkers() {
        markers.forEach { $0.removeFromParent() }
        markers = []
    }

    /// Lights up the squares the coach talks about and draws its arrow.
    func showGuidance(_ coachGuidance: CoachGuidance) {
        clearGuidance()
        for mark in coachGuidance.marks {
            let ring = makeRing(on: mark.square, color: Self.color(for: mark.role))
            boardRoot.addChild(ring)
            guidance.append(ring)
        }
        for arrow in [coachGuidance.arrow].compactMap({ $0 }) + coachGuidance.moreArrows {
            let entity = makeArrow(from: arrow.from, to: arrow.to, color: Self.color(for: arrow.role), opacity: 0.55)
            boardRoot.addChild(entity)
            guidance.append(entity)
        }
    }

    func clearGuidance() {
        guidance.forEach { $0.removeFromParent() }
        guidance = []
    }

    /// Red for danger, amber for your piece at risk, blue for something to win, green for a good idea.
    static func color(for role: HighlightRole) -> UIColor {
        switch role {
        case .danger: UIColor(red: 0.95, green: 0.25, blue: 0.20, alpha: 1)
        case .yours: UIColor(red: 1.00, green: 0.70, blue: 0.10, alpha: 1)
        case .target: UIColor(red: 0.25, green: 0.55, blue: 1.00, alpha: 1)
        case .idea: UIColor(red: 0.20, green: 0.80, blue: 0.35, alpha: 1)
        }
    }

    // MARK: Helpers

    private func move(_ entity: Entity, to transform: Transform, duration: Double, timing: AnimationTimingFunction) async {
        let animation = entity.move(to: transform, relativeTo: boardRoot, duration: duration, timingFunction: timing)
        try? await Task.sleep(for: .seconds(duration))
        // The animation can stop a frame short of its end; once it's done, put the piece exactly where it was going.
        animation.stop()
        try? await Task.sleep(for: .milliseconds(35))
        entity.transform = transform
    }

    /// Text centered on its origin, standing in the XY plane.
    private func textEntity(_ text: String, size: Float, color: UIColor) -> ModelEntity {
        let mesh = MeshResource.generateText(
            text,
            extrusionDepth: 0.0003,
            font: .systemFont(ofSize: CGFloat(size), weight: .semibold),
            containerFrame: .zero,
            alignment: .center,
            lineBreakMode: .byClipping
        )
        let model = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color)])
        model.position = [-mesh.bounds.center.x, -mesh.bounds.center.y, 0]
        return model
    }

    /// Text lying flat on the board, readable from the player's seat, optionally on a dark plate for contrast.
    private func makeFlatLabel(_ text: String, size: Float, color: UIColor, plate: Bool) -> Entity {
        let holder = Entity()
        holder.addChild(textEntity(text, size: size, color: color))
        if plate {
            var material = UnlitMaterial(color: .black)
            material.blending = .transparent(opacity: .init(floatLiteral: 0.55))
            let background = ModelEntity(mesh: .generateBox(width: size * 2.3, height: size * 1.3, depth: 0.0002, cornerRadius: size * 0.2), materials: [material])
            background.position = [0, 0, -0.0004]
            holder.addChild(background)
        }
        let yaw = simd_quatf(angle: viewerSide == .white ? 0 : .pi, axis: [0, 1, 0])
        let flat = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        holder.orientation = yaw * flat
        return holder
    }

    /// Captured pieces stand on the table to the right of the player who took them.
    private func capturedSlot(for capturer: Side, index: Int) -> SIMD3<Float> {
        let edge = BoardGeometry.boardWidth / 2 + 0.05
        let spacing: Float = 0.042
        let row = Float(index / 8)
        let column = Float(index % 8)
        if capturer == .white {
            return [edge + row * spacing, 0, 0.18 - column * spacing]
        }
        return [-(edge + row * spacing), 0, -0.18 + column * spacing]
    }

    private func missingPieces(from placement: [Int: PlacedPiece]) -> [PlacedPiece: Int] {
        let starting: [PieceKind: Int] = [.pawn: 8, .knight: 2, .bishop: 2, .rook: 2, .queen: 1]
        var missing: [PlacedPiece: Int] = [:]
        for side in Side.allCases {
            for (kind, count) in starting {
                let present = placement.values.filter { $0 == PlacedPiece(kind, side) }.count
                if present < count { missing[PlacedPiece(kind, side)] = count - present }
            }
        }
        return missing
    }

    /// A flat outlined arrow from one square to another, starting just off the moving piece's center so it shows
    /// from under the piece. Knight moves bend like the move itself.
    private func makeArrow(from: Int, to: Int, color: UIColor, opacity: Float) -> Entity {
        let startPoint = BoardGeometry.position(of: from)
        let endPoint = BoardGeometry.position(of: to)
        var start = SIMD2(startPoint.x, startPoint.z)
        let end = SIMD2(endPoint.x, endPoint.z)
        let fileStep = abs(Squares.file(to) - Squares.file(from))
        let rankStep = abs(Squares.rank(to) - Squares.rank(from))
        let isKnightMove = (fileStep == 1 && rankStep == 2) || (fileStep == 2 && rankStep == 1)
        let corner: SIMD2<Float>? = isKnightMove ? (fileStep > rankStep ? SIMD2(end.x, start.y) : SIMD2(start.x, end.y)) : nil
        let firstTarget = corner ?? end
        start += simd_normalize(firstTarget - start) * BoardGeometry.squareSize * 0.28
        let tip = end - simd_normalize(end - (corner ?? start)) * BoardGeometry.squareSize * 0.12

        let arrow = Entity()
        arrow.position = [0, BoardGeometry.boardTop + 0.0035, 0]
        if let fill = BoardShapes.arrowMesh(start: start, corner: corner, end: tip, shaftWidth: 0.010, headLength: 0.024, headWidth: 0.032) {
            var material = UnlitMaterial(color: color)
            material.blending = .transparent(opacity: .init(floatLiteral: opacity))
            // The arrow ignores what's in front of it, so it shows through the pieces instead of behind them.
            material.readsDepth = false
            let model = ModelEntity(mesh: fill, materials: [material])
            // Drawn after the pieces, so it is painted over them.
            model.components.set(ModelSortGroupComponent(group: .planarUIAlwaysInFront, order: 1))
            arrow.addChild(model)
        }
        return arrow
    }

    /// A ring around a square, softer than a filled disc and leaving the piece visible.
    private func makeRing(on square: Int, color: UIColor) -> Entity {
        let holder = Entity()
        holder.position = BoardGeometry.position(of: square) + [0, 0.0009, 0]
        if let mesh = BoardShapes.ringMesh(inner: BoardGeometry.squareSize * 0.36, outer: BoardGeometry.squareSize * 0.46) {
            var material = UnlitMaterial(color: color)
            material.blending = .transparent(opacity: .init(floatLiteral: 0.9))
            holder.addChild(ModelEntity(mesh: mesh, materials: [material]))
        }
        return holder
    }
}
