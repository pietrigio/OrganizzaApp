import SwiftUI
import UIKit
import BackgroundTasks
import UserNotifications

extension Notification.Name {
    static let iLyfeSiriSearchFallback = Notification.Name("it.personal.organizza.siri-search-fallback")
}

@MainActor
final class OrganizzaAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let notificationRefreshIdentifier = "it.personal.organizza.notification-refresh"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.notificationRefreshIdentifier,
            using: nil
        ) { [weak self] task in
            guard let self, let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleNotificationRefresh(task: refreshTask)
        }
        scheduleNotificationRefresh()
        return true
    }

    func application(
        _ application: UIApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
    ) -> Bool {
        guard userActivity.activityType == "it.personal.organizza.searchNotebookItems" else {
            return false
        }

        UserDefaults.standard.set(true, forKey: "iLyfe.openSearchAfterSiriFallback")
        NotificationCenter.default.post(name: .iLyfeSiriSearchFallback, object: nil)
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        scheduleNotificationRefresh()
    }

    private func scheduleNotificationRefresh() {
        let request = BGAppRefreshTaskRequest(
            identifier: Self.notificationRefreshIdentifier
        )
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("iLyfe: impossibile pianificare l'aggiornamento notifiche: \(error)")
        }
    }

    private func handleNotificationRefresh(task: BGAppRefreshTask) {
        scheduleNotificationRefresh()
        task.expirationHandler = {
            task.setTaskCompleted(success: false)
        }
        Task { @MainActor in
            CalendarStore.shared.refreshNotificationsImmediately()
            task.setTaskCompleted(success: true)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
        Task { @MainActor in
            CalendarStore.shared.refreshNotificationsImmediately()
            self.scheduleNotificationRefresh()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
        Task { @MainActor [weak self] in
            CalendarStore.shared.refreshNotificationsImmediately()
            self?.scheduleNotificationRefresh()
        }
    }
}

@main
struct OrganizzaApp: App {
    @UIApplicationDelegateAdaptor(OrganizzaAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
