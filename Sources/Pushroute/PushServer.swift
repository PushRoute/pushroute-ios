import Foundation

/// What came back from the server, or from something in between.
struct HTTPAnswer: Sendable {
    var body = Data()
    var status: Int
    /// The header `Retry-After`, as it came.
    var retryAfter: String?
}

/// Carries one request. Tests replace it with a server of their own.
protocol PushTransport: Sendable {
    /// Throws only when no answer came.
    func send(_ request: URLRequest) async throws -> HTTPAnswer
}

struct URLSessionTransport: PushTransport {
    // No cookies and no cache: every call stands on its own.
    static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        // `timeoutInterval` of a request starts again with every byte: this is for the whole call.
        settings.timeoutIntervalForResource = 60
        return URLSession(configuration: settings)
    }()
    /// A device with all its groups and tags takes under 300 KB: an answer over this is not of the platform.
    static let maxAnswer = 1 << 20
    var session = Self.session
    /// The version of the SDK, which goes in every call. The podspec says the same: a test looks at it.
    static let version = "0.7.0"
    /// The system's own says the name of the app and the version of the system.
    static let userAgent = "pushroute-ios/\(version)"

    func send(_ request: URLRequest) async throws -> HTTPAnswer {
        var named = request
        named.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: named, delegate: StaysHere())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.maxAnswer else {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return HTTPAnswer(body: data, status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
    }

    /// A redirection would carry the secret of the device to another address: the
    /// redirection itself is the answer.
    private final class StaysHere: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}

/// Why the server did not do what it was asked.
struct ServerRefusal: Error, Equatable {
    let status: Int
    /// What the refusal means, for a program. Nil from a server that sends none, or
    /// from something in between, as a proxy: then only the status is known.
    var code: String?
    /// The same for a person. It goes to the app and to the debug log only.
    var text: String?
    /// What it asked to wait, as the header came.
    var retryAfter: String?

    static let badAppKey = "bad_app_key", badDeviceSecret = "bad_device_secret", badProof = "bad_proof"
    static let unknownDevice = "unknown_device", unknownActivity = "unknown_activity", invalid = "invalid"

    init(status: Int, code: String? = nil, text: String? = nil) { (self.status, self.code, self.text) = (status, code, text) }

    init(_ answer: HTTPAnswer) {
        let fields = (try? JSONSerialization.jsonObject(with: answer.body)) as? [String: Any]
        // The code goes to the log, so only what looks like one is taken.
        self.init(
            status: answer.status, code: (fields?["code"] as? String).flatMap { PushLimits.isId($0) ? $0 : nil },
            // `error` is of a server from before problem details.
            text: (fields?["detail"] ?? fields?["error"]) as? String)
        retryAfter = answer.retryAfter
    }

    /// The sender asks for less: a 429, or a server in trouble that says for how long.
    var slowsDown: Bool { status == 429 || (status == 503 && retryAfter != nil) }

    /// The platform's own word that something was said too many times, and not that of a machine in between.
    var isOverTheLimit: Bool { status == 429 && code == "slow_down" }

    /// The field it does not take may be one of a later server, or a value that is not on its list.
    var refusesAField: Bool { status == 400 && (code == nil || code == Self.invalid) }

    /// How long to wait, in seconds: the header has a number or a date. Nil without one that can be read.
    func wait(from now: Date) -> TimeInterval? {
        guard let text = retryAfter?.trimmingCharacters(in: .whitespaces), text.utf8.count <= 64 else { return nil }
        if !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) { return Double(text) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }

    /// For the log: the status, and the code when there is one.
    var summary: String { code.map { "\(status) \($0)" } ?? "\(status)" }
}

/// The calls of the server's interface for the SDK, as one installation.
struct PushServer: Sendable {
    enum Failure: Error, Equatable {
        case offline
        case refused(ServerRefusal)

        /// Worth another try later, unlike a refusal. Only these are the server's own word;
        /// anything else, as a 403 or a redirection, is a firewall, a proxy or a bad moment.
        var isTransient: Bool {
            switch self {
            case .offline: return true
            case let .refused(refusal): return ![400, 401, 404, 409, 413, 422].contains(refusal.status)
            }
        }
    }

    let installation: Installation
    let transport: any PushTransport
    var timeout: TimeInterval = 20

    func request(_ method: String, _ path: [String], _ body: Data? = nil, _ extra: [String: String] = [:]) -> URLRequest? {
        var base = installation.baseURL
        while base.hasSuffix("/") { base.removeLast() }
        let parts = ["v1", "apps", installation.appId] + path
        guard let url = URL(string: base + "/" + parts.map(Self.escaped).joined(separator: "/")) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(installation.appKey, forHTTPHeaderField: "X-App-Key")
        request.setValue(installation.deviceId, forHTTPHeaderField: "X-Device-Id")
        request.setValue(installation.secret, forHTTPHeaderField: "X-Device-Secret")
        extra.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func send(_ method: String, _ path: [String], _ body: Data? = nil, _ extra: [String: String] = [:]) async -> Result<Data, Failure> {
        guard let request = request(method, path, body, extra) else { return .failure(.refused(ServerRefusal(status: 400))) }
        guard let answer = try? await transport.send(request) else { return .failure(.offline) }
        guard (200..<300).contains(answer.status) else { return .failure(.refused(ServerRefusal(answer))) }
        // The platform answers nothing or JSON. A page, as a proxy's or a sign-in page, is not its answer: the same as
        // no connection, so that nothing is taken as done.
        guard Self.isPlatformBody(answer.body) else { return .failure(.offline) }
        return .success(answer.body)
    }

    static func isPlatformBody(_ body: Data) -> Bool {
        if body.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return true }
        return (try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)) != nil
    }

    /// A group may have any name, so everything but the plainest characters is escaped.
    private static func escaped(_ part: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return part.addingPercentEncoding(withAllowedCharacters: allowed) ?? part
    }
}

/// What the device reports of itself with `PUT /device`.
struct DeviceReport: Codable, Equatable, Sendable {
    var platform = "ios"
    var token: String?
    var sandbox: Bool
    var language: String
    var appVersion: String
    var allowed: Bool
    /// As in "America/Sao_Paulo". Nil: the system has none the server would take, or the server takes none.
    var timezone: String?
}

/// A value this version cannot read is skipped instead of losing the rest.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// The part of the server's answer the SDK keeps. Anything else is ignored.
struct ServerDevice: Decodable {
    var tags: [String: Lossy<PushTagValue>]?
    var groups: [String]?
    var user: String?
    var token: String?
    var inApp: Lossy<InApp>?

    /// The app has messages to show inside it, which are asked for apart.
    struct InApp: Decodable { let refreshAfter: Double }
}

/// The expiry of a login proof, read without checking anything: only the server
/// can tell whether the proof holds. Nil when it cannot be read.
func proofExpiry(_ proof: String) -> Double? {
    let parts = proof.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while text.count % 4 != 0 { text += "=" }
    guard let data = Data(base64Encoded: text),
          let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    return (claims["exp"] as? NSNumber)?.doubleValue
}
