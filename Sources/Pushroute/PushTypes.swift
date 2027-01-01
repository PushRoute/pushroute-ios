import Foundation

/// What a tag holds: text, a number, a boolean or a list of texts. A date is a
/// number of seconds since 1970.
public enum PushTagValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case list([String])
}

extension PushTagValue: Codable {
    public init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        // A boolean first: the others never read `true` as their own.
        if let value = try? box.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? box.decode(Double.self) {
            self = .number(value)
        } else if let value = try? box.decode(String.self) {
            self = .string(value)
        } else if let value = try? box.decode([String].self) {
            self = .list(value)
        } else {
            throw DecodingError.dataCorruptedError(in: box, debugDescription: "not a tag value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case let .string(value): try box.encode(value)
        case let .number(value): try box.encode(value)
        case let .bool(value): try box.encode(value)
        case let .list(value): try box.encode(value)
        }
    }
}

extension PushTagValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: String...) { self = .list(elements) }
}

/// The limits of the server, checked here so a change it would refuse is never queued.
enum PushLimits {
    static let tags = 100, tagKey = 64, tagText = 256, tagList = 50
    static let groupName = 64, user = 128, language = 35, appVersion = 64, token = 512, timezone = 64

    /// As the server counts: an accent written apart is one more, and so is each part of an emoji.
    static func length(_ text: String) -> Int { text.unicodeScalars.count }

    /// Whether a name looks like one of the IANA list: "America/Sao_Paulo", "UTC", and not
    /// "GMT+3", which is what a system says when it only knows the difference.
    static func isTimezone(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= timezone else { return false }
        return name.range(of: "^([A-Za-z0-9]+(-[A-Za-z]+)?|[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)+)\\z", options: .regularExpression) != nil
    }

    /// Nil when the tag is fine, or why it is not.
    static func problem(key: String, value: PushTagValue?) -> String? {
        if !isTagKey(key) { return "a tag key has 1 to \(tagKey) characters" }
        switch value {
        case let .string(text) where length(text) > tagText: return "a tag text has at most \(tagText) characters"
        case let .number(number) where !number.isFinite: return "a tag number must be finite"
        case let .list(list) where list.count > tagList: return "a tag list has at most \(tagList) texts"
        case let .list(list) where list.contains(where: { length($0) > tagText }):
            return "a tag text has at most \(tagText) characters"
        default: return nil
        }
    }

