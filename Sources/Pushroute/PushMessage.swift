import Foundation

/// A button of a notification.
public struct PushButton: Equatable, Sendable {
    /// The id the message gives it, as reported when it is pressed.
    public let id: String
    /// What it says.
    public let text: String
    /// Where it leads. A button with one opens the app; one without only tells the app that it was pressed.
    public let url: URL?
    /// It asks for a text, which comes in `PushClickEvent.replyText`.
    public let isReply: Bool
    /// What the empty text of a reply shows.
    public let placeholder: String?
    /// Shown in red.
    public let isDestructive: Bool
    /// The name of an SF Symbol.
    public let icon: String?

    init(
        id: String, text: String, url: URL? = nil, isReply: Bool = false, placeholder: String? = nil, isDestructive: Bool = false,
        icon: String? = nil
    ) {
        (self.id, self.text, self.url) = (id, text, url)
        (self.isReply, self.placeholder, self.isDestructive, self.icon) = (isReply, placeholder, isDestructive, icon)
    }
}

/// What a notification of the platform says, and what it carries for the app under the key `push`.
/// Keys this version does not know are ignored, and a value of the wrong type
/// counts as missing.
public struct PushMessage: Equatable, Sendable {
    /// The id of the message on the platform.
    public let id: String
    /// The title, as the message says it: a text that it names in the app is looked up in the language of the phone. Nil in
    /// a silent message, as all that shows. What `willDeliver` of the service extension changes is not here.
    public let title: String?
    /// The text, as `title`.
    public let body: String?
    /// The line below the title, as `title`.
    public let subtitle: String?
    /// `"default"`, the name of a sound of the app, or `"none"` for a message that shows and makes no sound.
    public let sound: String?
    /// The number that the message puts on the icon of the app; 0 takes it away.
    public let badge: Int?
    /// A later message with the same one takes the place of this one: the id of the message when the sender gave no
    /// other. The system says it only with the notification, so it is nil in a silent message and in one read with `init(userInfo:)`.
    public private(set) var collapseId: String?
    /// This device was picked to confirm the arrival.
    public let receipt: Bool
    /// The address the message leads to, if it has one. Never `http` and the other schemes the platform refuses.
    public let url: URL?
    /// The key-value pairs the sender attached, for the app.
    public let data: [String: String]
    /// The picture shown inside the notification, by the service extension.
    public let image: URL?
    /// Played inside the notification, instead of `image`, when it can be fetched in time.
    public let video: URL?
    /// The same, for a sound.
    public let audio: URL?
    /// Up to 3 buttons.
    public let buttons: [PushButton]
    /// The thread the system groups the notification in.
    public let group: String?
    /// The Android channel. Carried for completeness; iOS has no use for it.
    public let channel: String?
    /// 2 to 5 pictures to go through inside the notification, or none. `PushNotificationContentExtension` shows them.
    public let carousel: [PushPicture]
    /// Who writes, in a message of a chat.
    public let conversation: PushConversation?

