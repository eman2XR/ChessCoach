import SwiftUI

@main
struct RealChessApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        // The board opens at launch; the main window comes from its Menu button.
        WindowGroup(id: AppModel.boardWindowID) {
            BoardVolumeView()
                .environment(model)
        }
        .windowStyle(.volumetric)
        .defaultSize(
            width: model.boardVolume.x,
            height: model.boardVolume.y,
            depth: model.boardVolume.z,
            in: .meters
        )
        // The volume's corner handle resizes it, and the board scales to fit.
        .windowResizability(.contentMinSize)
        .volumeWorldAlignment(.gravityAligned)

        WindowGroup(id: AppModel.mainWindowID) {
            MainWindowView()
                .environment(model)
        }
        // The window draws its own walnut instead of the system glass.
        .windowStyle(.plain)
        .defaultSize(width: 760, height: 820)
        // Reopened from the board's Menu button, the window stands beside the board instead of over it.
        .defaultWindowPlacement { _, context in
            if let board = context.windows.first(where: { $0.id == AppModel.boardWindowID }) {
                return WindowPlacement(.trailing(board))
            }
            return WindowPlacement()
        }
    }
}
