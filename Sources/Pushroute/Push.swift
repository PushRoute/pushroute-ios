import Foundation
import UserNotifications

/// The entry point of the SDK. Every call is safe from any thread and before
/// `initialize`: a change made early is kept and sent once the SDK is set up.
public enum Push {
    private static let live = PushCore(environment: .live)
    #if DEBUG
    /// The tests of the SDK put another core here, before any call.
    final class Stand: @unchecked Sendable { var core: PushCore? }
    static let stand = Stand()
    static var core: PushCore { stand.core ?? live }
    #else
    static var core: PushCore { live }
    #endif
    static let desk = ActivityDesk(core: core, storage: DefaultsStorage(defaults: .standard, key: "pushroute.sdk.activities"))
    static let widgets = WidgetDesk(
        core: core, storage: DefaultsStorage(defaults: .standard, key: "pushroute.sdk.widgets"), look: { await SystemWidgets.placed() })
    private static let wiring = Once()

    /// Sets the SDK up. Call it when the app launches; calling it again with the
    /// same values does nothing. It never shows the permission question.
    ///
    /// With other values, as from a menu that changes the environment, the SDK goes on with those at once. Another `appId`
    /// starts from nothing: a new device with no tags, no groups and nobody logged in, while the device of the app
    /// before is erased from its server, but only once the new app has registered this phone, and only if this app made that
    /// device: with a wrong `appId` it stays. A server that does not answer is asked again for up to 30 days.
    /// - Parameters:
    ///   - appKey: the app's public key. It is not a secret.
    ///   - baseURL: the root of the platform's API for the SDK, as in `https://api.pushroute.dev`.
    ///   - keychainAccessGroup: a keychain group shared with the notification service
    ///     extension, with its team prefix. Nil: the first group of the entitlements.
    ///   - tokenRequest: when to ask the system for the push token. By default always.
    ///   - opensLinks: whether a tap opens the address of the message, or of the button, by
    ///     itself. By default it does not: the app does it in `Push.Notifications.onClick`.
    public static func initialize(
        appId: String, appKey: String, baseURL: URL, keychainAccessGroup: String? = nil, tokenRequest: PushTokenRequest = .always,
        opensLinks: Bool = false
    ) {
        let configuration = PushConfiguration(
            appId: appId, appKey: appKey, baseURL: baseURL, keychainAccessGroup: keychainAccessGroup, tokenRequest: tokenRequest,
            opensLinks: opensLinks)
        guard core.configure(configuration) else { return }
        // Another configuration, as a menu that changes the environment, is not another set of observers.
        if wiring.isFirst() {
            core.onPersonChange { Task { await desk.checkUser() } }
            core.onRegistrationLost {
                Task { await desk.registrationLost() }
                Task { await widgets.registrationLost() }
            }
            core.environment.system.onWake {
                Task {
                    await core.refresh()
                    await desk.sync()
                    await widgets.sync()
                }
            }
        }
        Task {
            await core.refresh()
            await desk.sync()
            await widgets.sync()
        }
        Task { @MainActor in core.startInApp() }
    }

    /// Ties this device to a person of the app.
    /// - Parameter proof: made by the app's backend for this user id, minutes ago at most. See the README.
    public static func login(userId: String, proof: String) { core.login(user: userId, proof: proof) }

    /// Unties this device from the person who was logged in. With nobody logged in it sends nothing,
    /// so it may be called at every launch.
    public static func logout() { core.logout() }

    /// Called when the server needs a proof the SDK does not hold: after a login
    /// made offline whose proof expired, or when the server lost the device.
    /// Answer with a new proof for that user id from the app's backend, or nil. Nothing else is sent for
    /// 60 seconds at most while it answers; a proof that comes later is still used.
    /// One provider at a time: another replaces it, and nil takes it away.
    public static func setLoginProofProvider(_ provider: (@Sendable (_ userId: String) async -> String?)?) {
        core.setProofProvider(provider)
    }

    /// The same as `setLoginProofProvider`, by its first name, which keeps working. There is one provider for both
    /// names: the last one set.
    public static func onLoginProofNeeded(_ provider: (@Sendable (_ userId: String) async -> String?)?) {
        setLoginProofProvider(provider)
    }

