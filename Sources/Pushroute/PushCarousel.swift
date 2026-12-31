import Foundation
import Security

/// One of the pictures that a person goes through inside a notification, without opening the app.
public struct PushPicture: Equatable, Sendable {
    /// Its address. Always `https`.
    public let image: URL
    /// What goes under it.
    public let title: String?
    /// What a tap on it opens. Nil: what the message opens.
    public let url: URL?

    init(image: URL, title: String? = nil, url: URL? = nil) { (self.image, self.title, self.url) = (image, title, url) }

    /// The keys are `image`, `title` and `url`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["image": image.absoluteString]
        fields["title"] = title
        fields["url"] = url?.absoluteString
        return fields
    }

    /// As they come. Fewer than two are no carousel.
    static func all(_ value: Any?) -> [PushPicture] {
        let pictures = (value as? [Any] ?? []).prefix(limit).compactMap { entry -> PushPicture? in
            guard let one = entry as? [String: Any], let image = PushMessage.file(one["image"]) else { return nil }
            return PushPicture(
                image: image, title: (one["title"] as? String).flatMap { $0.isEmpty ? nil : PushMessage.clipped($0, 256) }, url: PushMessage.link(one["url"]))
        }
        return pictures.count < 2 ? [] : pictures
    }

    private static let limit = 5
}

/// The picture that was tapped. The system tells the app that the notification was, and nothing more, so the content
/// extension leaves it where the app can read it.
struct PictureChoice: Codable, Equatable, Sendable {
    var message: String
    var index: Int
    var at: TimeInterval

    /// Of a tap that never reached the app, as when the phone was not unlocked. The next one is another.
    static let life: TimeInterval = 600
}

protocol PictureChoiceStore: Sendable {
    func save(_ choice: PictureChoice)
    /// Reads it and takes it away.
    func take() -> PictureChoice?
}

extension PictureChoiceStore {
    func picture(of message: PushMessage, now: Date) -> PushPicture? {
        guard let choice = take(), choice.message == message.id, message.carousel.indices.contains(choice.index),
              abs(now.timeIntervalSince1970 - choice.at) < PictureChoice.life else { return nil }
        return message.carousel[choice.index]
    }
}

/// In the keychain, which the extensions share with the app already.
struct KeychainChoiceStore: PictureChoiceStore {
    let accessGroup: String?

    private var item: [CFString: Any] {
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "pushroute.sdk", kSecAttrAccount: "carousel",
        ]
        if let accessGroup { item[kSecAttrAccessGroup] = accessGroup }
        return item
    }

    func save(_ choice: PictureChoice) {
        guard let data = try? JSONEncoder().encode(choice) else { return }
        SecItemDelete(item as CFDictionary)
        let new = item.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        _ = SecItemAdd(new as CFDictionary, nil)
    }

    func take() -> PictureChoice? {
        var found: CFTypeRef?
        let query = item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
        SecItemDelete(item as CFDictionary)
        return (found as? Data).flatMap { try? JSONDecoder().decode(PictureChoice.self, from: $0) }
    }
}

/// The extension of the app that draws the carousel.
enum CarouselExtension {
    /// The category that its `Info.plist` names.
    static let category = "push.carousel"

    /// Looked for next to this extension: without it, a category that nobody draws would take the buttons away.
    static var isInstalled: Bool { isInstalled(in: Bundle.main.bundleURL.deletingLastPathComponent()) }

    static func isInstalled(in folder: URL) -> Bool {
        let bundles = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return bundles.contains { bundle in
            guard bundle.pathExtension == "appex", let data = try? Data(contentsOf: bundle.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let point = info["NSExtension"] as? [String: Any],
                  point["NSExtensionPointIdentifier"] as? String == "com.apple.usernotifications.content-extension" else { return false }
            let named = (point["NSExtensionAttributes"] as? [String: Any])?["UNNotificationExtensionCategory"]
            return named as? String == category || (named as? [String])?.contains(category) == true
        }
    }
}
