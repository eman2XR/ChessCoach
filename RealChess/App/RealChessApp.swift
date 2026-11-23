import SwiftUI

@main
struct RealChessApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: AppModel.mainWindowID) {
            MainWindowView()
                .environment(model)
        }
        .defaultSize(width: 760, height: 820)

        WindowGroup(id: AppModel.boardWindowID) {
            BoardVolumeView()
                .environment(model)
        }
        .windowStyle(.volumetric)
        .defaultSize(
            width: AppModel.volumeSize.x,
            height: AppModel.volumeSize.y,
            depth: AppModel.volumeSize.z,
            in: .meters
        )
        .windowResizability(.contentSize)
        .volumeWorldAlignment(.gravityAligned)
    }
}
