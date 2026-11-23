import RealityKit
import SwiftUI

/// The board in a true-scale volume you can move around, with the coach panel standing behind it.
struct BoardVolumeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.physicalMetrics) private var metrics

    /// The volume follows the board's size and tilt from the settings.
    private var layout: (volume: SIMD3<Double>, center: SIMD3<Float>) {
        _ = model.settings.chessSet
        return AppModel.layout(scale: Float(model.settings.boardScale), tilt: Float(model.settings.boardTilt) * .pi / 180)
    }

    var body: some View {
        let layout = layout
        RealityView { content, attachments in
            let root = model.boardScene.root
            root.position = layout.center
            content.add(root)
            if let panel = attachments.entity(for: "coachPanel") {
                model.boardScene.attachPanel(panel)
            }
            model.applyBoardStand()
        } update: { _, _ in
            model.boardScene.root.position = layout.center
            model.applyBoardStand()
        } attachments: {
            Attachment(id: "coachPanel") {
                CoachPanelView()
                    .environment(model)
            }
        }
        .frame(width: metrics.convert(layout.volume.x, from: .meters), height: metrics.convert(layout.volume.y, from: .meters))
        .frame(depth: metrics.convert(layout.volume.z, from: .meters))
        .gesture(pieceDrag)
        .task {
            await model.boardDidAppear()
        }
        .onDisappear {
            model.boardDidDisappear()
        }
    }

    private var pieceDrag: some Gesture {
        DragGesture(minimumDistance: 0)
            .targetedToAnyEntity()
            .onChanged { value in model.dragChanged(value) }
            .onEnded { value in model.dragEnded(value) }
    }
}
