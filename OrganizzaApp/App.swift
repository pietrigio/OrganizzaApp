import SwiftUI
import UIKit
import BackgroundTasks

@MainActor
final class OrganizzaAppDelegate: NSObject, UIApplicationDelegate {
    private static let notificationRefreshIdentifier = "it.personal.organizza.notification-refresh"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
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

    func applicationDidEnterBackground(_ application: UIApplication) {
        scheduleNotificationRefresh()
    }

    private func scheduleNotificationRefresh() {
        let request = BGAppRefreshTaskRequest(
            identifier: Self.notificationRefreshIdentifier
        )
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("Organizza: impossibile pianificare l'aggiornamento notifiche: \(error)")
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
}

@main
struct OrganizzaApp: App {
    @UIApplicationDelegateAdaptor(OrganizzaAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
