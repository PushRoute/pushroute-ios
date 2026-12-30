import Foundation
@preconcurrency import UserNotifications

/// The buttons of a message as the system wants them: a category, known before the notification shows.
extension PushMessage {
    static let categoryPrefix = "push.buttons."

    /// The name of the category that shows these buttons. The same buttons always give the same one.
    /// - Parameter sendTitle: see `PushNotificationServiceExtension.replySendTitle`.
    func buttonCategory(sendTitle: String) -> String? {
        guard !buttons.isEmpty else { return nil }
        // Everything that changes how they show or what they do.
        let text = buttons.map { button in
            [
                button.id, button.text, button.url == nil ? "" : "opens", button.isDestructive ? "destructive" : "",
                button.icon ?? "", button.isReply ? "reply" : "", button.isReply ? button.placeholder ?? "" : "",
                button.isReply ? sendTitle : "",
            ].joined(separator: "\u{1F}")
        }.joined(separator: "\u{1E}")
        let hash = text.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
        return Self.categoryPrefix + String(hash, radix: 16)
    }

    func notificationCategory(sendTitle: String) -> UNNotificationCategory? {
        guard let identifier = buttonCategory(sendTitle: sendTitle) else { return nil }
        return UNNotificationCategory(
            identifier: identifier, actions: buttons.map { $0.action(sendTitle: sendTitle) }, intentIdentifiers: [], options: [])
    }
}

extension PushButton {
    func action(sendTitle: String) -> UNNotificationAction {
        var options: UNNotificationActionOptions = []
        // One that only records an answer leaves the person where they are.
        if url != nil { options.insert(.foreground) }
        if isDestructive { options.insert(.destructive) }
        let symbol = icon.map { UNNotificationActionIcon(systemImageName: $0) }
        guard isReply else { return UNNotificationAction(identifier: id, title: text, options: options, icon: symbol) }
        return UNTextInputNotificationAction(
            identifier: id, title: text, options: options, icon: symbol, textInputButtonTitle: sendTitle,
            textInputPlaceholder: placeholder ?? "")
    }
}

/// The categories of the app. Tests replace it.
protocol CategoryStore: Sendable {
    func all() async -> Set<UNNotificationCategory>
    /// Replaces every one.
    func set(_ categories: Set<UNNotificationCategory>)
    /// Those of the notifications on screen, the newest first.
    func inUse() async -> [String]
}

struct SystemCategories: CategoryStore {
    func all() async -> Set<UNNotificationCategory> { await UNUserNotificationCenter.current().notificationCategories() }
    func set(_ categories: Set<UNNotificationCategory>) { UNUserNotificationCenter.current().setNotificationCategories(categories) }
    func inUse() async -> [String] {
        await UNUserNotificationCenter.current().deliveredNotifications().sorted { $0.date > $1.date }
            .map(\.request.content.categoryIdentifier)
    }
}

/// Adds the categories of the messages to those of the app, one at a time: the
/// system only replaces them all, and one extension may have several notifications in hand.
actor ButtonCategories {
    static let shared = ButtonCategories()
    /// How many of ours are kept.
    static let limit = 40

    private var last: Task<Void, Never>?
    /// Registered by this process, the newest first. Their notifications may not be on screen yet.
    private var recent: [String] = []

    nonisolated func register(_ category: UNNotificationCategory, in store: any CategoryStore) async {
        await register(Frozen(category: category), in: store)
    }

    /// A category is never changed after it is made, so it may cross to the actor.
    private struct Frozen: @unchecked Sendable { let category: UNNotificationCategory }

    private func register(_ frozen: Frozen, in store: any CategoryStore) async {
        let before = last
        let task = Task {
            await before?.value
            await self.add(frozen.category, store)
        }
        last = task
        await task.value
    }

    private func add(_ category: UNNotificationCategory, _ store: any CategoryStore) async {
        recent = Array(([category.identifier] + recent.filter { $0 != category.identifier }).prefix(10))
        var categories = await store.all()
        guard !categories.contains(where: { $0.identifier == category.identifier }) else { return }
        let ours = categories.filter { $0.identifier.hasPrefix(PushMessage.categoryPrefix) }
        if ours.count >= Self.limit {
            // Those of old notifications go. Taking one that is on screen away takes its buttons away.
            let used = await store.inUse()
            var kept = Set<String>()
            for name in recent + used where kept.count < Self.limit - 1 && name != category.identifier { kept.insert(name) }
            categories.subtract(ours.filter { !kept.contains($0.identifier) })
        }
        categories.insert(category)
        store.set(categories)
        // Setting them is not immediate; reading them back waits until it is done.
        _ = await store.all()
    }
}

/// "Send", for the button next to the text of a reply, in the language of the system.
enum SendTitle {
    static var current: String { text(for: Locale.preferredLanguages) }

    static func text(for languages: [String]) -> String {
        for language in languages {
            let parts = language.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            guard let code = parts.first?.lowercased() else { continue }
            if code == "zh" {
                let isTraditional = parts.contains("Hant") || (!parts.contains("Hans") && !Set(parts).isDisjoint(with: ["TW", "HK", "MO"]))
                return isTraditional ? "傳送" : "发送"
            }
            if let text = texts[code] { return text }
        }
        return "Send"
    }

    private static let texts = [
        "ar": "إرسال", "ca": "Envia", "cs": "Odeslat", "da": "Send", "de": "Senden", "el": "Αποστολή", "en": "Send",
        "es": "Enviar", "fi": "Lähetä", "fr": "Envoyer", "he": "שלח", "hi": "भेजें", "hr": "Pošalji", "hu": "Küldés",
        "id": "Kirim", "it": "Invia", "ja": "送信", "ko": "보내기", "ms": "Hantar", "nb": "Send", "nl": "Stuur", "no": "Send",
        "pl": "Wyślij", "pt": "Enviar", "ro": "Trimite", "ru": "Отправить", "sk": "Odoslať", "sv": "Skicka", "th": "ส่ง",
        "tr": "Gönder", "uk": "Надіслати", "vi": "Gửi",
    ]
}
