import Foundation

// What makes the SDK easy to call from Objective-C and from the bridges of React Native and Flutter:
// plain dictionaries that `JSONSerialization` takes, and completion handlers next to the `async` calls.
// The dictionaries use the names of the Swift properties, leave out what is nil, and never change a key.

extension PushTagValue {
    /// From what a bridge gives: a text, a number, a boolean, a list of texts or a date. Nil for anything else.
    public init?(any value: Any) {
        switch value {
        case let value as PushTagValue: self = value
        case let number as NSNumber:
            // A boolean that came from JSON or from Objective-C is an NSNumber too.
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let text as String: self = .string(text)
        case let date as Date: self = .number(date.timeIntervalSince1970.rounded())
        case let list as [Any]:
            let texts = list.compactMap { $0 as? String }
            guard texts.count == list.count else { return nil }
            self = .list(texts)
        default: return nil
        }
    }

    /// As JSON has it: a `String`, a `Double`, a `Bool` or a `[String]`.
    public var anyValue: Any {
        switch self {
        case let .string(value): return value
        case let .number(value): return value
        case let .bool(value): return value
        case let .list(value): return value
        }
    }
}

extension PushState {
    /// The state as a dictionary, for a bridge. Keys: `deviceId`, `userId`, `loginStatus`, `tags`, `groups` (sorted),
    /// `language`, `permission`, `isOptedIn`, `isRegistered`, `isTokenRegistered`, `hasPendingChanges`, `isSubscribed`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = [
            "loginStatus": loginStatus.rawValue, "tags": tags.mapValues(\.anyValue), "groups": groups.sorted(), "language": language,
            "permission": permission.rawValue, "isOptedIn": isOptedIn, "isRegistered": isRegistered,
            "isTokenRegistered": isTokenRegistered, "hasPendingChanges": hasPendingChanges, "isSubscribed": isSubscribed,
        ]
        fields["deviceId"] = deviceId
        fields["userId"] = userId
        return fields
    }
}

extension PushButton {
    /// Keys: `id`, `text`, `url`, `isReply`, `placeholder`, `isDestructive`, `icon`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["id": id, "text": text, "isReply": isReply, "isDestructive": isDestructive]
        fields["url"] = url?.absoluteString
        fields["placeholder"] = placeholder
        fields["icon"] = icon
        return fields
    }
}

extension PushMessage {
    /// Keys: `id`, `title`, `body`, `subtitle`, `sound`, `badge`, `collapseId`, `receipt`, `url`, `data`, `image`, `video`,
    /// `audio`, `buttons`, `group`, `channel`, `carousel`, `conversation`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["id": id, "receipt": receipt, "data": data, "buttons": buttons.map(\.dictionary)]
        fields["title"] = title
        fields["body"] = body
        fields["subtitle"] = subtitle
        fields["sound"] = sound
        fields["badge"] = badge
        fields["collapseId"] = collapseId
        fields["url"] = url?.absoluteString
        fields["image"] = image?.absoluteString
        fields["video"] = video?.absoluteString
        fields["audio"] = audio?.absoluteString
        fields["group"] = group
        fields["channel"] = channel
        if !carousel.isEmpty { fields["carousel"] = carousel.map(\.dictionary) }
        fields["conversation"] = conversation?.dictionary
        return fields
    }
}

extension PushClickEvent {
    /// Keys: `messageId`, `buttonId`, `replyText`, `url`, `data`, `message`, `button`, `picture`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["messageId": messageId, "data": data, "message": message.dictionary]
        fields["buttonId"] = buttonId
        fields["replyText"] = replyText
        fields["url"] = url?.absoluteString
        fields["button"] = button?.dictionary
        fields["picture"] = picture?.dictionary
        return fields
    }
}

extension PushForegroundEvent {
    /// Keys: `messageId`, `data`, `message`.
    public var dictionary: [String: Any] { ["messageId": messageId, "data": data, "message": message.dictionary] }
}

extension PushRefusal.Change {
    /// The name of the case, as `"joinGroup"`. Stable: a bridge may switch on it.
    public var type: String {
        switch self {
        case .tags: return "tags"
        case .joinGroup: return "joinGroup"
        case .leaveGroup: return "leaveGroup"
        case .login: return "login"
        case .logout: return "logout"
        case .opened: return "opened"
        case .received: return "received"
        case .registration: return "registration"
        }
    }

    /// `type`, and what the case carries: `set` and `removed`, `group`, `userId` or `messageId`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["type": type]
        switch self {
        case let .tags(set, removed): (fields["set"], fields["removed"]) = (set.mapValues(\.anyValue), removed)
        case let .joinGroup(group), let .leaveGroup(group): fields["group"] = group
        case let .login(userId): fields["userId"] = userId
        case let .opened(messageId), let .received(messageId): fields["messageId"] = messageId
        case .logout, .registration: break
        }
        return fields
    }
}

extension PushRefusal {
    /// Keys: `change` (see `Change.dictionary`), `status`, `code`, `message`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["change": change.dictionary, "status": status]
        fields["code"] = code
        fields["message"] = message
        return fields
    }
}