    /// The person's own switch, apart from the system's permission. On by default.
    public static func optIn() { core.setOptedIn(true) }

    /// Stops every notification and keeps everything else.
    public static func optOut() { core.setOptedIn(false) }

    /// Deletes what the server keeps of this device, then what the SDK keeps
    /// here. If the server cannot be reached it throws and nothing changes.
    /// Afterwards the SDK is silent until the app asks for something again:
    /// a tag, a group, a login, `optIn()` or `requestPermission()`.
    ///
    /// The language of `User.setLanguage` and the switch of `optOut()` are forgotten too.
    /// Make no other change until it returns: it would be erased with the rest.
    ///
    /// Before `initialize` it uses what an earlier launch left. With nothing there it forgets what waits to be sent.
    /// It throws `PushError.notInitialized` when there is nothing at all, and when what is in the keychain may be of
    /// another app that shares the group: call `initialize` first, which says which app this is.
    public static func eraseData() async throws {
        try await core.erase()
        await desk.forget()
        await widgets.forget()
        PushCallsDoor.live.save(nil)
    }

    /// The id of this installation, for support. Nil after `eraseData`.
    public static var deviceId: String? { core.state.deviceId }

    /// Everything the SDK knows, as the app sees it: a change shows here at once, before the server has it.
    public static var state: PushState { core.state }

    /// Calls back on the main thread after every change of `state`.
    @discardableResult
    public static func addObserver(_ handler: @escaping @Sendable (PushState) -> Void) -> PushObservation {
        core.observe(handler)
    }

    /// Waits until the server has confirmed everything asked so far: tags, groups,
    /// login, language, time zone, permission, the switch, and the push token if the system has
    /// given one. It does not wait for the system to give a token, which may never
    /// happen: see `PushState.isTokenRegistered`.
    /// - Returns: true once all is confirmed. False if it was not within `timeout`
    ///   seconds, or as soon as it cannot be: the server refuses the app itself, or a change it
    ///   refused in this launch was neither made again nor undone, a login needs a new proof, the data was erased or the task was
    ///   canceled. What only waits is still sent later.
    public static func synced(timeout: TimeInterval = 30) async -> Bool { await core.synced(timeout: timeout) }

    /// Calls back on the main thread when the server refuses something for good. A
    /// refused change no longer shows in `state`. Refusals that came before the first
    /// handler was set are delivered to it.
    @discardableResult
    public static func onChangeRefused(_ handler: @escaping @Sendable (PushRefusal) -> Void) -> PushObservation {
        core.onRefusal(handler)
    }

    /// Counts something the app cares about, as a purchase or a signup. It is credited to
    /// the last message the person opened in the last 24 hours, if there is one. Like every
    /// change, it is kept on the device until the server has it.
    /// - Parameters:
    ///   - name: 1 to 64 characters of `A-Z a-z 0-9 _ -`, as declared in the console of the platform.
    ///   - value: a number that is added up, as an amount. Up to 1e9 either way.
    ///   - id: up to 64 characters, as an order number. The server counts one with the same id only once.
    public static func trackOutcome(_ name: String, value: Double? = nil, id: String? = nil) {
        core.trackOutcome(name, value: value, id: id)
    }

    /// Says that something happened in the app, as `cart_updated`, for the journeys of the platform: an event may start one,
    /// or be what it waits for. Like every change, it is kept on the device until the server has it, with the moment it
    /// happened. One outside the limits is ignored with a warning in the log.
    /// - Parameters:
    ///   - name: 1 to 64 characters of `A-Z a-z 0-9 _ -`, as declared in the console of the platform.
    ///   - properties: up to 20, as `["items": 2, "gift": true]`. Their names as that of the event; each a text of up to 256
    ///     characters, a number or a boolean, not a list; 2 KB in all.
    public static func track(_ name: String, properties: [String: PushTagValue] = [:]) {
        core.track(name, properties: properties)
    }

