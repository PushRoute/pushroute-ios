import CryptoKit
import Foundation

/// An incoming call that the app's backend made.
public struct PushCall: Equatable, Sendable {
    /// The one that the backend gave it.
    public let id: String
    /// The one of CallKit: the `id` when it is a UUID, and otherwise always the same one for the same `id`.
    public let uuid: UUID
    public let callerName: String
    /// The number, the address or the name of who calls, as the backend wrote it.
    public let callerHandle: String?
    /// The call screen of the system shows no picture: this is for the screens of the app.
    public let callerImage: URL?
    public let isVideo: Bool
    /// What the backend put for the app, such as the room to enter.
    public let data: [String: String]
    /// How long it rings from when it arrives.
    let ringSeconds: Double

    static let ringLimits = 5.0...60.0

    /// Nil: it is no call of the platform.
    init?(_ payload: [AnyHashable: Any]) {
        guard let fields = payload["call"] as? [String: Any], let id = fields["id"] as? String, (1...64).contains(id.utf8.count) else { return nil }
        let caller = fields["caller"] as? [String: Any]
        self.id = id
        uuid = Self.uuid(for: id)
        callerName = (caller?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.appName
        callerHandle = caller?["handle"] as? String
        callerImage = (caller?["image"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        isVideo = fields["video"] as? Bool ?? false
        data = (fields["data"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        let seconds = (fields["ringSeconds"] as? NSNumber)?.doubleValue ?? 45
        ringSeconds = min(max(seconds, Self.ringLimits.lowerBound), Self.ringLimits.upperBound)
    }

    /// For a push that is no call. The system wants one all the same.
    init(unreadable uuid: UUID) {
        (id, self.uuid, callerName, callerHandle, callerImage) = (uuid.uuidString, uuid, Self.appName, nil, nil)
        (isVideo, data, ringSeconds) = (false, [:], Self.ringLimits.lowerBound)
    }

    /// For a wrapper: what crosses to another language.
    public var dictionary: [String: Any] {
        var fields: [String: Any] = ["id": id, "uuid": uuid.uuidString, "callerName": callerName, "isVideo": isVideo, "data": data]
        fields["callerHandle"] = callerHandle
        fields["callerImage"] = callerImage?.absoluteString
        return fields
    }

    static func uuid(for id: String) -> UUID {
        if let own = UUID(uuidString: id) { return own }
        var bytes = Array(SHA256.hash(data: Data(id.utf8)).prefix(16))
        // Version 8: made by a rule of its own.
        bytes[6] = bytes[6] & 0x0f | 0x80
        bytes[8] = bytes[8] & 0x3f | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private static var appName: String {
        let named = ["CFBundleDisplayName", "CFBundleName"].lazy.compactMap { Bundle.main.object(forInfoDictionaryKey: $0) as? String }
        return named.first { !$0.isEmpty } ?? "Call"
    }
}

/// Why a call is over.
public enum PushCallEnd: String, Sendable {
    /// Who called hung up, or somebody did after talking.
    case ended
    /// Somebody answered on another phone of the person.
    case answered
    /// The person said no.
    case declined
    /// Nobody answered in time.
    case unanswered
    /// It could not be.
    case failed
}
