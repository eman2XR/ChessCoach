import CoachCore
import RealityKit
import SwiftUI

/// The board seen through a camera that orbits it. One finger on one of the player's pieces moves it, cast onto the
/// board by a ray from the camera; one finger anywhere else turns and tilts the view, and a pinch zooms. The view
/// fills the screen, and `insets` keep the board centered in the part the coach's panel leaves free.
struct PhoneBoardView: View {
    @Environment(AppModel.self) private var model
    var insets = EdgeInsets()
    /// Whether the camera has left its starting view, so the layout can offer a way back.
    @Binding var isMoved: Bool
    /// Bumped by the layout to put the camera back where it started.
    var resetRequest = 0
    @State private var camera = BoardCamera()
    /// Keeps pieces added later lit by the studio light.
    @State private var lightSubscription: EventSubscription?
    @State private var pinchStartZoom: Float?
    @State private var orbitStart: (yaw: Float, pitch: Float)?
    /// Set when a one-finger drag turned out to hold a piece, so it never turns the camera.
    @State private var dragHoldsPiece = false

    var body: some View {
        GeometryReader { proxy in
            RealityView { content in
                content.camera = .virtual
                let root = model.boardScene.root
                root.position = .zero
                content.add(root)
                lightSubscription = PhoneLighting.install(in: &content, root: root)
                model.boardScene.setStand(scale: 1, tilt: 0)
                content.add(camera.entity)
                camera.frame(viewSize: proxy.size, insets: insets)
            } update: { _ in
                camera.frame(viewSize: proxy.size, insets: insets)
            }
            .onChange(of: proxy.size) { _, size in camera.frame(viewSize: size, insets: insets) }
            .onChange(of: insets) { _, newInsets in camera.frame(viewSize: proxy.size, insets: newInsets) }
            .gesture(pieceDrag(viewSize: proxy.size))
            .simultaneousGesture(orbit(viewSize: proxy.size))
            .simultaneousGesture(pinch)
            .onChange(of: resetRequest) {
                camera.reset()
                withAnimation(.easeOut(duration: 0.2)) { isMoved = false }
            }
            .onAppear { isMoved = !camera.isAtStart }
        }
    }

    private func pieceDrag(viewSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .targetedToAnyEntity()
            .onChanged { value in
                // Until the finger moves, the touch may be a tap, which shouldn't nudge the piece at all.
                guard model.isHoldingPiece || hypot(value.translation.width, value.translation.height) > Self.tapSlop else { return }
                let board = model.boardScene.boardRoot
                model.pieceDragChanged(
                    target: value.entity,
                    start: { camera.boardPoint(at: value.startLocation, viewSize: viewSize, board: board, lift: 0) },
                    location: { camera.boardPoint(at: value.location, viewSize: viewSize, board: board, lift: BoardCamera.heldLift) }
                )
                if model.isHoldingPiece { holdPiece() }
            }
            .onEnded { value in
                model.pieceDragEnded(target: value.entity)
                dragHoldsPiece = false
            }
    }

    /// One finger sideways turns the view around the board; up and down tilt it. The piece drag starts on the first
    /// touch, and this one only after a few points of movement, so by then it knows whether a piece is held.
    /// Also tells taps apart: a touch that barely moves is a tap, which chooses a piece or the square it goes to.
    /// A separate tap gesture never fires here, because the piece drag claims every touch as it starts.
    private func orbit(viewSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if model.isHoldingPiece { holdPiece() }
                guard !dragHoldsPiece else { return }
                // Under a few points of movement the touch may still be a tap.
                guard orbitStart != nil || hypot(value.translation.width, value.translation.height) > Self.tapSlop else { return }
                let start = orbitStart ?? (camera.yaw, camera.pitch)
                if orbitStart == nil { orbitStart = start }
                camera.yaw = start.yaw - Float(value.translation.width) * 0.008
                camera.pitch = start.pitch + Float(value.translation.height) * 0.006
                camera.apply()
                isMoved = !camera.isAtStart
            }
            .onEnded { value in
                let tapped = orbitStart == nil && hypot(value.translation.width, value.translation.height) <= Self.tapSlop
                if orbitStart != nil { camera.save() }
                orbitStart = nil
                dragHoldsPiece = false
                if tapped { tap(at: value.location, viewSize: viewSize) }
            }
    }

    /// How far, in points, a touch may move and still count as a tap.
    private static let tapSlop: CGFloat = 8

    private func tap(at location: CGPoint, viewSize: CGSize) {
        guard let square = camera.square(at: location, viewSize: viewSize, scene: model.boardScene) else {
            model.clearSelection()
            return
        }
        model.tapSquare(square)
    }

    /// A held piece freezes the camera for the rest of the drag; if the view had started to turn before the piece
    /// was picked up, it goes back to where it was.
    private func holdPiece() {
        guard !dragHoldsPiece else { return }
        dragHoldsPiece = true
        if let start = orbitStart {
            camera.yaw = start.yaw
            camera.pitch = start.pitch
            camera.apply()
            orbitStart = nil
            isMoved = !camera.isAtStart
        }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !model.isHoldingPiece else { return }
                let start = pinchStartZoom ?? camera.zoom
                if pinchStartZoom == nil { pinchStartZoom = start }
                camera.zoom = start * Float(value.magnification)
                camera.apply()
                isMoved = !camera.isAtStart
            }
            .onEnded { _ in
                pinchStartZoom = nil
                camera.save()
            }
    }
}