extension PushInAppButton {
    /// Keys: `id`, `text`, `action`, `url` and, only if it does, `asksForReview`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["id": id, "text": text, "action": action.rawValue]
        fields["url"] = url?.absoluteString
        if asksForReview { fields["asksForReview"] = true }
        return fields
    }
}

extension PushInAppMessage {
    /// Keys: `id`, `form`, `title`, `body`, `buttons`, `event`, `isTest` and, only if it does, `asksForReview`.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = [
            "id": id, "form": form.rawValue, "title": title, "body": body, "buttons": buttons.map(\.dictionary), "isTest": isTest,
        ]
        fields["event"] = event
        if asksForReview { fields["asksForReview"] = true }
        return fields
    }
}

extension PushCore {
    /// See `Push.User.addTags(dictionary:)`.
    func changeTags(dictionary: [String: Any]) {
        var tags: [String: PushTagValue] = [:]
        for (key, value) in dictionary {
            if let tag = PushTagValue(any: value) {
                tags[key] = tag
            } else {
                environment.logger.log(.warning, "tag ignored: a value is a text, a number, a boolean or a list of texts")
            }
        }
        changeTags(set: tags)
    }

    /// See `Push.track(_:dictionary:)`.
    func track(_ name: String, dictionary: [String: Any]) {
        var properties: [String: PushTagValue] = [:]
        for (key, value) in dictionary where !(value is NSNull) {
            guard let property = PushTagValue(any: value) else {
                environment.logger.log(.warning, "event ignored: \(PushLimits.notAProperty)")
                return
            }
            properties[key] = property
        }
        track(name, properties: properties)
    }
}

extension PushTestDeviceCode {
    /// Keys: `code`, `formatted`, `expiresAt` (seconds since 1970).
    public var dictionary: [String: Any] { ["code": code, "formatted": formatted, "expiresAt": expiresAt.timeIntervalSince1970] }
}

extension Push {
    /// `testDeviceCode()` with a completion handler, called on the main thread with the code or with a `PushTestDeviceError`.
    public static func testDeviceCode(completion: @escaping @Sendable (PushTestDeviceCode?, Error?) -> Void) {
        Task {
            do {
                let code = try await testDeviceCode()
                DispatchQueue.main.async { completion(code, nil) }
            } catch {
                DispatchQueue.main.async { completion(nil, error) }
            }
        }
    }

    /// `track(_:properties:)` with the properties as a bridge gives them: texts, numbers, booleans or dates. One that is
    /// `NSNull` is left out; with one of another kind the event is ignored, with a warning in the log.
    public static func track(_ name: String, dictionary: [String: Any]) { core.track(name, dictionary: dictionary) }

    /// `eraseData()` with a completion handler, called on the main thread with nil or a `PushError`.
    public static func eraseData(completion: @escaping @Sendable (Error?) -> Void) {
        Task {
            do {
                try await eraseData()
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    /// `synced(timeout:)` with a completion handler, called on the main thread.
    public static func synced(timeout: TimeInterval = 30, completion: @escaping @Sendable (Bool) -> Void) {
        Task {
            let done = await synced(timeout: timeout)
            DispatchQueue.main.async { completion(done) }
        }
    }

    /// Also gives every log line that the level of `setLogLevel` lets through to `handler`, on any thread: for an
    /// app's own logger, or a bridge that shows them in the console of JavaScript or Dart. The system's log
    /// still gets them. Nil takes the handler away.
    public static func setLogHandler(_ handler: (@Sendable (_ level: PushLogLevel, _ message: String) -> Void)?) {
        core.environment.logger.setHandler(handler)
    }
}

extension Push.User {
    /// Tags from a dictionary as a bridge gives it: texts, numbers, booleans, lists of texts or dates.
    /// A value of another kind is ignored, with a warning in the log.
    public static func addTags(dictionary: [String: Any]) { Push.core.changeTags(dictionary: dictionary) }
}

extension Push.Notifications {
    /// `requestPermission(provisional:)` with a completion handler, called on the main thread with whether
    /// notifications are allowed.
    public static func requestPermission(provisional: Bool = false, completion: @escaping @Sendable (Bool) -> Void) {
        Task {
            let granted = await requestPermission(provisional: provisional)
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// `requestPermission(critical:provisional:)` with a completion handler, called on the main thread.
    public static func requestPermission(critical: Bool, provisional: Bool = false, completion: @escaping @Sendable (Bool) -> Void) {
        Task {
            let granted = await requestPermission(critical: critical, provisional: provisional)
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// `clearAll()` with a completion handler, called on the main thread once they are gone.
    public static func clearAll(completion: @escaping @Sendable () -> Void) {
        Task {
            await clearAll()
            DispatchQueue.main.async { completion() }
        }
    }

    /// `setBadge(_:)` with a completion handler, called on the main thread with whether the system took it.
    public static func setBadge(_ count: Int, completion: @escaping @Sendable (Bool) -> Void) {
        Task {
            let set = await setBadge(count)
            DispatchQueue.main.async { completion(set) }
        }
    }

    /// `openSettings()` with a completion handler, called on the main thread with whether they were opened.
    public static func openSettings(completion: @escaping @Sendable (Bool) -> Void) {
        Task {
            let opened = await openSettings()
            DispatchQueue.main.async { completion(opened) }
        }
    }
}
