import Foundation
import ImageIO
import Intents
import UniformTypeIdentifiers
import UserNotifications

/// The conversation that a message is a part of, and who wrote it.
public struct PushConversation: Equatable, Sendable {
    /// Who wrote a message.
    public struct Sender: Equatable, Sendable {
        /// The id that your backend gives them.
        public let id: String
        /// Their name.
        public let name: String
        /// Their photo. Always `https`.
        public let image: URL?
    }

    /// The id that your backend gives it.
    public let id: String
    /// The name of a group.
    public let title: String?
    /// More than two people are in it.
    public let isGroup: Bool
    /// Who wrote this message.
    public let sender: Sender

    /// The keys are `id`, `title`, `isGroup` and `sender`, with `id`, `name` and `image`.
    public var dictionary: [String: Any] {
        var person: [String: Any] = ["id": sender.id, "name": sender.name]
        person["image"] = sender.image?.absoluteString
        var fields: [String: Any] = ["id": id, "isGroup": isGroup, "sender": person]
        fields["title"] = title
        return fields
    }

    /// As it comes. Nil when it does not say which one it is, or who writes.
    init?(_ value: Any?) {
        func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : PushMessage.clipped($0, 256) } }
        guard let fields = value as? [String: Any], let id = text(fields["id"]), let person = fields["sender"] as? [String: Any],
              let who = text(person["id"]), let name = text(person["name"]) else { return nil }
        (self.id, title, isGroup) = (id, text(fields["title"]), PushMessage.isTrue(fields["isGroup"]))
        sender = Sender(id: who, name: name, image: PushMessage.file(person["image"]))
    }

    /// The one under which the system keeps what the SDK told it, to be able to take it back.
    static let donations = "pushroute.conversations"

    /// What tells the system who writes. `face`: the photo, already small.
    func intent(text: String, face: Data?) -> INSendMessageIntent {
        let photo = face.map { INImage(imageData: $0) }
        let person = INPerson(
            personHandle: INPersonHandle(value: sender.id, type: .unknown), nameComponents: nil, displayName: sender.name, image: photo,
            contactIdentifier: nil, customIdentifier: sender.id)
        let group = isGroup ? title.map { INSpeakableString(spokenPhrase: $0) } : nil
        let intent = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: text, speakableGroupName: group,
            conversationIdentifier: id, serviceName: nil, sender: person, attachments: nil)
        // A group shows a picture of its own, and none is known.
        #if !os(macOS)
        if group != nil, let photo { intent.setImage(photo, forParameterNamed: \.speakableGroupName) }
        #endif
        return intent
    }

    /// So that the system knows the person: a Focus may let them through, and the share sheet suggest them.
    static func donate(_ intent: INSendMessageIntent) async {
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.groupIdentifier = donations
        try? await interaction.donate()
    }

    /// The system forgets the people of every conversation that the SDK told it about.
    static func forget() { INInteraction.delete(with: donations) { _ in } }

    /// As it came when the system does not take it, as in an app without the capability.
    static func put(_ intent: INSendMessageIntent, on content: UNNotificationContent) -> UNNotificationContent {
        (try? content.updating(from: intent)) ?? content
    }

    /// The photo as small as the system shows it. The extension has little memory, and this one may be anything.
    static func face(_ file: URL, side: Int = 256) -> Data? {
        let data = NSMutableData()
        guard let picture = InAppPicture(file, side: side),
              let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, picture.image, nil)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }
}
