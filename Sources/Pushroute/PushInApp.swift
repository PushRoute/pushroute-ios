import Foundation

/// A message shown inside the app, as the app sees it.
public struct PushInAppMessage: Equatable, Sendable {
    /// How it is drawn.
    public enum Form: String, Codable, Sendable {
        /// At one edge of the screen: the app goes on behind it.
        case banner
        /// In the centre, over the app.
        case card
        /// The whole screen.
        case full
    }

    /// The id the console gives it.
    public let id: String
    /// How it is drawn.
    public let form: Form
    /// The title, never empty but when it `asksForReview`.
    public let title: String
    /// The text under the title. It may be empty.
    public let body: String
    /// The buttons, in order. Each one closes the message.
    public let buttons: [PushInAppButton]
    /// The event it was waiting for, given to `Push.InApp.trigger`. Nil: it shows when the app opens.
    public let event: String?
    /// Somebody tries it on this phone, from the console.
    public let isTest: Bool
    /// Nothing of ours shows: Apple is asked for its window to review the app, and decides whether it does. Then there are
    /// no texts nor buttons, and `form` is `.card`.
    public let asksForReview: Bool
}

/// A button of a message inside the app.
public struct PushInAppButton: Codable, Equatable, Sendable {
    /// What the SDK does when it is pressed, unless the app prevents it.
    public enum Action: String, Codable, Sendable {
        /// Only closes the message, as every button does.
        case close
        /// Opens `url`.
        case link
        /// Shows the system's question about notifications.
        case permission
    }

    /// The id the console gives it, as reported to the server.
    public let id: String
    /// What it says.
    public let text: String
    /// What it does.
    public let action: Action
    /// Where it leads, for `.link`.
    public let url: URL?
    /// It asks Apple for its window to review the app, which may not show. Then `action` is `.close`.
    public var asksForReview: Bool { review == true }
    /// Nil in what an earlier version kept.
    var review: Bool?
}

/// A button of a message inside the app was pressed. The message closes, and the SDK does what
/// the button says unless the handler calls `preventDefault()` before it returns.
public final class PushInAppButtonEvent: @unchecked Sendable {
    /// The message whose button it was.
    public let message: PushInAppMessage
    /// The button that was pressed.
    public let button: PushInAppButton
    private let lock = NSLock()
    private var prevented = false

    init(message: PushInAppMessage, button: PushInAppButton) { (self.message, self.button) = (message, button) }

    /// The app does what the button says, in its own way: the SDK opens no link and asks for nothing.
    public func preventDefault() { lock.lock(); prevented = true; lock.unlock() }

    var isPrevented: Bool { lock.lock(); defer { lock.unlock() }; return prevented }
}

extension Push {
    /// Messages shown inside the app, also to who did not allow notifications. They are written in
    /// the console of the platform, which decides who gets each one; the SDK draws them.
    ///
    /// With nothing called here, the ones for "the app opened" show by themselves.
    @MainActor public enum InApp {
        /// Says that something happened, for the messages that wait for it. The name stays on the
        /// phone: nothing is sent.
        /// - Parameter event: 1 to 64 characters of `A-Z a-z 0-9 _ -`, as written in the console.
        public static func trigger(_ event: String) { core.inApp.trigger(event) }

        /// Holds the messages back, as during a video or a payment. The ones that come up
        /// meanwhile wait for `resume()`; the one on the screen stays.
        public static func pause() { core.inApp.pause() }

        /// Lets the messages show again, starting with those that waited.
        public static func resume() { core.inApp.resume() }

        /// Whether `pause()` holds the messages back.
        public static var isPaused: Bool { core.inApp.isPaused }

        /// Asked before each message. False holds it back: it does not count as shown, and may come
        /// up again the next time that what it waits for happens. Nil takes the handler away.
        public static func shouldShow(_ handler: (@MainActor (PushInAppMessage) -> Bool)?) { core.inApp.shouldShow = handler }

        /// A button was pressed. Call `preventDefault()` on the event to do what it says yourself.
        @discardableResult
        public static func onButton(_ handler: @escaping @MainActor (PushInAppButtonEvent) -> Void) -> PushObservation {
            core.inApp.onButton(handler)
        }

        /// Takes away the message on the screen, if there is one. It counts as closed.
        public static func dismiss() { core.inApp.dismiss() }

        /// Asks the server now for the messages of this device, instead of once in an hour at most.
        /// For a menu of the developers: the SDK does it by itself.
        public static func refresh() { core.refreshInApp() }
    }
}
