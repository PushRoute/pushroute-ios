import Foundation

/// A code that adds this device to the test devices of the app. A member of the team who may add test devices
/// types it in the console, with a name, before it ends; it works once. Nothing about it shows by itself: the app
/// decides where to show it, as a screen of its debug menu.
public struct PushTestDeviceCode: Sendable, Equatable {
    /// Ten letters and digits, without those that look alike.
    public let code: String
    /// When it stops working: ten minutes after it was asked for.
    public let expiresAt: Date

    /// For a person, in two halves: `ABCDE-FGHJK`. The console takes it with or without the hyphen.
    public var formatted: String {
        guard code.count == 10 else { return code }
        return "\(code.prefix(5))-\(code.suffix(5))"
    }
}

/// Why there is no code.
public enum PushTestDeviceError: Error, Equatable, Sendable {
    /// Only a build for development asks for one: a build from Xcode or the simulator, not one from TestFlight or
    /// the App Store. Nothing was sent.
    case notADevelopmentBuild
    /// The device is not registered with the platform yet (no connection since the first start, or its data was
    /// erased). Nothing was sent; try again later.
    case notRegistered
    /// This device asked for too many codes. Wait that long, if the server said.
    case tooManyRequests(retryAfter: TimeInterval?)
    /// No answer from the platform.
    case offline
    /// The platform refused it, as a server from before this call does.
    case refused(status: Int, code: String?)
}

extension PushTestDeviceError: LocalizedError {
    /// In English, for a developer.
    public var errorDescription: String? {
        switch self {
        case .notADevelopmentBuild: return "Only a build for development asks for the code of a test device."
        case .notRegistered: return "The device is not registered with the push platform yet. Try again later."
        case .tooManyRequests: return "This device asked for too many codes. Try again later."
        case .offline: return "The push platform could not be reached. Try again with a connection."
        case let .refused(status, _): return "The push platform refused the request (HTTP \(status))."
        }
    }
}

/// For Objective-C and the bridges of other languages: a stable domain and code, and the rest in `userInfo`.
extension PushTestDeviceError: CustomNSError {
    public static var errorDomain: String { "Pushroute.PushTestDeviceError" }

    /// 1 not a development build, 2 not registered, 3 too many requests, 4 offline, 5 refused. They never change.
    public var errorCode: Int {
        switch self {
        case .notADevelopmentBuild: return 1
        case .notRegistered: return 2
        case .tooManyRequests: return 3
        case .offline: return 4
        case .refused: return 5
        }
    }

    /// The description; `retryAfter` in seconds for `.tooManyRequests`, if the server said; `status` and `code` for `.refused`.
    public var errorUserInfo: [String: Any] {
        var info: [String: Any] = [NSLocalizedDescriptionKey: errorDescription ?? ""]
        if case let .tooManyRequests(retryAfter) = self { info["retryAfter"] = retryAfter }
        if case let .refused(status, code) = self {
            info["status"] = status
            info["code"] = code
        }
        return info
    }
}

/// Whether this is a build for development: the simulator, or an app signed with a profile that lets a debugger in.
enum PushBuild {
    static let isDevelopment: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        // TestFlight and the App Store have no embedded profile; an ad hoc or enterprise build has one without
        // get-task-allow. The profile is a signed plist: its XML is in the clear between the bytes of the signature.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        return allowsDebugger(profile: data)
        #endif
    }()

    static func allowsDebugger(profile: Data) -> Bool {
        let text = String(decoding: profile, as: UTF8.self)
        guard let start = text.range(of: "<plist"), let end = text.range(of: "</plist>", range: start.upperBound..<text.endIndex) else { return false }
        let plist = Data(text[start.lowerBound..<end.upperBound].utf8)
        guard let profile = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any] else { return false }
        return entitlements["get-task-allow"] as? Bool == true
    }
}

extension PushCore {
    func testDeviceCode() async throws -> PushTestDeviceCode {
        guard environment.isDevelopmentBuild() else {
            environment.logger.log(.warning, "a code for a test device is only for a build for development: nothing was sent")
            throw PushTestDeviceError.notADevelopmentBuild
        }
        guard let server = await registeredServer() else { throw PushTestDeviceError.notRegistered }
        environment.logger.log(.debug, "POST device/test-code")
        switch await server.send("POST", ["device", "test-code"]) {
        case let .success(data):
            struct Answer: Decodable { let code: String, expiresAt: Double }
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data),
                  answer.code.count <= 32, answer.code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                throw PushTestDeviceError.refused(status: 200, code: nil)
            }
            return PushTestDeviceCode(code: answer.code, expiresAt: Date(timeIntervalSince1970: answer.expiresAt))
        case .failure(.offline):
            throw PushTestDeviceError.offline
        case let .failure(.refused(refusal)):
            if refusal.slowsDown {
                hold(refusal)
                throw PushTestDeviceError.tooManyRequests(retryAfter: refusal.retryAfter.flatMap(TimeInterval.init))
            }
            if refusal.code == ServerRefusal.unknownDevice {
                deviceIsUnknown()
                throw PushTestDeviceError.notRegistered
            }
            throw PushTestDeviceError.refused(status: refusal.status, code: refusal.code)
        }
    }
}

extension Push {
    /// A code that adds this device to the test devices of the app, once a member types it in the console. Only in a
    /// build for development; anywhere else it throws `notADevelopmentBuild` and sends nothing.
    public static func testDeviceCode() async throws -> PushTestDeviceCode { try await core.testDeviceCode() }
}
