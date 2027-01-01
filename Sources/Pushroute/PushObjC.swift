#if canImport(ObjectiveC)
import Foundation
import UserNotifications

/// The SDK for Objective-C, and for the native side of a React Native or Flutter bridge: the same calls as `Push`,
/// with dictionaries for values and completion handlers for what waits. In Objective-C it is `PRPush`:
///
///     [PRPush initializeWithAppId:@"my-app" appKey:@"pk_..." baseURL:url options:nil];
///     [PRPush addTags:@{@"plan": @"pro", @"level": @3}];
///     [PRPush onClick:^(NSDictionary *event) { NSLog(@"%@", event[@"messageId"]); }];
///
/// The dictionaries are those of the `dictionary` properties of the Swift types. Every handler is called on
/// the main thread.
@objc(PRPush)
public final class PushObjC: NSObject {
    private override init() {}

    // MARK: Setting up

    /// `Push.initialize`. Options, all optional: `keychainAccessGroup` (a text), `tokenRequest` (`"always"` or
    /// `"onceAllowed"`) and `opensLinks` (a boolean).
    @objc(initializeWithAppId:appKey:baseURL:options:)
    public static func initialize(appId: String, appKey: String, baseURL: URL, options: [String: Any]?) {
        let parsed = Options(options ?? [:])
        Push.initialize(
            appId: appId, appKey: appKey, baseURL: baseURL, keychainAccessGroup: parsed.keychainAccessGroup,
            tokenRequest: parsed.tokenRequest, opensLinks: parsed.opensLinks)
    }

    /// What `initialize` takes from its dictionary. What is of another type is ignored.
    struct Options: Equatable {
        var keychainAccessGroup: String?
        var tokenRequest = PushTokenRequest.always
        var opensLinks = false

        init(keychainAccessGroup: String?, tokenRequest: PushTokenRequest, opensLinks: Bool) {
            (self.keychainAccessGroup, self.tokenRequest, self.opensLinks) = (keychainAccessGroup, tokenRequest, opensLinks)
        }

        init(_ options: [String: Any]) {
            keychainAccessGroup = options["keychainAccessGroup"] as? String
            tokenRequest = (options["tokenRequest"] as? String).flatMap(PushTokenRequest.init(rawValue:)) ?? .always
            opensLinks = (options["opensLinks"] as? Bool) ?? false
        }
    }

    /// `Push.deviceId`.
    @objc public static var deviceId: String? { Push.deviceId }

    /// `Push.state.dictionary`.
    @objc public static var state: [String: Any] { Push.state.dictionary }

    /// `Push.addObserver`, with `state` as a dictionary.
    @objc @discardableResult public static func addObserver(_ handler: @escaping ([String: Any]) -> Void) -> PushObjCObservation {
        let handler = Unchecked(handler)
        return PushObjCObservation(Push.addObserver { state in handler.value(state.dictionary) })
    }

    /// `Push.synced(timeout:)`.
    @objc(syncedWithTimeout:completion:)
    public static func synced(timeout: TimeInterval, completion: @escaping (Bool) -> Void) {
        let completion = Unchecked(completion)
        Push.synced(timeout: timeout) { completion.value($0) }
    }

    /// `Push.onChangeRefused`, with the refusal as a dictionary.
    @objc @discardableResult public static func onChangeRefused(_ handler: @escaping ([String: Any]) -> Void) -> PushObjCObservation {
        let handler = Unchecked(handler)
        return PushObjCObservation(Push.onChangeRefused { handler.value($0.dictionary) })
    }

    /// `Push.setLogLevel`: 0 none, 1 error, 2 warning, 3 info, 4 debug.
    @objc public static func setLogLevel(_ level: Int) { Push.setLogLevel(PushLogLevel(rawValue: level) ?? .warning) }

    /// `Push.setLogHandler`, with the level as a number. Nil takes it away.
    @objc public static func setLogHandler(_ handler: ((Int, String) -> Void)?) {
        guard let handler else { return Push.setLogHandler(nil) }
        let box = Unchecked(handler)
        Push.setLogHandler { level, message in box.value(level.rawValue, message) }
    }

    // MARK: The person

    /// `Push.login(userId:proof:)`.
    @objc public static func login(userId: String, proof: String) { Push.login(userId: userId, proof: proof) }

    /// `Push.logout()`.
    @objc public static func logout() { Push.logout() }

    /// `Push.setLoginProofProvider`: the handler gets the user id and calls `reply` once, with a proof or nil.
    @objc public static func setLoginProofProvider(_ handler: ((String, @escaping (String?) -> Void) -> Void)?) {
        guard let handler else { return Push.setLoginProofProvider(nil) }
        let box = Unchecked(handler)
        Push.setLoginProofProvider { userId in
            await withCheckedContinuation { (answer: CheckedContinuation<String?, Never>) in
                let once = Once()
                DispatchQueue.main.async {
                    box.value(userId) { proof in if once.isFirst() { answer.resume(returning: proof) } }
                }
            }
        }
    }

