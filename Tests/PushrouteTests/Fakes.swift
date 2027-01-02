import Foundation
import XCTest

@testable import Pushroute

/// A server that follows the contract of the platform's interface for the SDK, in memory.
final class FakeServer: PushTransport, @unchecked Sendable {
    struct Call: Equatable {
        let method: String
        /// Below `/v1/apps/{app}`, decoded.
        let path: String
        let headers: [String: String]
        let body: String
        /// Where it went.
        var host: String = ""

        var line: String { "\(method) \(path)" }
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:] }
    }

    struct Device {
        var secret: String
        var fields: [String: Any] = [:]
        var tags: [String: Any] = [:]
        var groups: Set<String> = []
        var user: String?
        /// What starts Live Activities on it, by type.
        var starts: [String: String] = [:]
        /// What it has of the app that can be drawn again, as it said it.
        var widgets: [String: Any]?
        /// The Live Activities it shows, with their tokens.
        var follows: [String: String] = [:]
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _devices: [String: Device] = [:]
    private var _offline = false
    private var _scripted: [(String, Int, String)] = []
    private var _proofs: Set<String> = []
    private var _events: [String] = []
    private var _sendsCodes = false
    private var _knowsOutcomes = true
    private var _knowsEvents = true
    private var _knowsTimezones = true
    private var _raw: [(String, HTTPAnswer)] = []
    private var _retryAfter: String?
    private var _activities: [String: String] = [:]
    var app: String, key = "pk_demo"

    init(app: String = "demo") { self.app = app }

    var calls: [Call] { lock.guarded { _calls } }
    var lines: [String] { calls.map(\.line) }
    var devices: [String: Device] { lock.guarded { _devices } }
    var events: [String] { lock.guarded { _events } }
    var offline: Bool {
        get { lock.guarded { _offline } }
        set { lock.guarded { _offline = newValue } }
    }

    /// Off, as a server from before the codes: then a 401 or a 404 does not say which it is.
    var sendsCodes: Bool {
        get { lock.guarded { _sendsCodes } }
        set { lock.guarded { _sendsCodes = newValue } }
    }

    /// Off, as a server from before the analytics.
    var knowsOutcomes: Bool {
        get { lock.guarded { _knowsOutcomes } }
        set { lock.guarded { _knowsOutcomes = newValue } }
    }
    /// Off, as a server from before the events, or with them off: it answers as to a call that never was.
    var knowsEvents: Bool {
        get { lock.guarded { _knowsEvents } }
        set { lock.guarded { _knowsEvents = newValue } }
    }
    private var _inApp: [String: Any]?
    /// What it answers to `GET in-app`. Nil: a server from before the messages inside the app.
    var inApp: [String: Any]? {
        get { lock.guarded { _inApp } }
        set { lock.guarded { _inApp = newValue } }
    }
    /// The bodies of the calls that start so.
    func bodies(_ prefix: String) -> [NSDictionary] { calls.filter { $0.line.hasPrefix(prefix) }.map { $0.json as NSDictionary } }

    /// A Live Activity that the backend made, as the server answers it. Nil: there is none.
    func setActivity(_ id: String, _ answer: String?) { lock.guarded { _activities[id] = answer } }
    func accept(proof: String) { lock.guarded { _ = _proofs.insert(proof) } }
    /// It knows this one from before.
    func adopt(_ one: Installation, user: String?) { lock.guarded { _devices[one.deviceId] = Device(secret: one.secret, user: user) } }
    func forgetEverything() { lock.guarded { _devices = [:] } }
    func clearCalls() { lock.guarded { _calls = [] } }
    func change(_ id: String, _ edit: (inout Device) -> Void) { lock.guarded { edit(&_devices[id]!) } }
    /// The next call whose line starts so gets this status instead of an answer.
    func answer(_ prefix: String, with status: Int, code: String = "scripted") {
        lock.guarded { _scripted.append((prefix, status, code)) }
    }

    /// Of a server from before the time zones, which refuses the field.
    var knowsTimezones: Bool {
        get { lock.guarded { _knowsTimezones } }
        set { lock.guarded { _knowsTimezones = newValue } }
    }
    /// The next call whose line starts so gets exactly this, as from a firewall or a proxy.
    func answer(_ prefix: String, _ answer: HTTPAnswer) { lock.guarded { _raw.append((prefix, answer)) } }

    func send(_ request: URLRequest) async throws -> HTTPAnswer {
        try lock.guarded {
            let (body, status) = try handle(request)
            defer { _retryAfter = nil }
            return HTTPAnswer(body: body, status: status, retryAfter: _retryAfter)
        }
    }

    private func handle(_ request: URLRequest) throws -> (Data, Int) {
        if _offline { throw URLError(.notConnectedToInternet) }
        let encoded = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.percentEncodedPath
        let parts = encoded.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        guard parts.count >= 4, parts[0] == "v1", parts[1] == "apps" else { return refuse(404, "no such call", "not_found") }
        let rest = Array(parts.dropFirst(3))
        let call = Call(
            method: request.httpMethod ?? "", path: "/" + rest.joined(separator: "/"),
            headers: request.allHTTPHeaderFields ?? [:], body: String(decoding: request.httpBody ?? Data(), as: UTF8.self),
            host: request.url?.host ?? "")
        _calls.append(call)
        if let index = _scripted.firstIndex(where: { call.line.hasPrefix($0.0) }) {
            let (_, status, code) = _scripted.remove(at: index)
            return refuse(status, "scripted", code)
        }
        if let index = _raw.firstIndex(where: { call.line.hasPrefix($0.0) }) {
            let answer = _raw.remove(at: index).1
            _retryAfter = answer.retryAfter
            return (answer.body, answer.status)
        }
        guard parts[2] == app else { return refuse(404, "unknown app", "unknown_app") }
        guard call.headers["X-App-Key"] == key else { return refuse(401, "X-App-Key is not the key of the app", "bad_app_key") }
        guard let id = call.headers["X-Device-Id"], (16...64).contains(id.count) else { return refuse(400, "X-Device-Id", "invalid") }
        guard let secret = call.headers["X-Device-Secret"], secret.count >= 32 else { return refuse(400, "X-Device-Secret", "invalid") }
        if let known = _devices[id], known.secret != secret { return refuse(401, "X-Device-Secret is not the secret of the device", "bad_device_secret") }

        if call.line == "PUT /device" {
            let body = call.json
            var allowed: Set = ["platform", "token", "sandbox", "language", "appVersion", "allowed"]
            if _knowsTimezones { allowed.insert("timezone") }
            if let zone = body["timezone"], TimeZone(identifier: zone as? String ?? "") == nil { return refuse(400, "timezone", "invalid") }
            guard Set(body.keys).isSubset(of: allowed), body["platform"] as? String == "ios", body["language"] is String,
                  body["appVersion"] is String, body["allowed"] is Bool else { return refuse(400, "not the JSON this call takes", "invalid") }
            var device = _devices[id] ?? Device(secret: secret)
            device.fields.merge(body) { $1 }
            _devices[id] = device
            return seen(id)
        }
        guard var device = _devices[id] else { return refuse(404, "unknown device", "unknown_device") }
        switch (call.method, rest.first, rest.count) {
        case ("DELETE", "device", 1):
            _devices[id] = nil
            return (Data(), 204)
        case ("PATCH", "device", 2) where rest[1] == "tags":
            for key in call.json["remove"] as? [String] ?? [] { device.tags[key] = nil }
            device.tags.merge(call.json["set"] as? [String: Any] ?? [:]) { $1 }
        case ("PUT", "device", 3) where rest[1] == "groups": device.groups.insert(rest[2])
        case ("DELETE", "device", 3) where rest[1] == "groups": device.groups.remove(rest[2])
        case ("PUT", "device", 2) where rest[1] == "user":
            guard let user = call.json["user"] as? String, let proof = call.json["proof"] as? String, _proofs.contains(proof) else {
                return refuse(401, "the proof is not valid or has expired", "bad_proof")
            }
            device.user = user
        case ("DELETE", "device", 2) where rest[1] == "user": device.user = nil
        case ("POST", "device", 2) where rest[1] == "test-code":
            return (Data(#"{"code": "ABCDEFGHJK", "expiresAt": 1800000600}"#.utf8), 201)
        case ("POST", "device", 2) where rest[1] == "outcomes" && _knowsOutcomes:
            guard call.json["name"] is String, Set(call.json.keys).isSubset(of: ["name", "value", "message", "id"]) else {
                return refuse(400, "not the JSON this call takes", "invalid")
            }
            return (Data(), 204)
        case ("POST", "device", 2) where rest[1] == "events" && _knowsEvents:
            guard call.json["name"] is String, Set(call.json.keys).isSubset(of: ["name", "properties", "id"]) else {
                return refuse(400, "not the JSON this call takes", "invalid")
            }
            return (Data(), 204)
        case ("GET", "in-app", 1) where _inApp != nil:
            return (try! JSONSerialization.data(withJSONObject: _inApp!), 200)
        case ("POST", "in-app", 3) where _inApp != nil:
            _events.append("\(rest[1]) \(call.json["event"] as? String ?? "") \(call.json["button"] as? String ?? "-") \(call.json["ticket"] as? String ?? "")")
            return (Data(), 204)
        case ("PUT", "device", 2) where rest[1] == "widgets":
            guard call.json["widgets"] is Bool, Set(call.json.keys).isSubset(of: ["widgets", "token", "controls"]) else {
                return refuse(400, "not the JSON this call takes", "invalid")
            }
            device.widgets = call.json
        case ("PUT", "device", 3) where rest[1] == "activity-types":
            guard let token = call.json["token"] as? String, call.json["channels"] is Bool else { return refuse(400, "token", "invalid") }
            device.starts[rest[2]] = token
        case ("PUT", "device", 3) where rest[1] == "activities":
            guard let answer = _activities[rest[2]] else { return refuse(404, "no such activity for this device", "unknown_activity") }
            if let token = call.json["token"] as? String { device.follows[rest[2]] = token }
            _devices[id] = device
            return (Data(answer.utf8), 200)
        case ("DELETE", "device", 3) where rest[1] == "activities":
            device.follows[rest[2]] = nil
            _devices[id] = device
            return (Data(), 204)
        case ("POST", "messages", 3):
            _events.append("\(rest[1]) \(rest[2])")
            return (Data(), 204)
        default: return refuse(404, "no such call", "not_found")
        }
        _devices[id] = device
        return seen(id)
    }

    private func seen(_ id: String) -> (Data, Int) {
        let device = _devices[id]!
        var body = device.fields
        body["id"] = id
        body["tags"] = device.tags
        body["groups"] = device.groups.sorted()
        // A key the SDK has never heard of, as a later server may send.
        body["somethingNew"] = ["a": 1]
        if let after = _inApp?["refreshAfter"] { body["inApp"] = ["refreshAfter": after] }
        if let user = device.user { body["user"] = user }
        return (try! JSONSerialization.data(withJSONObject: body), 200)
    }

    private func refuse(_ status: Int, _ error: String, _ code: String) -> (Data, Int) {
        (try! JSONSerialization.data(withJSONObject: _sendsCodes ? ["error": error, "code": code] : ["error": error]), status)
    }
}

final class FakeSystem: PushSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var _permission = PushPermission.notAsked
    private var _asked = 0, _registered = 0, _unregistered = 0
    var answer = true

    var current: PushPermission {
        get { lock.guarded { _permission } }
        set { lock.guarded { _permission = newValue } }
    }
    var asked: Int { lock.guarded { _asked } }
    var tokenRequests: Int { lock.guarded { _registered } }
    var tokenDrops: Int { lock.guarded { _unregistered } }
    private var _opened: [URL] = [], _awake: [@Sendable () async -> Void] = []
    var opened: [URL] { lock.guarded { _opened } }
    /// What was asked to run without being suspended. A test runs it when it wants.
    var awake: [@Sendable () async -> Void] { lock.guarded { _awake } }

    func permission() async -> PushPermission { current }
    private var _isOpen = true
    var open: Bool {
        get { lock.guarded { _isOpen } }
        set { lock.guarded { _isOpen = newValue } }
    }
    func isOpen() async -> Bool { open }
    private var _askedCritical = 0
    /// How many of the questions were also about critical alerts.
    var askedCritical: Int { lock.guarded { _askedCritical } }
    func requestPermission(provisional: Bool, critical: Bool) async -> Bool {
        lock.guarded {
            _asked += 1
            if critical { _askedCritical += 1 }
            if _permission == .notAsked { _permission = provisional ? .provisional : answer ? .granted : .denied }
            return _permission.allowsNotifications
        }
    }
    private var _redrawn = 0
    /// How many times the widgets were drawn again.
    var redrawn: Int { lock.guarded { _redrawn } }
    func redrawWidgets() { lock.guarded { _redrawn += 1 } }
    private var _forgotten = 0
    /// How many times the system was asked to forget who wrote to the person.
    var forgotten: Int { lock.guarded { _forgotten } }
    func forgetConversations() { lock.guarded { _forgotten += 1 } }
    func registerForRemoteNotifications() { lock.guarded { _registered += 1 } }
    func unregisterForRemoteNotifications() { lock.guarded { _unregistered += 1 } }
    func open(_ url: URL) { lock.guarded { _opened.append(url) } }
    private var _settings = 0, _settingsOpen = true
    /// How many times the settings were opened, and whether they can be.
    var settingsOpened: Int { lock.guarded { _settings } }
    var settingsCanOpen: Bool {
        get { lock.guarded { _settingsOpen } }
        set { lock.guarded { _settingsOpen = newValue } }
    }
    func openSettings() async -> Bool { lock.guarded { if _settingsOpen { _settings += 1 }; return _settingsOpen } }
    private var _delivered: [[String: String]] = [], _badge: Int?, _badgeTaken = true
    /// The notifications on the screen, each its content.
    var delivered: [[String: String]] {
        get { lock.guarded { _delivered } }
        set { lock.guarded { _delivered = newValue } }
    }
    /// The number on the icon, and whether the system takes one.
    var badge: Int? { lock.guarded { _badge } }
    var badgeTaken: Bool {
        get { lock.guarded { _badgeTaken } }
        set { lock.guarded { _badgeTaken = newValue } }
    }
    func removeDelivered(_ isOurs: @escaping @Sendable ([AnyHashable: Any]) -> Bool) async -> Int {
        lock.guarded {
            let before = _delivered.count
            _delivered.removeAll { isOurs($0) }
            return before - _delivered.count
        }
    }
    func setBadge(_ count: Int) async -> Bool { lock.guarded { if _badgeTaken { _badge = count }; return _badgeTaken } }
    func stayAwake(while work: @escaping @Sendable () async -> Void) { lock.guarded { _awake.append(work) } }
    let isSandbox = true
    let appVersion = "1.2.3"
    let preferredLanguage = "en-US"
    private var _timezone = "America/Sao_Paulo"
    var timezone: String {
        get { lock.guarded { _timezone } }
        set { lock.guarded { _timezone = newValue } }
    }
    func onWake(_ handler: @escaping @Sendable () -> Void) {}
    private var _hasDelegate = true
    var hasDelegate: Bool {
        get { lock.guarded { _hasDelegate } }
        set { lock.guarded { _hasDelegate = newValue } }
    }
    func hasNotificationDelegate() async -> Bool { hasDelegate }
    private var _filesReadable = true
    var filesReadable: Bool {
        get { lock.guarded { _filesReadable } }
        set { lock.guarded { _filesReadable = newValue } }
    }
    func protectedFilesAreReadable() -> Bool { filesReadable }
}

final class FakeSecrets: PushSecretStore, @unchecked Sendable {
    struct Locked: Error {}
    private let lock = NSLock()
    private var _item: Installation?
    private var _isLocked = false

    var item: Installation? {
        get { lock.guarded { _item } }
        set { lock.guarded { _item = newValue } }
    }
    var isLocked: Bool {
        get { lock.guarded { _isLocked } }
        set { lock.guarded { _isLocked = newValue } }
    }

    private var _loads = 0, _saves = 0
    /// How many times it was read and written.
    var loads: Int { lock.guarded { _loads } }
    var saves: Int { lock.guarded { _saves } }
    func clearCounts() { lock.guarded { (_loads, _saves) = (0, 0) } }

    func load() throws -> Installation? { try lock.guarded { _loads += 1; if _isLocked { throw Locked() }; return _item } }
    func save(_ installation: Installation) throws { try lock.guarded { _saves += 1; if _isLocked { throw Locked() }; _item = installation } }
    func delete(_ installation: Installation) throws {
        try lock.guarded { if _isLocked { throw Locked() }; if _item?.deviceId == installation.deviceId { _item = nil } }
    }
}

final class FakeFarewells: FarewellStore, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Farewell] = []
    private var _full = false
    /// What is saved is not kept.
    var full: Bool {
        get { lock.guarded { _full } }
        set { lock.guarded { _full = newValue } }
    }
    var all: [Farewell] { lock.guarded { kept } }
    func load() -> [Farewell] { all }
    func save(_ waiting: [Farewell]) throws { try lock.guarded { if _full { throw FakeSecrets.Locked() }; kept = waiting } }
}

