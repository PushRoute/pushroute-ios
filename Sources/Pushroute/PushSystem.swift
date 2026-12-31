import Foundation
import Network
import UserNotifications
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// What the SDK needs from the system. Tests replace it.
protocol PushSystem: Sendable {
    func permission() async -> PushPermission
    /// Shows the system's question the first time, and answers at once afterwards.
    /// `critical` asks also for the alerts that sound over silence, which Apple allows to few apps.
    func requestPermission(provisional: Bool, critical: Bool) async -> Bool
    /// Asks the system for this device's token. It never shows anything. The
    /// token arrives at the app delegate.
    func registerForRemoteNotifications()
    func unregisterForRemoteNotifications()
    /// A build signed for development: its token is for Apple's sandbox.
    var isSandbox: Bool { get }
    var appVersion: String { get }
    /// As in "es-MX".
    var preferredLanguage: String { get }
    /// The name the system gives the time zone of the device.
    var timezone: String { get }
    /// Somebody has the app in front of them, in any of its windows. Not when the system launched it for a
    /// silent push, a Live Activity or a task, nor when it warms it up before it is opened.
    func isOpen() async -> Bool
    /// Opens an address as the app itself would: another app, the browser or, for a scheme of its own, the app.
    func open(_ url: URL)
    /// Opens the app's notification settings in the system's Settings. False when they could not be opened.
    func openSettings() async -> Bool
    /// Takes off the screen the delivered notifications whose content `isOurs` accepts. How many went.
    func removeDelivered(_ isOurs: @escaping @Sendable ([AnyHashable: Any]) -> Bool) async -> Int
    /// The number on the app's icon. False when the system did not take it.
    func setBadge(_ count: Int) async -> Bool
    /// The system forgets the people of the messages with a `conversation`.
    func forgetConversations()
    /// Runs `work`, and asks the system not to suspend the app before it ends.
    func stayAwake(while work: @escaping @Sendable () async -> Void)
    /// Calls back when the app comes to the front, the connection returns or the time zone changes.
    func onWake(_ handler: @escaping @Sendable () -> Void)
    /// Somebody answers the notification center: without it taps, buttons and replies never reach the SDK.
    func hasNotificationDelegate() async -> Bool
    /// The files of the app can be read: not so in a locked phone, for an app that protects them until it is unlocked.
    func protectedFilesAreReadable() -> Bool
    /// Has the widgets and the controls of the app drawn again.
    func redrawWidgets()
}

extension PushSystem {
    func hasNotificationDelegate() async -> Bool { true }
    func forgetConversations() {}
    func protectedFilesAreReadable() -> Bool { true }
    func redrawWidgets() {}
}

struct ApplePushSystem: PushSystem {
    /// A file that only an unlocked phone can write and read. Asked only when the notes of the SDK are missing.
    func protectedFilesAreReadable() -> Bool {
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("pushroute.sdk.unlocked")
        do {
            #if os(iOS)
            try Data([1]).write(to: probe, options: [.atomic, .completeFileProtection])
            #else
            try Data([1]).write(to: probe, options: .atomic)
            #endif
            return try Data(contentsOf: probe) == Data([1])
        } catch {
            return false
        }
    }