    /// Nil for a notification that is not of this platform.
    public init?(userInfo: [AnyHashable: Any]) {
        let fields: [String: Any]
        if let object = userInfo["push"] as? [String: Any] {
            fields = object
        } else if let text = userInfo["push"] as? String, text.utf8.count <= Self.maxPayload,
                  let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            // The form of a data message: the object as JSON text.
            fields = object
        } else {
            return nil
        }
        // The id becomes part of an address, so nothing else is taken.
        guard let id = fields["id"] as? String, PushLimits.isId(id) else { return nil }
        self.id = id
        let aps = userInfo["aps"] as? [String: Any]
        title = PushTexts.said("title", in: userInfo)
        body = PushTexts.said("body", in: userInfo)
        subtitle = PushTexts.said("subtitle", in: userInfo)
        let named = aps?["sound"] as? String ?? (aps?["sound"] as? [String: Any])?["name"] as? String
        sound = named ?? (aps?["alert"] == nil ? nil : "none")
        badge = (aps?["badge"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        receipt = Self.isTrue(fields["receipt"])
        url = Self.link(fields["url"])
        data = (fields["data"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        image = Self.file(fields["image"])
        video = Self.file(fields["video"])
        audio = Self.file(fields["audio"])
        var seen = Set<String>()
        buttons = (fields["buttons"] as? [Any] ?? []).compactMap { entry -> PushButton? in
            guard let button = entry as? [String: Any], let id = button["id"] as? String, PushLimits.isId(id),
                  let text = button["text"] as? String, !text.isEmpty, seen.insert(id).inserted else { return nil }
            return PushButton(
                id: id, text: Self.clipped(text, 256), url: Self.link(button["url"]), isReply: Self.isTrue(button["reply"]),
                placeholder: (button["placeholder"] as? String).map { Self.clipped($0, 256) }, isDestructive: Self.isTrue(button["destructive"]),
                icon: (button["icon"] as? String).flatMap { PushLimits.isIconName($0) ? $0 : nil })
        }.prefix(3).map { $0 }
        group = fields["group"] as? String
        channel = fields["channel"] as? String
        carousel = PushPicture.all(fields["carousel"])
        conversation = PushConversation(fields["conversation"])
    }

    /// With the id the system has for the notification, which is what a later one replaces it by.
    init?(userInfo: [AnyHashable: Any], identifier: String?) {
        self.init(userInfo: userInfo)
        collapseId = identifier?.isEmpty == false ? identifier : nil
    }

    /// Apple carries 4 KB: far more than that is no message.
    private static let maxPayload = 64 * 1024

    /// The system shows much less than this. By scalars: one character may hide a million of them.
    static func clipped(_ text: String, _ limit: Int) -> String {
        guard let end = text.unicodeScalars.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) else { return text }
        return String(text.unicodeScalars[..<end])
    }

    /// Only the JSON `true`: a 1 or a "true" is not an order to call the server.
    static func isTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    /// An address to open. The server refuses the same schemes; a notification may
    /// come from elsewhere, so they are refused here too.
    static func link(_ value: Any?) -> URL? {
        guard let text = value as? String, text.utf8.count <= 2048,
              // Newer systems would mend a text with spaces instead of refusing it.
              !text.unicodeScalars.contains(where: { notInAddresses.contains($0) }),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
              !refusedSchemes.contains(scheme) else { return nil }
        return url
    }

    private static let notInAddresses = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
    private static let refusedSchemes: Set<String> = ["http", "javascript", "data", "file", "content", "intent", "blob", "about"]

    /// Something the extension fetches: only over https.
    static func file(_ value: Any?) -> URL? {
        link(value).flatMap { $0.scheme?.lowercased() == "https" && $0.host?.isEmpty == false ? $0 : nil }
    }

    /// What to show inside the notification, the best first.
    var media: [(kind: MediaKind, url: URL)] {
        let first = video.map { (MediaKind.video, $0) } ?? audio.map { (MediaKind.audio, $0) }
        return [first, image.map { (MediaKind.image, $0) }].compactMap { $0 }
    }
}

/// A notification was tapped, or one of its buttons was.
public struct PushClickEvent: Equatable, Sendable {
    /// The message of the notification.
    public let message: PushMessage
    /// Nil when the notification itself was tapped.
    public let buttonId: String?
    /// The text the person wrote, for a button with `isReply`. It is given to the app
    /// and to nobody else: the SDK does not send it, keep it or log it.
    public let replyText: String?
    /// The picture of the carousel that was tapped. Nil when it was the notification itself, or a button.
    public let picture: PushPicture?
    /// Where to go: the message's address, or the one of the button or the picture that was pressed.
    /// Nil for a button without one, which does not open the app.
    public let url: URL?

    /// The id of the message.
    public var messageId: String { message.id }
    /// What the sender attached.
    public var data: [String: String] { message.data }
    /// The button that was pressed. Nil when the notification itself was tapped, and
    /// for an action of a category of the app's own.
    public var button: PushButton? { message.buttons.first { $0.id == buttonId } }

    init(message: PushMessage, buttonId: String?, replyText: String? = nil, picture: PushPicture? = nil) {
        (self.message, self.buttonId, self.replyText, self.picture) = (message, buttonId, replyText, picture)
        let pressed = message.buttons.first { $0.id == buttonId }
        url = pressed == nil ? picture?.url ?? message.url : pressed?.url
    }
}

/// A notification arrived with the app on screen. It shows unless the handler calls `suppress()`.
public final class PushForegroundEvent: @unchecked Sendable {
    /// The message of the notification.
    public let message: PushMessage
    private let lock = NSLock()
    private var shows = true

    init(message: PushMessage) { self.message = message }

    /// The id of the message.
    public var messageId: String { message.id }
    /// What the sender attached.
    public var data: [String: String] { message.data }

    /// Shows the notification as the system would. This is what happens with no handler.
    public func display() { set(true) }

    /// Keeps the notification off the screen: the app shows the news its own way.
    public func suppress() { set(false) }

    var isDisplayed: Bool { lock.lock(); defer { lock.unlock() }; return shows }

    private func set(_ value: Bool) { lock.lock(); shows = value; lock.unlock() }
}