    /// `Push.onLoginProofNeeded`: the same as `setLoginProofProvider`, by its first name.
    @objc public static func onLoginProofNeeded(_ handler: ((String, @escaping (String?) -> Void) -> Void)?) {
        setLoginProofProvider(handler)
    }

    /// `Push.optIn()`.
    @objc public static func optIn() { Push.optIn() }

    /// `Push.optOut()`.
    @objc public static func optOut() { Push.optOut() }

    /// `Push.eraseData()`. The error is nil, or one of the domain `Pushroute.PushError`.
    @objc public static func eraseData(completion: @escaping (Error?) -> Void) {
        let completion = Unchecked(completion)
        Push.eraseData { completion.value($0) }
    }

    /// `Push.testDeviceCode()`, as a dictionary with `code`, `formatted` (for a person) and `expiresAt` (seconds since
    /// 1970). Without a code the error is one of the domain `Pushroute.PushTestDeviceError`.
    @objc(testDeviceCodeWithCompletion:)
    public static func testDeviceCode(completion: @escaping ([String: Any]?, Error?) -> Void) {
        let completion = Unchecked(completion)
        Push.testDeviceCode { completion.value($0?.dictionary, $1) }
    }

    /// `Push.trackOutcome`. `value` and `outcomeId` may be nil.
    @objc(trackOutcome:value:outcomeId:)
    public static func trackOutcome(_ name: String, value: NSNumber?, outcomeId: String?) {
        Push.trackOutcome(name, value: value?.doubleValue, id: outcomeId)
    }

    /// `Push.track(_:dictionary:)`: texts, numbers, booleans or dates. `properties` may be nil.
    @objc(track:properties:)
    public static func track(_ name: String, properties: [String: Any]?) { Push.track(name, dictionary: properties ?? [:]) }

    // MARK: Tags, groups, language

    /// `Push.User.addTags(dictionary:)`: texts, numbers, booleans, lists of texts or dates.
    @objc public static func addTags(_ tags: [String: Any]) { Push.User.addTags(dictionary: tags) }

    /// `Push.User.removeTags`.
    @objc public static func removeTags(_ keys: [String]) { Push.User.removeTags(keys) }

    /// `Push.User.tags`, as JSON values.
    @objc public static var tags: [String: Any] { Push.User.tags.mapValues(\.anyValue) }

    /// `Push.User.joinGroup`.
    @objc public static func joinGroup(_ name: String) { Push.User.joinGroup(name) }

    /// `Push.User.leaveGroup`.
    @objc public static func leaveGroup(_ name: String) { Push.User.leaveGroup(name) }

    /// `Push.User.groups`, sorted.
    @objc public static var groups: [String] { Push.User.groups.sorted() }

    /// `Push.User.setLanguage`.
    @objc public static func setLanguage(_ language: String?) { Push.User.setLanguage(language) }

    // MARK: Notifications

    /// `Push.Notifications.requestPermission(provisional:)`.
    @objc(requestPermissionProvisional:completion:)
    public static func requestPermission(provisional: Bool, completion: @escaping (Bool) -> Void) {
        let completion = Unchecked(completion)
        Push.Notifications.requestPermission(provisional: provisional) { completion.value($0) }
    }

    /// `Push.Notifications.requestPermission(critical:provisional:)`.
    @objc(requestPermissionCritical:provisional:completion:)
    public static func requestPermission(critical: Bool, provisional: Bool, completion: @escaping (Bool) -> Void) {
        let completion = Unchecked(completion)
        Push.Notifications.requestPermission(critical: critical, provisional: provisional) { completion.value($0) }
    }

    /// `Push.Notifications.openSettings()`.
    @objc(openSettingsWithCompletion:)
    public static func openSettings(completion: @escaping (Bool) -> Void) {
        let completion = Unchecked(completion)
        Push.Notifications.openSettings { completion.value($0) }
    }

    /// `Push.Notifications.clearAll()`.
    @objc(clearAllWithCompletion:)
    public static func clearAll(completion: (() -> Void)? = nil) {
        let completion = Unchecked(completion)
        Push.Notifications.clearAll { completion.value?() }
    }

    /// `Push.Notifications.setBadge(_:)`.
    @objc(setBadge:completion:)
    public static func setBadge(_ count: Int, completion: ((Bool) -> Void)? = nil) {
        let completion = Unchecked(completion)
        Push.Notifications.setBadge(count) { completion.value?($0) }
    }

    /// `Push.Notifications.permission`: `"notAsked"`, `"granted"`, `"denied"` or `"provisional"`.
    @objc public static var permission: String { Push.Notifications.permission.rawValue }

    /// `Push.Notifications.onClick`, with the event as a dictionary.
    @objc @discardableResult public static func onClick(_ handler: @escaping ([String: Any]) -> Void) -> PushObjCObservation {
        let handler = Unchecked(handler)
        return PushObjCObservation(Push.Notifications.onClick { handler.value($0.dictionary) })
    }