final class FakeStorage: PushStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var _full = false
    /// As a full disk: what is saved is not kept.
    var full: Bool {
        get { lock.guarded { _full } }
        set { lock.guarded { _full = newValue } }
    }
    private var _locked = false
    /// As the files of an app in a phone still locked: what is there is not seen, and a save would go over it.
    var locked: Bool {
        get { lock.guarded { _locked } }
        set { lock.guarded { _locked = newValue } }
    }
    private var _loads = 0, _saves = 0
    /// How many times it was read and written.
    var loads: Int { lock.guarded { _loads } }
    var saves: Int { lock.guarded { _saves } }
    func clearCounts() { lock.guarded { (_loads, _saves) = (0, 0) } }

    func load() -> Data? { lock.guarded { _loads += 1; return _locked ? nil : data } }
    func save(_ data: Data?) { lock.guarded { _saves += 1; if !_full { self.data = data } } }
}

/// Hands every call to the server, and loses the answer of the calls named: the server did what they asked.
final class LosingTransport: PushTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lose: Set<String> = []
    let server: FakeServer
    init(_ server: FakeServer) { self.server = server }
    func loseAnswer(to line: String) { lock.guarded { _ = lose.insert(line) } }
    func send(_ request: URLRequest) async throws -> HTTPAnswer {
        let answer = try await server.send(request)
        let line = server.calls.last?.line ?? ""
        if lock.guarded({ lose.remove(line) != nil }) { throw URLError(.networkConnectionLost) }
        return answer
    }
}

