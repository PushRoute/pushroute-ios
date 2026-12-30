#if canImport(UIKit) && !os(watchOS)
import UIKit
import UserNotifications

/// Connects the system with the SDK without replacing any method at run time.
///
/// In a SwiftUI app: `@UIApplicationDelegateAdaptor(PushAppDelegate.self) private var delegate`.
/// In an app with its own delegate: make it a subclass of this one and call
/// `super`, or call the `Push.Notifications` functions each method here calls.
open class PushAppDelegate: NSObject, UIApplicationDelegate {
    open func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // It must be set before the launch ends, or the system drops the tap
        // that opened the app.
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    open func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Push.Notifications.didRegisterForRemoteNotifications(deviceToken: deviceToken)
    }

    open func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Push.Notifications.didFailToRegisterForRemoteNotifications(error: error)
    }

    open func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        if !Push.Notifications.didReceiveRemoteNotification(userInfo, fetchCompletionHandler: completionHandler) {
            completionHandler(.noData)
        }
    }

    // Not the `async` versions: those answer the system from another thread,
    // and UIKit stops the app when a notification is tapped.

    open func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if !Push.Notifications.willPresent(notification, withCompletionHandler: completionHandler) {
            completionHandler([.banner, .list, .sound, .badge])
        }
    }

    open func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if !Push.Notifications.didReceive(response, withCompletionHandler: completionHandler) { completionHandler() }
    }
}

extension Push.Notifications {
    /// From `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`: as
    /// `didReceiveRemoteNotification(_:)`, and a silent message goes to `onSilent`; the completion handler is
    /// called, on the main thread, when that ends.
    /// - Returns: false if the notification is not of this platform; the
    ///   completion handler was then not called and is the caller's to call.
    @discardableResult
    public static func didReceiveRemoteNotification(
        _ userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) -> Bool {
        let completion = SystemCompletion(completionHandler)
        return Push.core.arrivedInBackground(userInfo: userInfo) { newData in
            DispatchQueue.main.async { completion.call(newData ? .newData : .noData) }
        }
    }
}

/// The system's completion handler, carried to the main thread where it is called.
private final class SystemCompletion: @unchecked Sendable {
    let call: (UIBackgroundFetchResult) -> Void
    init(_ call: @escaping (UIBackgroundFetchResult) -> Void) { self.call = call }
}

// The system calls the notification center's delegate on the main thread, where the app's delegate lives.
// In the language mode of Swift 6 only: in that of Swift 5 the attribute has no effect, and says so.
#if swift(>=6.0)
extension PushAppDelegate: @preconcurrency UNUserNotificationCenterDelegate {}
#else
extension PushAppDelegate: UNUserNotificationCenterDelegate {}
#endif
#endif