/// A perspective camera orbiting the board's center. It starts above the player's side, framed so the board fills
/// the view, and remembers where the player last left it.
@MainActor
final class BoardCamera {
    let entity = PerspectiveCamera()
    /// Turn around the board in radians; 0 is behind the player's pieces.
    var yaw: Float
    /// How far below horizontal the camera looks, in radians.
    var pitch: Float {
        didSet { pitch = min(Self.maxPitch, max(Self.minPitch, pitch)) }
    }
    /// How much closer than the starting distance the camera is.
    var zoom: Float {
        didSet { zoom = min(2.5, max(0.5, zoom)) }
    }
    /// How far a held piece rises above the board, so it shows clear of the finger.
    static let heldLift: Float = 0.03

    private static let startPitch: Float = 58 * .pi / 180
    private static let minPitch: Float = 12 * .pi / 180
    private static let maxPitch: Float = 89 * .pi / 180
    private static let defaultsKey = "phoneCameraView2"
    /// Vertical field of view in degrees.
    private let fieldOfView: Float = 40
    /// The width, in meters, that the starting view shows at the board's center.
    private let framedWidth: Float = 0.82
    /// The depth, in meters, that the starting view shows from the near edge to the far edge of the board.
    private let framedDepth: Float = 0.62
    private var viewSize: CGSize = .zero
    private var insets = EdgeInsets()

    init() {
        let saved = UserDefaults.standard.array(forKey: Self.defaultsKey) as? [Double] ?? []
        yaw = saved.count == 3 ? Float(saved[0]) : 0
        pitch = saved.count == 3 ? Float(saved[1]) : Self.startPitch
        zoom = saved.count == 3 ? Float(saved[2]) : 1
        entity.camera.fieldOfViewInDegrees = fieldOfView
    }

    var isAtStart: Bool {
        abs(yaw) < 0.01 && abs(pitch - Self.startPitch) < 0.01 && abs(zoom - 1) < 0.01
    }

    func reset() {
        yaw = 0
        pitch = Self.startPitch
        zoom = 1
        apply()
        save()
    }

    func save() {
        UserDefaults.standard.set([Double(yaw), Double(pitch), Double(zoom)], forKey: Self.defaultsKey)
    }

    /// Records the view's size and the part of it covered by other content, and places the camera for them.
    func frame(viewSize: CGSize, insets: EdgeInsets) {
        self.viewSize = viewSize
        self.insets = insets
        apply()
    }

    /// Places the camera from its turn, tilt and zoom. The starting distance fits the board's width and depth to
    /// the free part of the view as seen from the starting angle, and the camera slides sideways so the board sits
    /// in the middle of that part.
    func apply() {
        guard viewSize.width > 0, viewSize.height > 0 else { return }
        let freeWidth = max(1, viewSize.width - insets.leading - insets.trailing)
        let freeHeight = max(1, viewSize.height - insets.top - insets.bottom)
        let halfVertical = fieldOfView * .pi / 360
        let tanVertical = tan(halfVertical)
        // Half the free area's width and height, as tangents of the view angle.
        let tanFreeWidth = tanVertical * Float(freeWidth / viewSize.height)
        let tanFreeHeight = tanVertical * Float(freeHeight / viewSize.height)
        let byWidth = (framedWidth / 2) / tanFreeWidth
        let byDepth = (framedDepth * sin(Self.startPitch) / 2) / tanFreeHeight
        let distance = max(byWidth, byDepth) / zoom
        let target: SIMD3<Float> = [0, 0, 0.02]
        let direction = SIMD3<Float>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        entity.look(at: target, from: target + direction * distance, relativeTo: nil)
        // Meters per point at the board's distance, then the shift from the view's center to the free area's.
        let metersPerPoint = 2 * distance * tanVertical / Float(viewSize.height)
        let shiftRight = Float(insets.leading - insets.trailing) / 2 * metersPerPoint
        let shiftDown = Float(insets.top - insets.bottom) / 2 * metersPerPoint
        let right = entity.orientation.act([1, 0, 0])
        let up = entity.orientation.act([0, 1, 0])
        entity.position += -right * shiftRight + up * shiftDown
    }

