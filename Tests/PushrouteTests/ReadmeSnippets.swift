// The Swift code of the README, so that it is compiled with the tests. `ReadmeTests` checks that
// every block there is here. Nothing calls it.
import Pushroute
import SwiftUI
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

struct OrderAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable { var step: String; var minutes: Int }
    var orderId: String     // the id your backend gives to the activity
}

private func activities() {
    if #available(iOS 16.2, *) {
        Push.LiveActivities.follow(OrderAttributes.self) { $0.orderId }
    }
}

@available(iOS 16.2, *)
private func ownActivity() async throws {
    let push = await Push.LiveActivities.pushType(for: "order-7")
    let content = ActivityContent(state: OrderAttributes.ContentState(step: "paid", minutes: 30), staleDate: nil)
    _ = try Activity.request(attributes: OrderAttributes(orderId: "order-7"), content: content, pushType: push)
}
#endif

// In the SDK of iOS since Xcode 26.
#if canImport(WidgetKit) && os(iOS) && compiler(>=6.2)
import WidgetKit

@available(iOS 26.0, *)
struct BalancePush: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {}   // the SDK reads the token in the app
}
#endif

#if canImport(CallKit) && os(iOS)
import AVFAudio
import CallKit
import PushrouteCalls

@MainActor private final class Room {
    func enter(_ id: String) async -> Bool { true }
    func leave() {}
    func sound(isOn: Bool) {}
    func mute(_ isMuted: Bool) {}
    func hold(_ isOnHold: Bool) {}
}
@MainActor private let room = Room()

final class Calls: PushCallsDelegate {
    func callAnswered(_ call: PushCall) async -> Bool {
        await room.enter(call.data["room"] ?? call.id)      // your own connection; false ends the call
    }
    func callEnded(_ call: PushCall, reason: PushCallEnd) { room.leave() }
    func callAudioChanged(isActive: Bool, session: AVAudioSession) { room.sound(isOn: isActive) }
    func callMuted(_ call: PushCall, isMuted: Bool) { room.mute(isMuted) }
    func callHeld(_ call: PushCall, isOnHold: Bool) { room.hold(isOnHold) }
}

@MainActor private func incomingCalls(_ calls: Calls) {
    // In application(_:didFinishLaunchingWithOptions:), after Push.initialize, and at every launch
    Push.Calls.start(calls)
}
#endif

private let url = URL(string: "https://api.pushroute.dev")!
private let proofFromYourBackend = "", openConversation = ""
private let order = (id: "order-1", total: 1)

private struct MyBackend: Sendable {
    func pushProof(for userId: String) async -> String? { nil }
    func answer(_ conversation: String?, _ text: String) async {}
}

private let myBackend = MyBackend()

private func block4() async {
    Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.pushroute.dev")!)
    let id = Push.deviceId          // for support; nil after eraseData()
}

private func block5() async {
    Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: url, tokenRequest: .onceAllowed)
}

@available(iOS 17.0, macOS 14.0, *)
private func block6() async {
    // iOS 17: an @Observable object for SwiftUI.
    struct Settings: View {
        private var push = Push.observable
        var body: some View { Text(push.permission.rawValue) }
    }

    // iOS 15 and later: a closure, called on the main thread after every change.
    let observation = Push.addObserver { state in print(state.groups, state.hasPendingChanges) }
    observation.cancel()

    let now: PushState = Push.state
}

private func block7() async {
    if await Push.synced(timeout: 30), Push.state.isTokenRegistered {
        // The platform has the tags, groups, login, language, time zone, permission and token of this device.
    }
}

private func block8() async {
    Push.onChangeRefused { refusal in
        print(refusal.change, refusal.status, refusal.code ?? "")   // joinGroup("offers") 400 invalid
    }
}