    /// How much the SDK writes to the system's log, subsystem `Pushroute`. By default `.warning`.
    /// Above `.debug` no line names a token, a user id or a key.
    public static func setLogLevel(_ level: PushLogLevel) { core.environment.logger.level = level }

    /// What the platform targets this device by: its tags, its groups, its language and who is logged in.
    /// Every change shows at once in `Push.state` and goes to the server when it can, in order.
    public enum User {
        /// Sets a tag. Keys have 1 to 64 characters; a text up to 256, a list up to 50 texts, 100 tags at most.
        /// One outside the limits is ignored with a warning in the log.
        public static func addTag(_ key: String, _ value: PushTagValue) { core.changeTags(set: [key: value]) }
        /// Sets a tag to a text.
        public static func addTag(_ key: String, _ value: String) { addTag(key, .string(value)) }
        /// Sets a tag to a number.
        public static func addTag(_ key: String, _ value: Double) { addTag(key, .number(value)) }
        /// Sets a tag to a number.
        public static func addTag(_ key: String, _ value: Int) { addTag(key, .number(Double(value))) }
        /// Sets a tag to a boolean.
        public static func addTag(_ key: String, _ value: Bool) { addTag(key, .bool(value)) }
        /// Sets a tag to a list of texts.
        public static func addTag(_ key: String, _ value: [String]) { addTag(key, .list(value)) }
        /// A date, kept as seconds since 1970.
        public static func addTag(_ key: String, _ value: Date) { addTag(key, .number(value.timeIntervalSince1970.rounded())) }

        /// Sets several tags in one change, as `["plan": "pro", "level": 3]`.
        public static func addTags(_ tags: [String: PushTagValue]) { core.changeTags(set: tags) }
        /// Removes a tag. One that does not show in `tags` is still sent, once a day at most: the app's backend may have set it.
        public static func removeTag(_ key: String) { core.changeTags(remove: [key]) }
        /// Removes several tags in one change.
        public static func removeTags(_ keys: [String]) { core.changeTags(remove: keys) }
        /// The tags of this device, with the changes not yet sent.
        public static var tags: [String: PushTagValue] { core.state.tags }

        /// Joins a group, of 1 to 64 characters. Joining one the device is in sends nothing.
        public static func joinGroup(_ name: String) { core.setGroup(name, joined: true) }
        /// Leaves a group. One that does not show in `groups` is still sent, once a day at most.
        public static func leaveGroup(_ name: String) { core.setGroup(name, joined: false) }
        /// The groups of this device, with the changes not yet sent.
        public static var groups: Set<String> { core.state.groups }

        /// The language of the notifications, as in "es-MX". Nil goes back to the system's.
        public static func setLanguage(_ language: String?) { core.setLanguage(language) }

        /// The user id of who is logged in, or asked to be. Nil when nobody is.
        public static var id: String? { core.state.userId }
        /// Where the login stands: see `PushLoginStatus`.
        public static var loginStatus: PushLoginStatus { core.state.loginStatus }
    }

    /// The permission, the taps and the notifications that arrive with the app on screen; and, for an app with
    /// its own delegates, the calls that hand the system's events to the SDK.
    public enum Notifications {
        /// Shows the system's question if it was never answered. Call it when the
        /// person has just asked for notifications, never at launch.
        /// - Parameter provisional: ask for quiet delivery, which shows no question.
        /// - Returns: false if the permission is denied; only the system's Settings change that.
        @discardableResult
        public static func requestPermission(provisional: Bool = false) async -> Bool {
            await core.requestPermission(provisional: provisional)
        }

        /// The same question, and with `critical` also the one of critical alerts, which sound with the phone in silence and
        /// in any Focus. Only for an app with the entitlement `com.apple.developer.usernotifications.critical-alerts`, which
        /// Apple gives on request: without it, this asks what `requestPermission()` does. The system asks for critical alerts
        /// apart, also when notifications were allowed before.
        /// - Returns: whether notifications are allowed, whatever was said to the critical ones.
        @discardableResult
        public static func requestPermission(critical: Bool, provisional: Bool = false) async -> Bool {
            await core.requestPermission(provisional: provisional, critical: critical)
        }