    /// As the server takes the tokens of the Live Activities.
    static func isActivityToken(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= token && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isTagKey(_ key: String) -> Bool { !key.isEmpty && length(key) <= tagKey }

    /// "." and ".." would change the path of the call.
    static func isGroupName(_ name: String) -> Bool {
        !name.isEmpty && length(name) <= groupName && name != "." && name != ".."
    }

    /// The name of an SF Symbol.
    static func isIconName(_ text: String) -> Bool {
        isId(text.replacingOccurrences(of: ".", with: "-"))
    }

    /// Nil when the outcome is fine, or why it is not.
    static func problem(outcome: String, value: Double?, id: String?) -> String? {
        if !isId(outcome) { return "its name must be 1 to 64 characters of A-Z a-z 0-9 _ -" }
        if let value, !(abs(value) <= 1e9) { return "its value must be a number up to 1e9, either way" }
        if let id, id.isEmpty || length(id) > 64 { return "its id has 1 to 64 characters" }
        return nil
    }

    static let eventProperties = 20, eventBytes = 2_048

    /// Nil when the event is fine, or why it is not.
    static func problem(event: String, properties: [String: PushTagValue]) -> String? {
        if !isId(event) { return "its name must be 1 to 64 characters of A-Z a-z 0-9 _ -" }
        if properties.count > eventProperties { return "it has at most \(eventProperties) properties" }
        for (key, value) in properties {
            if !isId(key) { return "the name of a property must be 1 to 64 characters of A-Z a-z 0-9 _ -" }
            switch value {
            case let .string(text) where length(text) > tagText: return "a text in a property has at most \(tagText) characters"
            case let .number(number) where !number.isFinite: return "a number in a property must be finite"
            case .list: return notAProperty
            default: break
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        if let bytes = try? encoder.encode(properties), bytes.count > eventBytes { return "its properties have at most \(eventBytes) bytes in all" }
        return nil
    }

    static let notAProperty = "a property is a text, a number, true or false"

    /// The characters of the ids the server makes.
    static func isId(_ text: String, max: Int = 64) -> Bool {
        !text.isEmpty && text.utf8.count <= max && text.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
    }
}

/// What the person answered to the system's question.
public enum PushPermission: String, Sendable, Codable {
    case notAsked, granted, denied, provisional

    /// Whether the system shows notifications at all.
    public var allowsNotifications: Bool { self == .granted || self == .provisional }
}

/// When the SDK asks the system for the push token. Asking never shows anything.
public enum PushTokenRequest: String, Sendable {
    /// At every launch and return to the app, whatever the permission.
    case always
    /// Only while the system allows notifications, provisional delivery included, and the person's switch is on.
    case onceAllowed
}

/// Where the login of this device stands.
public enum PushLoginStatus: String, Sendable, Codable {
    case loggedOut
    /// Asked for, and not confirmed by the server yet.
    case pending
    case loggedIn
    /// The server needs a new proof: call `Push.login` again, or set `Push.setLoginProofProvider`.
    case needsProof
}

/// How much the SDK logs. Each level has those above it: `.debug` is everything, `.none` nothing.
public enum PushLogLevel: Int, Sendable, Comparable {
    case none, error, warning, info, debug

    public static func < (a: PushLogLevel, b: PushLogLevel) -> Bool { a.rawValue < b.rawValue }
}

/// Everything the SDK knows, as the app sees it: changes show at once, before the server has them.
public struct PushState: Equatable, Sendable {
    /// The id of this installation, for support. Nil before the first launch ends and after `eraseData`.
    public var deviceId: String?
    /// Who is logged in, or asked to be. Nil when nobody is.
    public var userId: String?
    /// Where the login stands.
    public var loginStatus = PushLoginStatus.loggedOut
    /// The tags, with the changes not yet sent.
    public var tags: [String: PushTagValue] = [:]
    /// The groups, with the changes not yet sent.
    public var groups: Set<String> = []
    /// As in "es-MX".
    public var language = ""
    /// The system's permission.
    public var permission = PushPermission.notAsked
    /// The person's own switch, apart from the system's permission.
    public var isOptedIn = true
    /// The server knows this device.
    public var isRegistered = false
    /// The server confirmed the push token of this device: the one the system gave in
    /// this launch or, until it gives one, the last one sent.
    public var isTokenRegistered = false
    /// A tag, a group, a login or an event is waiting to be sent. `Push.synced()`
    /// also covers the token, the language, the permission and the switch.
    public var hasPendingChanges = false

    /// Notifications can arrive: the switch is on and the system allows them.
    public var isSubscribed: Bool { isOptedIn && permission.allowsNotifications }
}

/// Something the server refused, and that the SDK will not send again by itself.
/// A change that only waits for a connection, or for a server in trouble, is not one.
public struct PushRefusal: Equatable, Sendable {
    /// What was refused.
    public enum Change: Equatable, Sendable {
        case tags(set: [String: PushTagValue], removed: [String])
        case joinGroup(String)
        case leaveGroup(String)
        /// The proof was not taken: see `Push.setLoginProofProvider`.
        case login(userId: String)
        case logout
        case opened(messageId: String)
        case received(messageId: String)
        /// The device itself. Nothing is sent until the next launch, and every
        /// change is kept: the app's id, key or address is most likely wrong.
        case registration
    }

    /// What was refused.
    public let change: Change
    /// The HTTP status.
    public let status: Int
    /// The server's name for the reason, as "invalid" or "bad_proof". Nil when it gave none.
    public let code: String?
    /// The reason in words, for a developer. It may change: decide by `code`.
    public let message: String?
}

/// Why `Push.eraseData()` did not erase. Nothing changed then: it may be tried again.
public enum PushError: Error, Equatable, Sendable {
    /// `Push.initialize` has not been called, and no earlier launch left what is needed.
    case notInitialized
    /// No answer from the server.
    case offline
    /// The server answered with this status.
    case refused(status: Int)
    /// The keychain could not be read or written now, as on a phone still locked after a restart.
    case keychainUnavailable
}

extension PushError: LocalizedError {
    /// In English, for a developer.
    public var errorDescription: String? {
        switch self {
        case .notInitialized: return "Pushroute is not initialized: call Push.initialize first."
        case .offline: return "The push platform could not be reached. Try again with a connection."
        case let .refused(status): return "The push platform refused the request (HTTP \(status))."
        case .keychainUnavailable: return "The keychain cannot be used now, as on a phone still locked after a restart."
        }
    }
}

/// For Objective-C and the bridges of other languages: a stable domain and code, and the status in `userInfo`.
extension PushError: CustomNSError {
    public static var errorDomain: String { "Pushroute.PushError" }

    /// 1 not initialized, 2 offline, 3 refused, 4 keychain unavailable. They never change.
    public var errorCode: Int {
        switch self {
        case .notInitialized: return 1
        case .offline: return 2
        case .refused: return 3
        case .keychainUnavailable: return 4
        }
    }

    /// The description, and `status` for `.refused`.
    public var errorUserInfo: [String: Any] {
        var info: [String: Any] = [NSLocalizedDescriptionKey: errorDescription ?? ""]
        if case let .refused(status) = self { info["status"] = status }
        return info
    }
}

/// Returned by everything that takes a handler. `cancel()` removes it; dropping this object does not.
public final class PushObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var remove: (() -> Void)?

    init(_ remove: @escaping () -> Void) { self.remove = remove }

    /// Removes the handler. Calling it again does nothing.
    public func cancel() {
        lock.lock()
        let remove = self.remove
        self.remove = nil
        lock.unlock()
        remove?()
    }
}

/// True the first time it is asked, from any thread, and false afterwards.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func isFirst() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { done = true }
        return !done
    }
}