private func block9() async {
    let granted = await Push.Notifications.requestPermission()               // shows the system's question once
    await Push.Notifications.requestPermission(provisional: true)            // quiet delivery, no question
    await Push.Notifications.requestPermission(critical: true)               // also for critical alerts, with Apple's yes
    if !granted { await Push.Notifications.openSettings() }                  // after a no, only the settings change it
    switch Push.Notifications.permission { case .notAsked, .granted, .denied, .provisional: break }

    Push.optOut()   // stops every notification; tags, groups and login stay
    Push.optIn()
}

private func block10() async {
    Push.login(userId: "user-1", proof: proofFromYourBackend)
    Push.logout()
    Push.setLoginProofProvider { userId in await myBackend.pushProof(for: userId) }
    let status = Push.User.loginStatus   // .loggedOut, .pending, .loggedIn, .needsProof
}

private func block11() async {
    Push.User.addTag("plan", "pro")
    Push.User.addTag("level", 3)
    Push.User.addTag("score", 4.5)
    Push.User.addTag("beta", true)
    Push.User.addTag("topics", ["a", "b"])
    Push.User.addTag("renewsAt", Date())
    Push.User.addTags(["plan": "pro", "level": 3, "beta": true, "topics": ["a", "b"]])
    Push.User.removeTags(["plan"])
    let tags: [String: PushTagValue] = Push.User.tags
}

private func block12() async {
    Push.User.joinGroup("offers")
    Push.User.leaveGroup("offers")
    let groups: Set<String> = Push.User.groups
}

private func block13() async {
    Push.User.setLanguage("es-MX")  // nil, or a blank one, goes back to the language of the system
}

private func block14() async {
    Push.Notifications.onClick { event in
        event.messageId   // the id of the message
        event.buttonId    // nil when the notification itself was tapped
        event.picture     // the one of a carousel that was tapped, or nil
        event.button      // the button: id, text, url, isReply, isDestructive...
        event.replyText   // what the person wrote, for a button that asks for a text
        event.url         // the message's address, or the one of the button or the picture
        event.data        // [String: String]
        event.message     // all that it said: title, body, subtitle, sound, badge, collapseId, image...
    }
}

private func block17() async {
    Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: url, opensLinks: true)
}

private func block18() async {
    Push.Notifications.onForeground { event in
        if event.data["conversation"] == openConversation { event.suppress() } else { event.display() }
    }
}

private func blockClearing() async {
    await Push.Notifications.clearAll()          // the notifications of the platform still on the screen
    await Push.Notifications.setBadge(0)         // the number on the app's icon; 0 takes it away
}

private func blockUsage() async {
    // Who is using the app. The proof is a short-lived token signed by your backend.
    Push.login(userId: "user-1", proof: proofFromYourBackend)

    // Who to reach.
    Push.User.addTags(["plan": "pro", "level": 3])
    Push.User.joinGroup("offers")

    // What came of it.
    Push.trackOutcome("purchase", value: 19.90, id: order.id)

    // What happened, for the journeys.
    Push.track("cart_updated", properties: ["items": 2])

    // What was tapped.
    Push.Notifications.onClick { event in
        print(event.messageId, event.buttonId ?? "opened", event.data)
    }
}

private func blockEvents() async {
    Push.track("cart_updated")
    Push.track("cart_updated", properties: ["items": 2, "gift": true, "plan": "pro"])
}

private func block20() async {
    Push.trackOutcome("signup")
    Push.trackOutcome("purchase", value: 19.90, id: order.id)
}

@MainActor private func blockInApp() async {
    Push.InApp.trigger("order_placed")   // the name stays on the phone
}

@MainActor private func blockInAppControl() async {
    Push.InApp.pause()    // a video, a payment: what comes up meanwhile waits
    Push.InApp.resume()
    Push.InApp.shouldShow { message in message.form != .full }   // false holds it back, and it does not count as shown
    Push.InApp.onButton { event in
        if event.button.url?.host == "offers" { event.preventDefault() }   // the SDK does not open the link: the app does
    }
    Push.InApp.dismiss()
    Push.InApp.refresh()  // looks now: for a menu of the developers
}

