import SwiftUI

@main
struct RealChessApp: App {
    @State private var model = AppModel()

    init() {
        #if os(iOS)
        LessonNotifier.install()
        #endif
        #if DEBUG
        // A development launch argument can hand the app a Gemini key, which is kept in the Keychain.
        if let key = UserDefaults.standard.string(forKey: "RealChessImportGeminiKey"), !key.isEmpty {
            KeychainStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.geminiAccount)
        }
        // The same for the read-only GitHub token that downloads the daily lessons.
        if let token = UserDefaults.standard.string(forKey: "RealChessImportGitHubToken"), !token.isEmpty {
            KeychainStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: DailyLessonStore.tokenAccount)
        }
        #endif
    }

    var body: some Scene {
        #if os(visionOS)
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
        #else
        WindowGroup {
            PhoneRootView()
                .environment(model)
                .task {
                    LessonNotifier.onTap = { [model] in Task { await model.openTappedLesson() } }
                    await LessonNotifier.start()
                }
                .onChange(of: model.dailyLessons.entries) { _, entries in LessonNotifier.markSeen(entries) }
        }
        .backgroundTask(.appRefresh(LessonNotifier.taskID)) {
            await LessonNotifier.check()
        }
        #endif
    }
}