/// Hands every call to the server, and keeps the answer of one until it is let go.
final class HoldingTransport: PushTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var line: String?
    private var kept: CheckedContinuation<Void, Never>?
    let server: FakeServer
    init(_ server: FakeServer) { self.server = server }
    func hold(_ line: String) { lock.guarded { self.line = line } }
    /// Waits for the call, and says whether it came.
    func isHolding() async -> Bool {
        for _ in 0..<500 {
            if lock.guarded({ kept != nil }) { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }
    func letGo() {
        let waiting = lock.guarded { () -> CheckedContinuation<Void, Never>? in
            defer { kept = nil }
            return kept
        }
        waiting?.resume()
    }
    func send(_ request: URLRequest) async throws -> HTTPAnswer {
        let answer = try await server.send(request)
        let called = server.calls.last?.line
        await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
            let holds = lock.guarded { () -> Bool in
                guard line != nil, line == called else { return false }
                (line, kept) = (nil, waiting)
                return true
            }
            if !holds { waiting.resume() }
        }
        return answer
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    private var running: TimeInterval = 1_000
    private var started = "boot-1"
    var now: Date { lock.guarded { time } }
    /// The clock that only goes forward, and when the phone started.
    var uptime: (seconds: Double, boot: String) { lock.guarded { (running, started) } }
    func advance(_ seconds: TimeInterval) { lock.guarded { time += seconds; running += seconds } }
    /// The person changes the phone's time: the clock that only goes forward does not move.
    func setTime(by seconds: TimeInterval) { lock.guarded { time += seconds } }
    /// The phone starts again: its clock that only goes forward too.
    func restart() { lock.guarded { started += "+"; running = 0 } }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    var all: [T] { lock.guarded { items } }
    func add(_ item: T) { lock.guarded { items.append(item) } }
}

final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(PushLogLevel, String)] = []
    var lines: [(PushLogLevel, String)] { lock.guarded { all } }
    func add(_ level: PushLogLevel, _ line: String) { lock.guarded { all.append((level, line)) } }
}

