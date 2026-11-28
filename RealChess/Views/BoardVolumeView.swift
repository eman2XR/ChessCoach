#if os(visionOS)
import RealityKit
import SwiftUI

/// The board in a true-scale volume you can move around, with the coach panel standing behind it. Dragging a
/// corner of the volume resizes the board to fit; the tilt comes from the settings.
struct BoardVolumeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.physicalMetrics) private var metrics
    @Environment(\.openWindow) private var openWindow

    private var tilt: Float {
        _ = model.settings.chessSet
        return Float(model.settings.boardTilt) * .pi / 180
    }

    var body: some View {
        GeometryReader3D { proxy in
            let volume = SIMD3<Double>(
                Double(metrics.convert(proxy.size.width, to: .meters)),
                Double(metrics.convert(proxy.size.height, to: .meters)),
                Double(metrics.convert(proxy.size.depth, to: .meters))
            )
            let scale = AppModel.scale(fitting: volume, tilt: tilt)
            let width = BoardGeometry.boardWidth * scale
            let center: SIMD3<Float> = [0, -Float(volume.y) / 2 + 0.003, Float(volume.z) / 2 - width / 2 - 0.03]
            RealityView { content, attachments in
                let root = model.boardScene.root
                root.position = center
                content.add(root)
                if let panel = attachments.entity(for: "coachPanel") {
                    model.boardScene.attachPanel(panel)
                }
                model.boardScene.setStand(scale: scale, tilt: tilt)
            } update: { _, _ in
                model.boardScene.root.position = center
                model.boardScene.setStand(scale: scale, tilt: tilt)
            } attachments: {
                Attachment(id: "coachPanel") {
                    CoachPanelView()
                        .environment(model)
                }
            }
            .onChange(of: scale, initial: true) { _, newScale in
                // Remembered so the board opens at this size next time.
                model.settings.boardScale = Double(newScale)
            }
        }
        .frame(minWidth: points(0.62), idealWidth: points(idealVolume.x),
               minHeight: points(AppModel.volumeSize.y), idealHeight: points(idealVolume.y))
        .frame(minDepth: points(0.45), idealDepth: points(idealVolume.z))
        .gesture(pieceDrag)
        .onChange(of: model.menuRequested) { openWindow(id: AppModel.mainWindowID) }
        .task {
            await model.boardDidAppear()
        }
        .onDisappear {
            model.boardDidDisappear()
        }
    }

    /// The volume at the size last used, for when the board opens.
    private var idealVolume: SIMD3<Double> {
        AppModel.layout(scale: Float(model.settings.boardScale), tilt: tilt).volume
    }

    private func points(_ meters: Double) -> CGFloat {
        metrics.convert(meters, from: .meters)
    }

    private var pieceDrag: some Gesture {
        DragGesture(minimumDistance: 0)
            .targetedToAnyEntity()
            .onChanged { value in model.dragChanged(value) }
            .onEnded { value in model.dragEnded(value) }
    }
}
#endif
