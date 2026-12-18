import SwiftUI
import UserNotifications

@MainActor
final class NativePushAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var onDeviceToken: ((String) -> Void)?
    static var onRegistrationFailure: (() -> Void)?
    static var onNotificationTapped: ((NativePushPayload?) -> Void)?
    private static var requestRemoteRegistration: (() -> Void)?

    static func registerForRemoteNotifications() -> Bool {
        guard let requestRemoteRegistration else { return false }
        requestRemoteRegistration()
        return true
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Self.requestRemoteRegistration = {
            application.registerForRemoteNotifications()
        }
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Self.onDeviceToken?(token)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Self.onRegistrationFailure?()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let payload = NativePushPayload.parse(
            userInfo: content.userInfo,
            title: content.title,
            body: content.body)
        Self.onNotificationTapped?(payload)
        completionHandler()
    }
}
