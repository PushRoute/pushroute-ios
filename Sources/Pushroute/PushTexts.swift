import Foundation
import UserNotifications

/// What a message says itself in the place of a text that it names in the app: the title, the subtitle or the body.
/// The system shows the key when the app does not have the text.
struct PushTexts: Equatable, Sendable {
    struct Text: Equatable, Sendable {
        let key: String
        let instead: String
    }
    var title: Text?
    var subtitle: Text?
    var body: Text?

    init(userInfo: [AnyHashable: Any]) {
        let alert = (userInfo["aps"] as? [String: Any])?["alert"] as? [String: Any]
        let texts = (userInfo["push"] as? [String: Any])?["texts"] as? [String: Any]
        func text(_ name: String, _ key: String) -> Text? {
            guard let key = alert?[key] as? String, let instead = texts?[name] as? String else { return nil }
            return Text(key: key, instead: instead)
        }
        title = text("title", "title-loc-key")
        subtitle = text("subtitle", "subtitle-loc-key")
        body = text("body", "loc-key")
    }

    private static let keys = [
        "title": ("title-loc-key", "title-loc-args"), "subtitle": ("subtitle-loc-key", "subtitle-loc-args"), "body": ("loc-key", "loc-args"),
    ]

    /// What the message says in one of its three places, or nil: the text of the app that it names, with its values,
    /// or else its own. `find` answers the text of the app for a key.
    static func said(_ name: String, in userInfo: [AnyHashable: Any], find: (String) -> String? = PushTexts.ofTheApp) -> String? {
        let whole = (userInfo["aps"] as? [String: Any])?["alert"]
        // The short form of Apple: the alert is the text.
        guard let alert = whole as? [String: Any] else { return name == "body" ? filled(whole as? String) : nil }
        if let (key, args) = keys[name], let key = alert[key] as? String, let text = find(key) {
            return filled(put(alert[args] as? [String] ?? [], in: text))
        }
        let texts = (userInfo["push"] as? [String: Any])?["texts"] as? [String: Any]
        return filled(alert[name] as? String ?? texts?[name] as? String)
    }

    private static func filled(_ text: String?) -> String? { text?.isEmpty == false ? text : nil }

    static func ofTheApp(_ key: String) -> String? {
        // Bundle answers the key itself when it has no text, unless it is told what to say then.
        let none = "\u{0}"
        let text = Bundle.main.localizedString(forKey: key, value: none, table: nil)
        return text == none ? nil : text
    }

    /// The values in the places of the text, `%@` in order and `%2$@` by number. Not with String(format:), which would
    /// read memory that is not there when the message brings fewer values than the text has places.
    static func put(_ values: [String], in text: String) -> String {
        guard let places = try? NSRegularExpression(pattern: "%(?:([0-9]{1,2})\\$)?@|%%") else { return text }
        let whole = text as NSString
        var (made, from, next) = ("", 0, 0)
        for place in places.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            made += whole.substring(with: NSRange(location: from, length: place.range.location - from))
            from = NSMaxRange(place.range)
            if whole.substring(with: place.range) == "%%" { made += "%"; continue }
            let number = place.range(at: 1)
            let at = number.location == NSNotFound ? next : (Int(whole.substring(with: number)) ?? 0) - 1
            if number.location == NSNotFound { next += 1 }
            if values.indices.contains(at) { made += values[at] }
        }
        return made + whole.substring(from: from)
    }

    /// Only where the system found nothing.
    func put(on content: UNMutableNotificationContent) {
        if let title, Self.missing(content.title, title) { content.title = title.instead }
        if let subtitle, Self.missing(content.subtitle, subtitle) { content.subtitle = subtitle.instead }
        if let body, Self.missing(content.body, body) { content.body = body.instead }
    }

    private static func missing(_ shown: String, _ text: Text) -> Bool { shown.isEmpty || shown == text.key }
}