    /// The square under a screen location. A tap on a piece counts for its square even where the piece stands in
    /// front of the square behind it, so the ray is checked against each piece's upright shape before the board.
    func square(at location: CGPoint, viewSize: CGSize, scene: BoardScene) -> Int? {
        guard let ray = boardRay(at: location, viewSize: viewSize, board: scene.boardRoot) else { return nil }
        let radius = BoardGeometry.squareSize * 0.42
        var best: (square: Int, distance: Float)?
        for (square, entity) in scene.pieces {
            let base = BoardGeometry.position(of: square)
            let height = max(0.03, entity.visualBounds(relativeTo: scene.boardRoot).max.y - base.y)
            // The closest approach of the ray to the piece's upright axis, within its height.
            let toBase = base - ray.origin
            let flat = SIMD3<Float>(ray.direction.x, 0, ray.direction.z)
            let flatLength = simd_length_squared(flat)
            guard flatLength > 1e-6 else { continue }
            let t = simd_dot(SIMD3<Float>(toBase.x, 0, toBase.z), flat) / flatLength
            guard t > 0 else { continue }
            let point = ray.origin + ray.direction * t
            let sideways = simd_length(SIMD2<Float>(point.x - base.x, point.z - base.z))
            guard sideways < radius, point.y >= base.y - 0.005, point.y <= base.y + height else { continue }
            if best == nil || t < best!.distance { best = (square, t) }
        }
        if let best { return best.square }
        guard let point = boardPoint(at: location, viewSize: viewSize, board: scene.boardRoot, lift: 0) else { return nil }
        return BoardGeometry.square(at: point)
    }

    /// The ray from the camera through a screen location, in the board's space.
    private func boardRay(at location: CGPoint, viewSize: CGSize, board: Entity) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let x = Float(location.x / viewSize.width) * 2 - 1
        let y = 1 - Float(location.y / viewSize.height) * 2
        let tanHalf = tan(fieldOfView * .pi / 360)
        let aspect = Float(viewSize.width / viewSize.height)
        let local = simd_normalize(SIMD3<Float>(x * tanHalf * aspect, y * tanHalf, -1))
        let world = entity.transformMatrix(relativeTo: nil)
        let origin = SIMD3<Float>(world.columns.3.x, world.columns.3.y, world.columns.3.z)
        let direction = simd_normalize((world * SIMD4<Float>(local, 0)).xyz)
        return (board.convert(position: origin, from: nil), simd_normalize(board.convert(direction: direction, from: nil)))
    }

    /// The point on the board under a screen location, in the board's space, raised by `lift` meters.
    func boardPoint(at location: CGPoint, viewSize: CGSize, board: Entity, lift: Float) -> SIMD3<Float>? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let x = Float(location.x / viewSize.width) * 2 - 1
        let y = 1 - Float(location.y / viewSize.height) * 2
        let tanHalf = tan(fieldOfView * .pi / 360)
        let aspect = Float(viewSize.width / viewSize.height)
        let local = simd_normalize(SIMD3<Float>(x * tanHalf * aspect, y * tanHalf, -1))
        let world = entity.transformMatrix(relativeTo: nil)
        let origin = SIMD3<Float>(world.columns.3.x, world.columns.3.y, world.columns.3.z)
        let direction = simd_normalize((world * SIMD4<Float>(local, 0)).xyz)
        let boardOrigin = board.convert(position: origin, from: nil)
        let boardDirection = board.convert(direction: direction, from: nil)
        let planeHeight = BoardGeometry.boardTop
        guard abs(boardDirection.y) > 1e-4 else { return nil }
        let t = (planeHeight - boardOrigin.y) / boardDirection.y
        guard t > 0 else { return nil }
        var point = boardOrigin + boardDirection * t
        point.y += lift
        return point
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
