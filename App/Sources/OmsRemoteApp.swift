import SwiftUI
import UIKit
import UserNotifications

@main
struct OmsRemoteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}

/// Port of OmsRemoteApp.kt: notification setup and background handling, before any UI.
final class AppDelegate: NSObject, UIApplicationDelegate {
    private let notificationDelegate = NotificationDelegate()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Set before launch finishes so a notification tap that launched the app is delivered.
        UNUserNotificationCenter.current().delegate = notificationDelegate
        AppNotifications.registerCategories()
        BackgroundKeeper.shared.install()
        // v1: no auto-reconnect after the app was killed; the user picks a host on Home.
        _ = RemoteHub.shared
        return true
    }
}