    func permission() async -> PushPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        case .provisional: return .provisional
        default: return .granted
        }
    }

    func requestPermission(provisional: Bool, critical: Bool) async -> Bool {
        var options: UNAuthorizationOptions = [.alert, .sound, .badge]
        if provisional { options.insert(.provisional) }
        let center = UNUserNotificationCenter.current()
        // Without the entitlement of Apple the system may refuse the whole question: then it is asked without this part.
        if critical, let granted = try? await center.requestAuthorization(options: options.union(.criticalAlert)) { return granted }
        return (try? await center.requestAuthorization(options: options)) ?? false
    }

    func registerForRemoteNotifications() {
        #if canImport(UIKit) && !os(watchOS)
        DispatchQueue.main.async { Self.application?.registerForRemoteNotifications() }
        #endif
    }

    func unregisterForRemoteNotifications() {
        #if canImport(UIKit) && !os(watchOS)
        DispatchQueue.main.async { Self.application?.unregisterForRemoteNotifications() }
        #endif
    }

    func open(_ url: URL) {
        #if canImport(UIKit) && !os(watchOS)
        Task { @MainActor in
            // A tap that launches the app comes before it is on screen, and the system
            // opens nothing for an app that is not.
            for _ in 0..<100 {
                guard let application = Self.application else { return }
                if application.applicationState == .active {
                    Self.open(url, with: application)
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        #endif
    }

    func isOpen() async -> Bool {
        #if canImport(UIKit) && !os(watchOS)
        return await MainActor.run { Self.application.map { $0.applicationState != .background } ?? false }
        #else
        return true
        #endif
    }

    func openSettings() async -> Bool {
        #if canImport(UIKit) && !os(watchOS)
        return await Self.openSettings()
        #else
        return false
        #endif
    }

    func removeDelivered(_ isOurs: @escaping @Sendable ([AnyHashable: Any]) -> Bool) async -> Int {
        let center = UNUserNotificationCenter.current()
        let ids = await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            center.getDeliveredNotifications { delivered in
                done.resume(returning: delivered.filter { isOurs($0.request.content.userInfo) }.map(\.request.identifier))
            }
        }
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        return ids.count
    }

    func setBadge(_ count: Int) async -> Bool {
        if #available(iOS 16, macOS 13, tvOS 16, watchOS 9, *) {
            do {
                try await UNUserNotificationCenter.current().setBadgeCount(count)
                return true
            } catch {
                return false
            }
        }
        #if canImport(UIKit) && !os(watchOS)
        return await MainActor.run {
            guard let application = Self.application else { return false }
            application.applicationIconBadgeNumber = count
            return true
        }
        #else
        return false
        #endif
    }

    func stayAwake(while work: @escaping @Sendable () async -> Void) { stayingAwake(while: work) }

    func forgetConversations() { PushConversation.forget() }

    func redrawWidgets() { SystemWidgets.redraw() }

    func hasNotificationDelegate() async -> Bool {
        #if canImport(UIKit) && !os(watchOS)
        return await MainActor.run { Self.application == nil || UNUserNotificationCenter.current().delegate != nil }
        #else
        return true
        #endif
    }

    var isSandbox: Bool { Self.sandbox }

    var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return version.isEmpty ? "0" : String(version.prefix(PushLimits.appVersion))
    }

    var preferredLanguage: String {
        let language = Locale.preferredLanguages.first ?? "en"
        return String(language.prefix(PushLimits.language))
    }

    // The one that follows the system: `TimeZone.current` may be the one of before.
    var timezone: String { TimeZone.autoupdatingCurrent.identifier }

    func onWake(_ handler: @escaping @Sendable () -> Void) {
        _ = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil) { _ in handler() }
        #if canImport(UIKit) && !os(watchOS)
        // The observer lives as long as the app, like the SDK.
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in handler() }
        #endif
        let monitor = NWPathMonitor()
        let wasOnline = Flag()
        monitor.pathUpdateHandler = { path in
            let isOnline = path.status == .satisfied
            // Only the return of the connection: the first report says what is already known.
            if wasOnline.swap(isOnline) == false, isOnline { handler() }
        }
        monitor.start(queue: DispatchQueue(label: "pushroute.network"))
        Self.monitors.append(monitor)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool?
        func swap(_ new: Bool) -> Bool? {
            lock.lock(); defer { lock.unlock() }
            let old = value
            value = new
            return old
        }
    }

    private final class Monitors: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [NWPathMonitor] = []
        func append(_ monitor: NWPathMonitor) { lock.lock(); all.append(monitor); lock.unlock() }
    }

    private static let monitors = Monitors()

    #if canImport(UIKit) && !os(watchOS)
    /// Looked up by name: the direct call does not compile in code that an
    /// extension links, and this module is also linked by the service extension.
    static var application: UIApplication? {
        guard !Bundle.main.bundlePath.hasSuffix(".appex") else { return nil }
        let selector = NSSelectorFromString("sharedApplication")
        guard UIApplication.responds(to: selector) else { return nil }
        return UIApplication.perform(selector)?.takeUnretainedValue() as? UIApplication
    }

    @MainActor static func openSettings() async -> Bool {
        guard let application else { return false }
        // The app's notification settings from iOS 16; before, the app's settings, which have the switch too.
        let address: String
        if #available(iOS 16, tvOS 16, *) { address = UIApplication.openNotificationSettingsURLString } else { address = UIApplication.openSettingsURLString }
        guard let url = URL(string: address) else { return false }
        return await withCheckedContinuation { done in open(url, with: application) { done.resume(returning: $0) } }
    }

    /// Called by name, with the system's answer: whether it was opened.
    @MainActor private static func open(_ url: URL, with application: UIApplication, answer: @escaping @Sendable (Bool) -> Void) {
        typealias Open = @convention(c) (UIApplication, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard application.responds(to: selector), let method = application.method(for: selector) else { return answer(false) }
        unsafeBitCast(method, to: Open.self)(application, selector, url as NSURL, NSDictionary(), { answer($0) })
    }

    /// Called by name for the same reason.
    @MainActor private static func open(_ url: URL, with application: UIApplication) {
        typealias Open = @convention(c) (UIApplication, Selector, NSURL, NSDictionary, UnsafeRawPointer?) -> Void
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard application.responds(to: selector), let method = application.method(for: selector) else { return }
        unsafeBitCast(method, to: Open.self)(application, selector, url as NSURL, NSDictionary(), nil)
    }
    #endif

    private static let sandbox: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        // A build from the App Store or TestFlight has no profile inside, and is production.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        return isDevelopmentProfile(String(decoding: data, as: UTF8.self))
        #endif
    }()
}

/// Runs `work`, and asks the system not to suspend this process, the app or its
/// extension, before it ends or `limit` passes. The system may still say no.
func stayingAwake(upTo limit: TimeInterval = 20, while work: @escaping @Sendable () async -> Void) {
    let done = DispatchSemaphore(value: 0)
    Task {
        await work()
        done.signal()
    }
    #if !os(macOS)
    ProcessInfo.processInfo.performExpiringActivity(withReason: "pushroute") { isExpired in
        // It holds while this block runs. It is called again, on another thread, when the time is up.
        if isExpired { done.signal() } else { _ = done.wait(timeout: .now() + limit) }
    }
    #endif
}

/// Whether a provisioning profile, read as text, is for Apple's sandbox.
func isDevelopmentProfile(_ profile: String) -> Bool {
    guard let key = profile.range(of: "<key>aps-environment</key>"),
          let open = profile.range(of: "<string>", range: key.upperBound..<profile.endIndex),
          let close = profile.range(of: "</string>", range: open.upperBound..<profile.endIndex) else { return false }
    return profile[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines) == "development"
}