/// One phone: what survives between launches, and the launches themselves.
final class World {
    let server = FakeServer()
    let system = FakeSystem()
    var secrets = FakeSecrets()
    let farewells = FakeFarewells()
    var storage = FakeStorage()
    var inAppStorage = FakeStorage()
    let clock = Clock()
    let logs = LogLines()

    var baseURL = URL(string: "https://push.example.test")!
    var appKey = "pk_demo"
    var tokenRequest = PushTokenRequest.always
    var choices: any PictureChoiceStore = FakeChoices()
    /// Off by default: a test that looks at the waits gives one.
    var retryDelay: @Sendable (Int) -> TimeInterval? = { _ in nil }
    /// Nil: the server itself.
    var transport: (any PushTransport)?
    var silentLimit: TimeInterval = 25
    var proofLimit: TimeInterval = 60
    /// Where the app is told: at once, unless a test cares about the thread.
    var deliver: @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
    /// In a folder of its own: erasing deletes it.
    var pictures = InAppPictures(downloader: MediaDownloader(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("push-inapp-tests-\(UUID().uuidString)", isDirectory: true)))

    /// A process of the app that has not called `initialize` yet.
    func process() -> PushCore {
        let (secrets, farewells, choices, clock, logs, retryDelay) = (secrets, farewells, choices, clock, logs, retryDelay)
        let transport: any PushTransport = transport ?? server
        let logger = PushLogger { logs.add($0, $1) }
        logger.level = .debug
        return PushCore(environment: .init(
            storage: storage, inAppStorage: inAppStorage, secrets: { _ in secrets }, farewells: { _ in farewells }, choices: { _ in choices }, transport: transport, system: system, now: { clock.now }, uptime: { clock.uptime },
            retryDelay: retryDelay, jitter: { 0.5 }, deliver: deliver, logger: logger, silentLimit: silentLimit,
            proofLimit: proofLimit, inAppPictures: pictures))
    }

    @discardableResult
    func start(_ core: PushCore) async -> PushCore {
        core.configure(PushConfiguration(appId: server.app, appKey: appKey, baseURL: baseURL, tokenRequest: tokenRequest))
        await core.refresh()
        await core.waitUntilIdle()
        return core
    }

    func launch() async -> PushCore { await start(process()) }

    var deviceId: String { secrets.item!.deviceId }
    var device: FakeServer.Device { server.devices[deviceId]! }
}

/// A proof shaped like the real one, with nothing signed.
func proof(expiring at: Date, _ label: String = "x") -> String {
    func part(_ object: [String: Any]) -> String {
        try! JSONSerialization.data(withJSONObject: object).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    return part(["alg": "ES256"]) + "." + part(["exp": Int(at.timeIntervalSince1970), "sub": label]) + ".signature-\(label)"
}

func sync(_ core: PushCore) async {
    core.kick()
    await core.waitUntilIdle()
}

extension NSLock {
    func guarded<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