    /// `Push.Notifications.onSilent`: the handler gets the message as a dictionary, on the main thread, and calls `done`
    /// once, with whether it got new data. Nil takes it away.
    @objc public static func onSilent(_ handler: (([String: Any], @escaping (Bool) -> Void) -> Void)?) {
        guard let handler else { return Push.Notifications.onSilent(nil) }
        let box = Unchecked(handler)
        Push.Notifications.onSilent { message in
            await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
                let once = Once()
                DispatchQueue.main.async {
                    box.value(message.dictionary) { newData in if once.isFirst() { answer.resume(returning: newData) } }
                }
            }
        }
    }

    /// `Push.Notifications.onForeground`. The handler answers whether to show the notification.
    @objc @discardableResult public static func onForeground(_ handler: @escaping ([String: Any]) -> Bool) -> PushObjCObservation {
        let handler = Unchecked(handler)
        return PushObjCObservation(Push.Notifications.onForeground { event in
            if !handler.value(event.dictionary) { event.suppress() }
        })
    }

    /// `Push.Notifications.didRegisterForRemoteNotifications(deviceToken:)`.
    @objc public static func didRegisterForRemoteNotifications(deviceToken: Data) {
        Push.Notifications.didRegisterForRemoteNotifications(deviceToken: deviceToken)
    }

    /// `Push.Notifications.didFailToRegisterForRemoteNotifications(error:)`.
    @objc public static func didFailToRegisterForRemoteNotifications(error: Error) {
        Push.Notifications.didFailToRegisterForRemoteNotifications(error: error)
    }

    /// `Push.Notifications.didReceiveRemoteNotification`. False: it is not of this platform.
    @objc @discardableResult
    public static func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        Push.Notifications.didReceiveRemoteNotification(userInfo)
    }

    /// `Push.Notifications.willPresent`. False: it is not of this platform, and the handler is the caller's to call.
    @objc @discardableResult
    public static func willPresent(
        _ notification: UNNotification, withCompletionHandler completionHandler: (UNNotificationPresentationOptions) -> Void
    ) -> Bool {
        Push.Notifications.willPresent(notification, withCompletionHandler: completionHandler)
    }

    /// `Push.Notifications.didReceive`. False: it is not of this platform, and the handler is the caller's to call.
    @objc @discardableResult
    public static func didReceive(_ response: UNNotificationResponse, withCompletionHandler completionHandler: () -> Void) -> Bool {
        Push.Notifications.didReceive(response, withCompletionHandler: completionHandler)
    }

    /// Whether the dictionary of a notification, as `userInfo`, is of this platform; and its message as a dictionary.
    @objc public static func message(userInfo: [AnyHashable: Any]) -> [String: Any]? { PushMessage(userInfo: userInfo)?.dictionary }

    // MARK: Messages inside the app

    /// `Push.InApp.trigger`.
    @MainActor @objc public static func triggerInApp(_ event: String) { Push.InApp.trigger(event) }

    /// `Push.InApp.pause()`.
    @MainActor @objc public static func pauseInApp() { Push.InApp.pause() }

    /// `Push.InApp.resume()`.
    @MainActor @objc public static func resumeInApp() { Push.InApp.resume() }

    /// `Push.InApp.dismiss()`.
    @MainActor @objc public static func dismissInApp() { Push.InApp.dismiss() }

    /// `Push.InApp.refresh()`.
    @MainActor @objc public static func refreshInApp() { Push.InApp.refresh() }

    /// `Push.InApp.shouldShow`, with the message as a dictionary. Nil takes it away.
    @MainActor @objc public static func shouldShowInApp(_ handler: (([String: Any]) -> Bool)?) {
        guard let handler else { return Push.InApp.shouldShow(nil) }
        Push.InApp.shouldShow { handler($0.dictionary) }
    }

    /// `Push.InApp.onButton`. The handler gets `message` and `button` as dictionaries, and answers true to do
    /// what the button says itself, as `preventDefault()`.
    @MainActor @objc @discardableResult public static func onInAppButton(_ handler: @escaping ([String: Any]) -> Bool) -> PushObjCObservation {
        PushObjCObservation(Push.InApp.onButton { event in
            if handler(["message": event.message.dictionary, "button": event.button.dictionary]) { event.preventDefault() }
        })
    }
}

/// `PushObservation` for Objective-C: `cancel` removes the handler, and dropping this object does not.
@objc(PRObservation)
public final class PushObjCObservation: NSObject, @unchecked Sendable {
    private let observation: PushObservation

    init(_ observation: PushObservation) { self.observation = observation }

    /// Removes the handler. Calling it again does nothing.
    @objc public func cancel() { observation.cancel() }
}

/// A block of Objective-C, which says nothing of threads. The SDK calls each on the thread its doc names.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
#endif