private func block21() async throws {
    try await Push.eraseData()
}

private func block22() async {
    Push.setLogLevel(.debug)        // .none, .error, .warning (default), .info, .debug
}

private func blockLogHandler() async {
    Push.setLogHandler { level, message in print("Pushroute \(level): \(message)") }
}

private func sendToJavaScript(_ fields: [String: Any]) {}

private func testDevice() async {
    do {
        let code = try await Push.testDeviceCode()
        print(code.formatted)   // ABCDE-FGHJK, for a screen of your debug menu
    } catch {
        print(error.localizedDescription)   // notADevelopmentBuild, notRegistered, tooManyRequests, offline or refused
    }
}

private func blockBridges() async {
    Push.Notifications.requestPermission { granted in print(granted) }
    Push.eraseData { error in print(error?.localizedDescription ?? "erased") }
    Push.synced(timeout: 30) { done in print(done) }
    Push.testDeviceCode { code, error in print(code?.dictionary ?? [:], error?.localizedDescription ?? "") }

    Push.User.addTags(dictionary: ["plan": "pro", "level": 3, "beta": true])   // a value of another kind is ignored
    Push.track("cart_updated", dictionary: ["items": 2, "gift": true])          // with a value of another kind, the event is
    let fields: [String: Any] = Push.state.dictionary
    Push.Notifications.onClick { event in sendToJavaScript(event.dictionary) }
    Push.onChangeRefused { refusal in sendToJavaScript(refusal.dictionary) }  // refusal["change"]["type"]: "joinGroup"...
}

#if canImport(UIKit)
import UIKit
import UserNotifications

private func refreshContent(_ data: [String: String]) {}
private func refreshContent(_ data: [String: String]) async -> Bool { true }

private func silentMessages() {
    Push.Notifications.onSilent { message in
        await refreshContent(message.data)   // true: there was new data
    }
}

@main
struct MyApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var delegate

    init() {
        Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.pushroute.dev")!)
    }

    var body: some Scene {
        WindowGroup {
            Button("Turn on notifications") { Task { await Push.Notifications.requestPermission() } }
        }
    }
}

private enum FiveMinutes {
    final class NotificationService: PushNotificationServiceExtension {}
}

private enum Carousel {
    final class NotificationViewController: PushNotificationContentExtension {}
}

private enum ReplyTitle {
    final class NotificationService: PushNotificationServiceExtension {
        override var replySendTitle: String { "Answer" }
    }
}

private func block15() async {
    Push.Notifications.onClick { event in
        guard let text = event.replyText else { return }
        Task { @MainActor in
            var time = UIBackgroundTaskIdentifier.invalid
            time = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(time) }
            await myBackend.answer(event.data["conversation"], text)
            UIApplication.shared.endBackgroundTask(time)
        }
    }
}

final class MyDelegate: PushAppDelegate {
    override func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        if let message = PushMessage(userInfo: userInfo) { refreshContent(message.data) }
        super.application(application, didReceiveRemoteNotification: userInfo, fetchCompletionHandler: completionHandler)
    }
}

private final class ByHand: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self   // before the launch ends
        Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.pushroute.dev")!)
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Push.Notifications.didRegisterForRemoteNotifications(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Push.Notifications.didFailToRegisterForRemoteNotifications(error: error)
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // False: the notification is not of this platform, and answering is yours.
        if !Push.Notifications.didReceiveRemoteNotification(userInfo, fetchCompletionHandler: completionHandler) {
            completionHandler(.noData)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // False: the notification is not of this platform, and answering is yours.
        if !Push.Notifications.willPresent(notification, withCompletionHandler: completionHandler) {
            completionHandler([.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if !Push.Notifications.didReceive(response, withCompletionHandler: completionHandler) {
            completionHandler()
        }
    }
}
#endif