        /// Opens the app's notification settings in the system's Settings: after a no, the only place where the person
        /// can turn notifications on. Call it when they ask for it, as from a button.
        /// - Returns: false when the settings could not be opened, as from an app extension.
        @discardableResult
        public static func openSettings() async -> Bool {
            await core.openSettings()
        }

        /// Takes off the screen the notifications that came through Pushroute and are still there. The app's own
        /// notifications, and those of other services, stay.
        public static func clearAll() async {
            await core.clearAll()
        }

        /// Sets the number on the app's icon; 0 takes it away. A message can set it with its `badge`, and only the app
        /// takes it away: call it, for example, when the person has seen what the number counted.
        /// - Returns: false when the system did not take it, as from an app extension before iOS 16.
        @discardableResult
        public static func setBadge(_ count: Int) async -> Bool {
            await core.setBadge(count)
        }

        /// The system's permission, as of the last time the app came to the front. `.notAsked` until the SDK has
        /// read it, a moment after `initialize`.
        public static var permission: PushPermission { core.state.permission }

        /// A notification or one of its buttons was tapped. The handler runs on
        /// the main thread, also for a button that does not bring the app to the
        /// front: it may be launched in the background for it. A tap that came before the first handler was set,
        /// as the one that launched the app, is delivered to it.
        @discardableResult
        public static func onClick(_ handler: @escaping @Sendable (PushClickEvent) -> Void) -> PushObservation {
            core.onClick(handler)
        }

        /// A silent message arrived: one with nothing to show, as Android's `addSilentListener`. The handler may take up
        /// to 25 seconds, in the background, and answers whether it got new data; then the system is told. One handler at
        /// a time: another replaces it, and nil takes it away. Needs `PushAppDelegate`, or
        /// `didReceiveRemoteNotification(_:fetchCompletionHandler:)` from your delegate, and the background mode
        /// "Remote notifications".
        public static func onSilent(_ handler: (@Sendable (PushMessage) async -> Bool)?) {
            core.onSilent(handler)
        }

        /// A notification arrived with the app on screen. It shows unless the
        /// handler calls `event.suppress()` before it returns.
        @discardableResult
        public static func onForeground(_ handler: @escaping @Sendable (PushForegroundEvent) -> Void) -> PushObservation {
            core.onForeground(handler)
        }

        // MARK: For an app with its own delegates. `PushAppDelegate` calls all of these.

        /// From `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
        public static func didRegisterForRemoteNotifications(deviceToken: Data) { core.received(deviceToken: deviceToken) }

        /// From `application(_:didFailToRegisterForRemoteNotificationsWithError:)`.
        public static func didFailToRegisterForRemoteNotifications(error: Error) {
            core.environment.logger.log(.warning, "the system gave no token: \(error.localizedDescription)")
        }

        /// From `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`.
        /// - Returns: false if the notification is not of this platform.
        @discardableResult
        public static func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
            core.arrivedInBackground(userInfo: userInfo)
        }

        /// From `userNotificationCenter(_:willPresent:withCompletionHandler:)`.
        /// - Returns: false if the notification is not of this platform; the
        ///   completion handler was then not called and is the caller's to call.
        @discardableResult
        public static func willPresent(
            _ notification: UNNotification, withCompletionHandler completionHandler: (UNNotificationPresentationOptions) -> Void
        ) -> Bool {
            guard let shows = core.willPresent(userInfo: notification.request.content.userInfo, identifier: notification.request.identifier) else { return false }
            completionHandler(shows ? [.banner, .list, .sound, .badge] : [])
            return true
        }

        /// From `userNotificationCenter(_:didReceive:withCompletionHandler:)`.
        /// - Returns: false if the notification is not of this platform; the
        ///   completion handler was then not called and is the caller's to call.
        @discardableResult
        public static func didReceive(_ response: UNNotificationResponse, withCompletionHandler completionHandler: () -> Void) -> Bool {
            guard core.responded(
                userInfo: response.notification.request.content.userInfo, identifier: response.notification.request.identifier,
                action: response.actionIdentifier,
                text: (response as? UNTextInputNotificationResponse)?.userText) else { return false }
            completionHandler()
            return true
        }
    }
}
