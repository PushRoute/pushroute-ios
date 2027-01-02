import CryptoKit
import Foundation
import Security

/// What proves to the server which installation calls, with what the
/// notification service extension needs to call it too. Kept as one keychain
/// item, so the id and its secret can never be told apart.
struct Installation: Codable, Equatable, Sendable {
    var deviceId: String
    var secret: String
    var appId: String
    var appKey: String
    var baseURL: String

    static func new(appId: String, appKey: String, baseURL: String) -> Installation {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        let secret = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return Installation(deviceId: UUID().uuidString, secret: secret, appId: appId, appKey: appKey, baseURL: baseURL)
    }

    /// Tells one installation from another without keeping its id outside the keychain.
    var mark: String {
        SHA256.hash(data: Data(deviceId.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// Where the installation is kept. Tests replace it.
protocol PushSecretStore: Sendable {
    /// Nil means there is none. Any other trouble throws: a locked phone must
    /// not be taken for a new one.
    func load() throws -> Installation?
    func save(_ installation: Installation) throws
    /// Only this one: in a shared group another app may have written its own over it.
    func delete(_ installation: Installation) throws
}

/// The keychain. The item stays on this device: a backup restored on another
/// phone brings everything but this, so two phones never share an installation.
///
/// With no access group, reading looks in every group of the entitlements and
/// writing uses the first one, so the app and its notification service
/// extension find the same item when both list the same group first.
struct KeychainSecretStore: PushSecretStore {
    struct Failure: Error, Equatable { let status: OSStatus }

    let accessGroup: String?
    var account = "installation"

    private var item: [CFString: Any] {
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "pushroute.sdk", kSecAttrAccount: account,
        ]
        if let accessGroup { item[kSecAttrAccessGroup] = accessGroup }
        return item
    }

    // An item nobody can read is as good as none.
    func load() throws -> Installation? { try read().flatMap { try? JSONDecoder().decode(Installation.self, from: $0) } }
    func save(_ installation: Installation) throws { try write(JSONEncoder().encode(installation)) }

    func read() throws -> Data? {
        var found: CFTypeRef?
        let query = item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return found as? Data
    }

    func write(_ data: Data) throws {
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            // After the first unlock: the extension runs with the phone locked.
            let new = item.merging([
                kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 }
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// With no access group a delete takes the item of every group of the app away, and one of them may be of another app.
    func delete(_ installation: Installation) throws {
        var found: CFTypeRef?
        let query = item.merging([kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw Failure(status: status) }
        for one in found as? [[CFString: Any]] ?? [] {
            let store = KeychainSecretStore(accessGroup: one[kSecAttrAccessGroup] as? String, account: account)
            if try store.load()?.deviceId == installation.deviceId { try store.delete() }
        }
    }

    func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// What is kept outside the keychain. It travels with a backup. Tests replace it.
protocol PushStorage: Sendable {
    func load() -> Data?
    func save(_ data: Data?)
}

/// Keeps nothing for the next launch.
struct NoStorage: PushStorage {
    func load() -> Data? { nil }
    func save(_ data: Data?) {}
}

struct DefaultsStorage: PushStorage, @unchecked Sendable {
    let defaults: UserDefaults
    var key = "pushroute.sdk.state"

    func load() -> Data? { defaults.data(forKey: key) }
    func save(_ data: Data?) { defaults.set(data, forKey: key) }
}
