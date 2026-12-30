import Foundation
import UserNotifications

/// What the service extension does with one notification, apart from the
/// system's own objects so it can be tested.
struct ServiceExtensionWorker: Sendable {
    var secrets: any PushSecretStore
    var transport: any PushTransport
    var download: @Sendable (URL, MediaKind) async -> MediaFile?
    /// For everything that is fetched. The system gives about 30 seconds, and
    /// with no answer by then it shows the notification as it came.
    var mediaTime: TimeInterval = 25
    var log = PushLogger()

    /// Only the devices the server picked answer: all of them at once would be a load of its own.
    @discardableResult
    func confirm(_ message: PushMessage) async -> Bool {
        guard message.receipt else { return false }
        let found: Installation?
        do { found = try secrets.load() } catch {
            log.log(.warning, "the extension cannot use the keychain now: the arrival is not confirmed")
            return false
        }
        guard let installation = found else {
            // What makes every arrival go unconfirmed, and nothing else says so.
            log.log(.error, "the extension finds nothing of the app in the keychain: open the app once, and give the app and the "
                + "extension the same Keychain Sharing group, first in both, or the same keychainAccessGroup")
            return false
        }
        var server = PushServer(installation: installation, transport: transport)
        server.timeout = 10
        if case .success = await server.send("POST", ["messages", message.id, "received"]) { return true }
        return false
    }

    /// Leaves in `found` the best that could be had: the video or the sound, or
    /// else the image. Both start at once, so the image is there when the first fails or
    /// the time ends.
    func fetchMedia(_ message: PushMessage, into found: FoundMedia) async {
        enum Event { case ended(Int), timeUp }
        let wanted = message.media
        guard !wanted.isEmpty else { return }
        let (fetch, limit) = (download, mediaTime)
        await withTaskGroup(of: Event.self) { group in
            for (rank, item) in wanted.enumerated() {
                group.addTask {
                    if let file = await fetch(item.url, item.kind) { found.add(file, rank: rank) }
                    return .ended(rank)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                return .timeUp
            }
            var waiting = Set(wanted.indices)
            for await event in group {
                guard case let .ended(rank) = event else { break }
                waiting.remove(rank)
                // Nothing better can still come.
                guard let best = waiting.min(), best < found.best ?? .max else { break }
            }
            group.cancelAll()
        }
    }
}

/// The base class of the app's notification service extension. It confirms
/// the arrival to the server when the notification asks for it, attaches the
/// video, the sound or the image, and makes the buttons show.
///
///     final class NotificationService: PushNotificationServiceExtension {}
///
/// The extension reads the installation the app left in the keychain, so both
/// targets need the same keychain group first in their entitlements.
open class PushNotificationServiceExtension: UNNotificationServiceExtension {
    /// A keychain group shared with the app, with its team prefix, when it is
    /// not the first of the entitlements. The same given to `Push.initialize`.
    open var keychainAccessGroup: String? { nil }

    /// The title of the button that sends a reply, next to the text. By default
    /// "Send" in the first language of the system that the SDK knows.
    open var replySendTitle: String { SendTitle.current }

    /// What it works with. Tests replace it.
    struct Parts {
        var worker: ServiceExtensionWorker
        var categories: any CategoryStore
        var sweep: @Sendable () -> Void
        var stayAwake: (@escaping @Sendable () async -> Void) -> Void
    }

    func makeParts() -> Parts {
        let downloader = MediaDownloader()
        return Parts(
            worker: ServiceExtensionWorker(
                secrets: KeychainSecretStore(accessGroup: keychainAccessGroup), transport: URLSessionTransport(),
                download: { await downloader.fetch($0, $1) }),
            categories: SystemCategories(), sweep: { downloader.sweep() }, stayAwake: { stayingAwake(while: $0) })
    }

    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var message: PushMessage?
    private var category: String?
    private var found = FoundMedia()
    private var work: Task<Void, Never>?

    /// A subclass may change the notification here, last of all. It is called once, also
    /// when the time ran out: then at once, with what there was, and it must return quickly.
    open func willDeliver(_ content: UNMutableNotificationContent, message: PushMessage?) {}

    override open func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let received = PushMessage(userInfo: request.content.userInfo)
        let copy = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        let media = FoundMedia()
        lock.lock()
        (deliver, content, message, category, found) = (contentHandler, copy, received, nil, media)
        lock.unlock()
        guard let received else {
            finish()
            return
        }

        let parts = makeParts()
        let worker = parts.worker
        // On its own: showing the notification does not wait for it, nor does it
        // depend on the media.
        if received.receipt { parts.stayAwake { await worker.confirm(received) } }
        // Only what may cross to the task: the category is made there.
        let (sweep, categories, sendTitle, owner) = (parts.sweep, parts.categories, replySendTitle, Owner(self))
        let task = Task {
            sweep()
            async let fetched: Void = worker.fetchMedia(received, into: media)
            if let buttons = received.notificationCategory(sendTitle: sendTitle) {
                await ButtonCategories.shared.register(buttons, in: categories)
                owner.value?.registered(buttons.identifier)
            }
            await fetched
            owner.value?.finish()
        }
        lock.lock()
        work = task
        lock.unlock()
    }

    /// Out of time: the notification shows with what there is.
    override open func serviceExtensionTimeWillExpire() {
        finish()
        lock.lock()
        let task = work
        lock.unlock()
        task?.cancel()
    }

    /// The extension, for its task. Its state is read and written under `lock` only, from any thread.
    private struct Owner: @unchecked Sendable {
        weak var value: PushNotificationServiceExtension?
        init(_ value: PushNotificationServiceExtension) { self.value = value }
    }

    private func registered(_ identifier: String) {
        lock.lock()
        category = identifier
        lock.unlock()
    }

    /// Hands the notification to the system, once.
    private func finish() {
        lock.lock()
        let (handler, ready, known, buttons, media) = (deliver, content, message, category, found)
        (deliver, content) = (nil, nil)
        lock.unlock()
        guard let handler, let ready else { return }
        if let attachment = media.take() { ready.attachments = [attachment] }
        if let buttons { ready.categoryIdentifier = buttons }
        willDeliver(ready, message: known)
        handler(ready)
    }
}
