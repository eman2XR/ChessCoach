import BackgroundTasks
import Foundation
import os
import UserNotifications

/// Tells the player when a new daily lesson is published. iOS wakes the app from time to time for a background
/// refresh; the app then reads the published index and, if the newest lesson is one the player hasn't been told about,
/// posts a local notification with its title and summary.
enum LessonNotifier {
    static let taskID = "com.emanuelapple.RealChessPhone.lessons"
    private static let lastSeenKey = "lessonNotifierLastSeenID"
    private static let presenter = Presenter()
    private static let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "LessonNotifier")

    /// Asks once for permission to notify, and records the lessons already published so only later ones are announced.
    /// Becomes the notification delegate, so a tapped notice can open its lesson. Called at launch, before the
    /// system delivers the tap that launched the app.
    static func install() {
        UNUserNotificationCenter.current().delegate = presenter
    }

    /// The lesson of a tapped notice, waiting until the app is ready to start it.
    @MainActor static var tappedLessonID: String? {
        didSet { if tappedLessonID != nil { onTap?() } }
    }

    /// Called on the main actor when a notice is tapped.
    @MainActor static var onTap: (() -> Void)?

    static func start() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        #if DEBUG
        // A development launch argument announces the newest lesson again a few seconds after launch, to test the notice.
        if UserDefaults.standard.bool(forKey: "RealChessTestLessonNotice") {
            UserDefaults.standard.set("test", forKey: lastSeenKey)
            try? await Task.sleep(for: .seconds(8))
            await check()
            return
        }
        #endif
        if UserDefaults.standard.string(forKey: lastSeenKey) == nil, let newest = try? await DailyLessonStore.fetchIndex().last {
            UserDefaults.standard.set(newest.id, forKey: lastSeenKey)
        }
        schedule()
    }

    /// Marks every published lesson as seen, for when the player has the app open and sees the list.
    static func markSeen(_ entries: [DailyLessonStore.Entry]) {
        if let newest = entries.last { UserDefaults.standard.set(newest.id, forKey: lastSeenKey) }
        UNUserNotificationCenter.current().setBadgeCount(0)
    }

    /// Asks iOS for the next background refresh, no sooner than an hour from now.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            logger.error("Background refresh could not be scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The background refresh: announces the newest lesson if it is new.
    static func check() async {
        schedule()
        do {
            let index = try await DailyLessonStore.fetchIndex()
            guard let newest = index.last, newest.id != UserDefaults.standard.string(forKey: lastSeenKey) else { return }
            let content = UNMutableNotificationContent()
            content.title = "New lesson: \(newest.title)"
            content.body = newest.summary
            content.sound = .default
            content.badge = 1
            content.userInfo = ["lessonID": newest.id]
            let request = UNNotificationRequest(identifier: "lesson-\(newest.id)", content: content, trigger: nil)
            try await UNUserNotificationCenter.current().add(request)
            UserDefaults.standard.set(newest.id, forKey: lastSeenKey)
            logger.info("Announced the new lesson \(newest.id, privacy: .public)")
            GeminiSpeech.record("Lesson notice posted: \(newest.id)")
        } catch {
            logger.error("Lesson check failed: \(error.localizedDescription, privacy: .public)")
            GeminiSpeech.record("Lesson check failed: \(error.localizedDescription)")
        }
    }
}

/// Shows a lesson notice as a banner even when the app is open.
private final class Presenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["lessonID"] as? String else { return }
        await MainActor.run { LessonNotifier.tappedLessonID = id }
    }
}
