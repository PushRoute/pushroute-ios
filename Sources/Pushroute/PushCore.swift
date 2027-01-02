import Foundation
import UserNotifications

/// A change the server has not confirmed yet.
enum PendingChange: Codable, Equatable, Sendable {
    case tags(set: [String: PushTagValue], remove: [String])
    case join(String)
    case leave(String)
    /// The proof is not here: it is a credential, and stays in memory.
    case login(String)
    case logout
    case opened(String, button: String? = nil)
    case received(String)
    case outcome(Outcome)
    case track(Event)
    case inApp(InAppReport)

    /// As the server takes it.
    struct Outcome: Codable, Equatable, Sendable {
        var name: String
        var value: Double?
        /// The message it is credited to, decided when it happened.
        var message: String?
        /// Always there, so one whose answer was lost is sent again and counted once.
        var id: String?
    }

    /// Something that happened, as `Push.track` was told.
    struct Event: Codable, Equatable, Sendable {
        var name: String
        var properties: [String: PushTagValue]?
        /// Made here, so one whose answer was lost is sent again and counted once.
        var id: String
    }

    var isUser: Bool {
        switch self {
        case .login, .logout: return true
        default: return false
        }
    }

    func isGroup(_ name: String) -> Bool {
        switch self {
        case let .join(group), let .leave(group): return group == name
        default: return false
        }
    }

    var isEvent: Bool {
        switch self {
        case .opened, .received: return true
        default: return false
        }
    }

    var isOutcome: Bool {
        if case .outcome = self { return true }
        return false
    }

    var isTracked: Bool {
        if case .track = self { return true }
        return false
    }

    var isInApp: Bool {
        if case .inApp = self { return true }
        return false
    }

    /// Something that happened and is only counted: nobody's choice.
    var isCount: Bool { isEvent || isOutcome || isTracked || isInApp }

    /// Something is asked for, and not only taken away: an installation that was erased starts again with it.
    var givesSomething: Bool {
        switch self {
        case let .tags(set, _): return !set.isEmpty
        case .join, .login: return true
        case .leave, .logout, .opened, .received, .outcome, .track, .inApp: return false
        }
    }

    var isTags: Bool {
        if case .tags = self { return true }
        return false
    }

    /// What it changes, to tell whether a refused change was made again.
    var subjects: Set<String> {
        switch self {
        case let .tags(set, remove): return Set(set.keys.map(Self.tag) + remove.map(Self.tag))
        case let .join(name), let .leave(name): return [Self.group(name)]
        case .login, .logout: return [Self.user]
        case .opened, .received, .outcome, .track, .inApp: return []
        }
    }

    static let user = "user"
    static func tag(_ key: String) -> String { "tag:" + key }
    static func group(_ name: String) -> String { "group:" + name }

    /// Nil for an outcome, an event and a message inside the app, which go only to the log: a new case would break the apps
    /// whose `switch` has every case of today.
    var asRefused: PushRefusal.Change? {
        switch self {
        case let .tags(set, remove): return .tags(set: set, removed: remove)
        case let .join(group): return .joinGroup(group)
        case let .leave(group): return .leaveGroup(group)
        case let .login(user): return .login(userId: user)
        case .logout: return .logout
        case let .opened(message, _): return .opened(messageId: message)
        case let .received(message): return .received(messageId: message)
        case .outcome, .track, .inApp: return nil
        }
    }

    /// For the log: it names no person.
    var kind: String {
        switch self {
        case .tags: return "a change of tags"
        case .join: return "joining a group"
        case .leave: return "leaving a group"
        case .login: return "a login"
        case .logout: return "a logout"
        case .opened: return "an opening"
        case .received: return "an arrival"
        case .outcome: return "an outcome"
        case .track: return "an event"
        case .inApp: return "what happened with a message inside the app"
        }
    }
}

struct QueuedChange: Codable, Equatable, Sendable {
    var id: Int
    var change: PendingChange
    /// When it was made, for those that stop mattering after a while. Nil in notes of an earlier version.
    var at: Double?
    /// When it was made by the clock that only goes forward, and since when that clock counts (the last start of the
    /// phone): an opening, an outcome or an event says how long ago it happened, which the phone's own time may get wrong.
    var uptime: Double?
    var boot: String?
}

/// What is kept between launches, outside the keychain.
struct Persisted: Codable, Equatable, Sendable {
    var appId: String?
    /// Tags, groups and user as the server last confirmed them.
    var tags: [String: PushTagValue] = [:]
    var groups: Set<String> = []
    var user: String?
    /// In the order they were made.
    var queue: [QueuedChange] = []
    var nextId = 1
    /// A login that waits for a proof the server takes.
    var parkedLogin: String?
    var optedIn = true
    /// Set by the app. Nil: the language of the system.
    var language: String?
    var lastReport: DeviceReport?
    /// The last registration with somebody there: the ones without do not put off the next.
    var reportedAt: Double = 0
    /// Which installation made these notes. See `Installation.mark`.
    var installationMark: String?
    /// The person erased their data and has asked for nothing since.
    var erased = false
    var rekeyedAt: Double = 0
    /// The last message the person opened, for the outcomes of the next 24 hours.
    var lastOpened: Opened?
    /// When the server refused the time zone, which it is then not told for a day.
    var timezoneRefusedAt: Double?
    /// The server asked to be left alone until then.
    var waitUntil: Double?
    /// Groups left and tags removed lately, by `PendingChange.subjects`: what the app's
    /// backend added is not seen here for up to a day, so one that does not show is asked for too.
    var removedAt: [String: Double] = [:]
    /// Grows when a server has to be told everything again: it lost the device, or it is another server or device. For
    /// what is told apart from the queue, as the Live Activities.
    var registration = 0
    /// Somebody logged out and nobody has come since: who writes to this phone meanwhile is not for the next one.
    var personLeft: Bool?

    struct Opened: Codable, Equatable, Sendable { let message: String, at: Double }

    init() {}

    enum CodingKeys: CodingKey {
        case appId, tags, groups, user, queue, nextId, parkedLogin, optedIn, language, lastReport, reportedAt,
             installationMark, erased, rekeyedAt, lastOpened, timezoneRefusedAt, waitUntil, removedAt, registration, personLeft
    }

    /// Notes written by another version may lack a field: each has its default.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        appId = try box.decodeIfPresent(String.self, forKey: .appId)
        tags = try box.decodeIfPresent([String: PushTagValue].self, forKey: .tags) ?? [:]
        groups = try box.decodeIfPresent(Set<String>.self, forKey: .groups) ?? []
        user = try box.decodeIfPresent(String.self, forKey: .user)
        // A change only another version knows is skipped, instead of losing everything.
        queue = try box.decodeIfPresent([Lossy<QueuedChange>].self, forKey: .queue)?.compactMap(\.value) ?? []
        nextId = try box.decodeIfPresent(Int.self, forKey: .nextId) ?? ((queue.map(\.id).max() ?? 0) + 1)
        parkedLogin = try box.decodeIfPresent(String.self, forKey: .parkedLogin)
        optedIn = try box.decodeIfPresent(Bool.self, forKey: .optedIn) ?? true
        language = try box.decodeIfPresent(String.self, forKey: .language)
        lastReport = try box.decodeIfPresent(DeviceReport.self, forKey: .lastReport)
        reportedAt = try box.decodeIfPresent(Double.self, forKey: .reportedAt) ?? 0
        installationMark = try box.decodeIfPresent(String.self, forKey: .installationMark)
        erased = try box.decodeIfPresent(Bool.self, forKey: .erased) ?? false
        rekeyedAt = try box.decodeIfPresent(Double.self, forKey: .rekeyedAt) ?? 0
        lastOpened = (try? box.decodeIfPresent(Opened.self, forKey: .lastOpened)) ?? nil
        timezoneRefusedAt = (try? box.decodeIfPresent(Double.self, forKey: .timezoneRefusedAt)) ?? nil
        waitUntil = (try? box.decodeIfPresent(Double.self, forKey: .waitUntil)) ?? nil
        removedAt = (try? box.decodeIfPresent([String: Double].self, forKey: .removedAt)) ?? [:]
        registration = (try? box.decodeIfPresent(Int.self, forKey: .registration)) ?? 0
        personLeft = (try? box.decodeIfPresent(Bool.self, forKey: .personLeft)) ?? nil
    }
}

struct PushConfiguration: Equatable, Sendable {
    var appId: String
    var appKey: String
    var baseURL: URL
    var keychainAccessGroup: String?
    var tokenRequest = PushTokenRequest.always
    var opensLinks = false
}

/// The whole SDK behind `Push`: what the person chose, the permission, and this
/// installation's registration.
///
/// Every change shows at once, is kept on the device, and goes to the server
/// when it can, in the order it was made. One lock guards the state; one task
/// at a time talks to the server.
final class PushCore: @unchecked Sendable {
    struct Environment: Sendable {
        var storage: any PushStorage
        /// Of the messages inside the app: they weigh more, and change less.
        var inAppStorage: any PushStorage = NoStorage()
        var secrets: @Sendable (_ accessGroup: String?) -> any PushSecretStore
        /// The devices of the apps before this one.
        var farewells: @Sendable (_ accessGroup: String?) -> any FarewellStore = { KeychainFarewellStore(accessGroup: $0) }
        /// What the content extension leaves for the app.
        var choices: @Sendable (_ accessGroup: String?) -> any PictureChoiceStore = { KeychainChoiceStore(accessGroup: $0) }
        var transport: any PushTransport
        var system: any PushSystem
        var now: @Sendable () -> Date = { Date() }
        /// Seconds since the phone started, and when it started: that clock does not move when the time is changed.
        var uptime: @Sendable () -> (seconds: Double, boot: String) = { PushUptime.now() }
        /// A build from Xcode or the simulator: only it may ask for a code for a test device.
        var isDevelopmentBuild: @Sendable () -> Bool = { PushBuild.isDevelopment }
        /// How long to wait before trying again after the nth failure in a row. Nil: do not.
        var retryDelay: @Sendable (Int) -> TimeInterval? = { min(30 * pow(2, Double($0)), 3600) }
        /// 0 to 1: spreads the phones that a server told to wait for the same time.
        var jitter: @Sendable () -> Double = { Double.random(in: 0...1) }
        /// Runs the app's handlers. They are always called on the main thread.
        var deliver: @Sendable (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
        var logger = PushLogger()
        /// How long a handler of silent messages has before the system is answered: it gives 30 seconds.
        var silentLimit: TimeInterval = 25
        /// How long the app's backend has to answer with a proof. Nothing else is sent meanwhile.
        var proofLimit: TimeInterval = 60
        var inAppPictures = InAppPictures.live

        static let live = Environment(
            storage: DefaultsStorage(defaults: .standard),
            inAppStorage: DefaultsStorage(defaults: .standard, key: "pushroute.sdk.inapp"), secrets: { KeychainSecretStore(accessGroup: $0) },
            transport: URLSessionTransport(), system: ApplePushSystem())
    }

    let environment: Environment
    let inAppStore: InAppStore
    let farewells: Farewells
    /// Made when the app first speaks of it, or is set up.
    @MainActor private(set) lazy var inApp = makeInApp()
    private var log: PushLogger { environment.logger }

    private let lock = NSLock()
    /// Making an installation takes two keychain calls that must not interleave.
    private let identityLock = NSLock()

    // Everything below is read and written under `lock`.
    private var persisted: Persisted
    private var configuration: PushConfiguration?
    private var secrets: (any PushSecretStore)?
    private var identity: Installation?
    private var token: String?
    private var permission = PushPermission.notAsked
    private var permissionKnown = false
    /// Whether somebody has the app in front of them, as of the last look.
    private var isOpen = false
    /// To be registered again, whatever is known: only the server can tell whether the credentials hold.
    private var mustRegister = false
    private var proofs: [String: String] = [:]
    private(set) var proofProvider: (@Sendable (String) async -> String?)?
    private var triedParkedLogin = false
    /// Whether it was seen, once per launch, that the app answers the notification center.
    private var checkedDelegate = false
    private var running: Task<Void, Never>?
    private var needsAnother = false
    private var inFlight: Int?
    /// The server refused the app itself: nothing more is tried in this launch.
    private var blocked = false
    private var isErasing = false
    private var failures = 0
    private var retry: Task<Void, Never>?
    private var published = PushState()
    private var nextHandler = 0
    /// What else has things of the person, as the Live Activities.
    private var personHandler: (@Sendable () -> Void)?
    /// What else was told to a server that has to be told everything again.
    private var registrationHandler: (@Sendable () -> Void)?
    private var observers: [Int: @Sendable (PushState) -> Void] = [:]
    private var clickHandlers: [Int: @Sendable (PushClickEvent) -> Void] = [:]
    private var foregroundHandlers: [Int: @Sendable (PushForegroundEvent) -> Void] = [:]
    /// Taps that came before the app set a handler, as the one that launched it.
    private var heldClicks: [PushClickEvent] = []
    /// The link of a tap that came before `initialize`, which says whether to open it.
    private var heldLink: URL?
    private var refusalHandlers: [Int: @Sendable (PushRefusal) -> Void] = [:]
    /// Refusals that came before the app set a handler.
    private var heldRefusals: [PushRefusal] = []
    /// Those that `update` has still to hand over.
    private var newRefusals: [PushRefusal] = []
    /// What the server refused in this launch and nobody changed since, as `PendingChange.subjects` names it.
    private var refusedSubjects: Set<String> = []
    /// Who waits for everything to be confirmed.
    private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]

    /// The app started with no notes of the SDK: a first installation, or one after the app was deleted.
    private let notesWereMissing: Bool
    /// The notes could not be read, which in a phone still locked since it started does not say that there are none.
    /// Until they are read nothing is written over them, and nothing is sent.
    private var notesUnread: Bool
    /// What the app chose meanwhile that the queue does not say.
    private var chosenUnread = Choices()

    private struct Choices {
        var optedIn: Bool?
        var language: String??
        /// Something was asked for that ends an erase.
        var startsAgain = false
    }

    init(environment: Environment) {
        self.environment = environment
        farewells = Farewells(environment: environment)
        let notes = environment.storage.load()
        // Asked with the notes, and not later: a phone unlocked in between would pass for one with no notes. In a locked
        // phone the notes of an app that protects its files cannot be read, and that is no new installation.
        let readable = notes != nil || environment.system.protectedFilesAreReadable()
        notesWereMissing = notes == nil && readable
        notesUnread = !readable
        inAppStore = InAppStore(storage: environment.inAppStorage, isReadable: readable, now: environment.now)
        persisted = notes.flatMap { try? JSONDecoder().decode(Persisted.self, from: $0) } ?? Persisted()
        published = stateLocked()
        farewells.whenDue { [weak self] in self?.sayFarewells() }
    }

    // MARK: Locking

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Runs `body` under the lock, then saves what changed and tells the observers.
    @discardableResult
    private func update<T>(_ body: () -> T) -> T {
        lock.lock()
        let before = persisted
        let wereUnread = notesUnread
        let result = body()
        let state = stateLocked()
        var listeners: [@Sendable (PushState) -> Void] = []
        // Whoever the notes name was there all along.
        let isAnother = state.userId != published.userId && !(wereUnread && !notesUnread && !persisted.erased)
        let leaves = isAnother && published.userId != nil
        // Until the server hears who it is for, a message for the last one still comes.
        let leftServer = before.user != nil && persisted.user != before.user && state.userId != before.user
        let hadLeft = before.personLeft == true
        let isWaiting = leaves || hadLeft || persisted.personLeft == true
        persisted.personLeft = isWaiting && state.userId == nil ? true : nil
        // Who wrote to somebody is theirs, and so is who wrote after they left: it is forgotten again when the next one comes.
        let forgets = leaves || leftServer || isWaiting && (state.userId != nil || !hadLeft)
        if persisted != before, !notesUnread { environment.storage.save(try? JSONEncoder().encode(persisted)) }
        if state != published {
            published = state
            listeners = Array(observers.values)
        }
        let personHandler = isAnother ? self.personHandler : nil
        let registrationHandler = persisted.registration > before.registration ? self.registrationHandler : nil
        var answered: [CheckedContinuation<Bool, Never>] = []
        let outcome = waiters.isEmpty ? nil : outcomeLocked()
        if outcome != nil {
            answered = Array(waiters.values)
            waiters = [:]
        }
        // The token was given back to the system, or never asked for.
        let wantsToken = (before.erased && !persisted.erased) || (!before.optedIn && persisted.optedIn)
        let asksForToken = wantsToken && asksForTokenLocked()
        let refused = newRefusals
        newRefusals = []
        let refusalListeners = Array(refusalHandlers.values)
        if refusalListeners.isEmpty { heldRefusals = Array((heldRefusals + refused).suffix(20)) }
        // Queued before the lock is let go: two threads that change something at once tell in the order
        // the state changed, or a listener could end with the older of two. Refusals first: who waits
        // for the sync then finds the reason already told.
        if !refused.isEmpty, !refusalListeners.isEmpty {
            environment.deliver { refused.forEach { refusal in refusalListeners.forEach { $0(refusal) } } }
        }
        let toTell = listeners
        if !toTell.isEmpty { environment.deliver { toTell.forEach { $0(state) } } }
        lock.unlock()
        // The one place where somebody leaves, whoever says it: the app, the server or an erase.
        // At once, and before the app hears of it: what was theirs is not for who comes next.
        if isAnother {
            inAppStore.use(person: state.userId)
            personHandler?()
        }
        if forgets { environment.system.forgetConversations() }
        registrationHandler?()
        if asksForToken { environment.system.registerForRemoteNotifications() }
        defer { answered.forEach { $0.resume(returning: outcome == true) } }
        return result
    }

    /// Reads the notes that could not be read when the app started, and adds to them what was asked for meanwhile.
    /// With the phone unlocked and still none, the next launch reads them: this one may go on seeing none.
    private func readNotesLeft() {
        guard locked({ notesUnread }), environment.system.protectedFilesAreReadable() else { return }
        let read = environment.storage.load().flatMap { try? JSONDecoder().decode(Persisted.self, from: $0) }
        guard let kept = read ?? (startsForTheFirstTime() ? Persisted() : nil) else {
            log.log(.warning, "what the last launch kept cannot be read yet: nothing is sent until it is")
            return
        }
        update {
            guard notesUnread else { return }
            notesUnread = false
            let early = persisted
            persisted = kept
            let last = stateLocked().userId
            persisted = joinedLocked(kept, early)
            if last != nil, last != stateLocked().userId { persisted.personLeft = true }
            environment.storage.save(try? JSONEncoder().encode(persisted))
        }
        inAppStore.readLeft(person: state.userId)
        log.log(.info, "the phone was unlocked: what the last launch kept is read")
    }

    /// There was nothing to read: the first launch with the SDK was in a locked phone, as of an app updated at night. The
    /// keychain can be read and has no installation, which leaves only that or a person who erased their data, and the app
    /// has asked for something since, which starts again in both cases.
    private func startsForTheFirstTime() -> Bool {
        let (secrets, hasAsked) = locked { (self.secrets, asksAgainLocked(persisted)) }
        guard hasAsked, let secrets else { return false }
        do { return try secrets.load() == nil } catch { return false }
    }

    /// Whether what the app asked for before the notes were read ends an erase, as it does when they are read at once.
    private func asksAgainLocked(_ early: Persisted) -> Bool {
        chosenUnread.startsAgain || early.queue.contains { $0.change.givesSomething }
    }

    /// The phone is locked since it started, and who uses the app is not known yet.
    var isWaitingForNotes: Bool { locked { notesUnread } }

    private func joinedLocked(_ kept: Persisted, _ early: Persisted) -> Persisted {
        // The notes are those of another app, as in `configure`.
        if let old = kept.appId, let new = early.appId, old != new {
            var all = early
            (all.installationMark, all.registration) = (kept.installationMark, kept.registration)
            return all
        }
        var all = kept
        all.appId = early.appId ?? kept.appId
        if let optedIn = chosenUnread.optedIn { all.optedIn = optedIn }
        if let language = chosenUnread.language { all.language = language }
        if asksAgainLocked(early) { all.erased = false }
        var asked = early.queue
        if all.erased { asked = [] }
        if let person = asked.last(where: { $0.change.isUser })?.change {
            all.queue.removeAll { $0.change.isUser }
            all.parkedLogin = nil
            // The same person again, as an app that logs in at every launch: the server knows.
            if person == .login(kept.user ?? "") || (person == .logout && kept.user == nil) {
                asked.removeAll { $0.change.isUser }
            } else {
                all.lastOpened = nil
            }
        }
        if !all.erased { all.lastOpened = early.lastOpened ?? all.lastOpened }
        for var item in asked {
            item.id = all.nextId
            all.nextId += 1
            all.queue.append(item)
        }
        all.removedAt.merge(early.removedAt) { $1 }
        return all
    }

    private func stateLocked() -> PushState {
        var state = PushState()
        state.tags = persisted.tags
        state.groups = persisted.groups
        state.userId = persisted.user
        state.loginStatus = persisted.user != nil ? .loggedIn : .loggedOut
        for item in persisted.queue {
            switch item.change {
            case let .tags(set, remove):
                remove.forEach { state.tags[$0] = nil }
                state.tags.merge(set) { $1 }
            case let .join(group): state.groups.insert(group)
            case let .leave(group): state.groups.remove(group)
            case let .login(user): (state.userId, state.loginStatus) = (user, .pending)
            case .logout: (state.userId, state.loginStatus) = (nil, .loggedOut)
            case .opened, .received, .outcome, .track, .inApp: break
            }
        }
        // It may wait behind the logout of whoever was there before.
        if let waiting = persisted.parkedLogin { (state.userId, state.loginStatus) = (waiting, .needsProof) }
        state.deviceId = identity?.deviceId
        state.language = persisted.language ?? environment.system.preferredLanguage
        state.permission = permission
        state.isOptedIn = persisted.optedIn
        state.isRegistered = persisted.lastReport != nil
        if let confirmed = persisted.lastReport?.token { state.isTokenRegistered = token == nil || token == confirmed }
        state.hasPendingChanges = !persisted.queue.isEmpty
        return state
    }

    private func appendLocked(_ change: PendingChange) {
        persisted.queue.append(QueuedChange(id: persisted.nextId, change: change))
        persisted.nextId += 1
    }

    /// A phone with no connection for weeks must not fill its disk with counts: the oldest goes. Events, which an app may
    /// say all day long, have a limit of their own: they never take the place of an opening or an outcome.
    private func appendCountLocked(_ change: PendingChange) {
        let counts = persisted.queue.filter { $0.change.isCount && $0.change.isTracked == change.isTracked && $0.id != inFlight }
        if counts.count >= Self.maxCounts, let oldest = counts.first {
            persisted.queue.removeAll { $0.id == oldest.id }
            log.log(.warning, "too many \(change.isTracked ? "events" : "openings and outcomes") wait for a connection: the oldest is dropped")
        }
        appendLocked(change)
        let clock = environment.uptime()
        persisted.queue[persisted.queue.count - 1].at = environment.now().timeIntervalSince1970
        persisted.queue[persisted.queue.count - 1].uptime = clock.seconds
        persisted.queue[persisted.queue.count - 1].boot = clock.boot
    }

    /// The most the platform takes for `X-Ago`: the 90 days a message lives.
    static let maxAgo: Double = 90 * 86_400

    /// How many whole seconds ago it happened, worked out at each try. By the clock that only goes forward when the
    /// phone has not restarted since, else by the phone's time. Nil when it was just now, or the answer cannot be right.
    func ago(_ item: QueuedChange) -> Int? {
        let clock = environment.uptime()
        let seconds: Double
        if let uptime = item.uptime, let boot = item.boot, boot == clock.boot, !boot.isEmpty, clock.seconds >= uptime {
            seconds = clock.seconds - uptime
        } else if let at = item.at {
            seconds = environment.now().timeIntervalSince1970 - at
        } else {
            return nil
        }
        guard seconds >= 1, seconds <= Self.maxAgo else { return nil }
        return Int(seconds)
    }

    private static let maxCounts = 500
    /// An arrival older than this is dropped instead of said.
    static let maxReceiptAge: TimeInterval = 7 * 86_400

    /// Whether to ask the server to take away something that does not show here. Once a
    /// day for each: some apps say at every launch all that the person is not in.
    private func mayStillHaveLocked(_ subject: String) -> Bool {
        guard !persisted.erased, !persisted.queue.contains(where: { $0.change.subjects.contains(subject) }) else { return false }
        let now = environment.now().timeIntervalSince1970
        return !(0..<86_400).contains(now - (persisted.removedAt[subject] ?? -.infinity))
    }

    private func notedRemovalLocked(_ subjects: [String]) {
        let now = environment.now().timeIntervalSince1970
        persisted.removedAt = persisted.removedAt.filter { (0..<86_400).contains(now - $0.value) }
        if persisted.removedAt.count + subjects.count > 500 { persisted.removedAt = [:] }
        subjects.prefix(500).forEach { persisted.removedAt[$0] = now }
    }

    /// Whether to ask the system for the token, as the app chose.
    private func asksForTokenLocked() -> Bool {
        guard let configuration, permissionKnown, !persisted.erased else { return false }
        return configuration.tokenRequest == .always || (persisted.optedIn && permission.allowsNotifications)
    }

    /// How long the server has still to be left alone. A clock set back does not make it longer.
    private func holdLocked() -> TimeInterval? {
        guard let until = persisted.waitUntil else { return nil }
        let left = until - environment.now().timeIntervalSince1970
        return left > 0 && left <= Self.maxWait ? left : nil
    }

    /// Whatever it asks: a proxy may say a year.
    private static let maxWait: TimeInterval = 86_400

    // MARK: Setting up

    var state: PushState { locked { published } }
    /// See `Persisted.registration`.
    var registration: Int { locked { persisted.registration } }

    /// Idempotent. Returns false when this configuration was already set.
    @discardableResult
    func configure(_ new: PushConfiguration) -> Bool {
        if !PushLimits.isId(new.appId) { log.log(.error, "the app id must be 1 to 64 characters of A-Z a-z 0-9 _ -") }
        readNotesLeft()
        let isNew = update { () -> Bool in
            guard configuration != new else { return false }
            if let old = persisted.appId, old != new.appId {
                // The notes are those of another app. Of them, only which installation this app made: see `installation(create:)`.
                let (mark, registration) = (persisted.installationMark, persisted.registration)
                persisted = Persisted()
                (persisted.installationMark, persisted.registration) = (mark, registration)
                (proofs, refusedSubjects) = ([:], [])
            }
            persisted.appId = new.appId
            configuration = new
            secrets = environment.secrets(new.keychainAccessGroup)
            farewells.use(environment.farewells(new.keychainAccessGroup))
            identity = nil
            blocked = false
            return true
        }
        guard isNew else { return false }
        inAppStore.use(appId: new.appId, person: state.userId)
        let link = locked { () -> URL? in
            defer { heldLink = nil }
            return heldLink
        }
        if new.opensLinks, let link { environment.system.open(link) }
        // So `deviceId` answers right after `initialize`.
        if !locked({ persisted.erased }) { _ = installation(create: true) }
        return true
    }

    /// Reads the permission, asks the system for the token and syncs. It never
    /// shows a question. Call it when the app comes to the front.
    func refresh() async {
        let (permission, isOpen) = (await environment.system.permission(), await environment.system.isOpen())
        let (asksForToken, isNews) = update { () -> (Bool, Bool) in
            let isNews = !permissionKnown || self.permission != permission
            self.permission = permission
            self.isOpen = isOpen
            permissionKnown = true
            return (asksForTokenLocked(), isNews)
        }
        if asksForToken { environment.system.registerForRemoteNotifications() }
        // One that asks for the permission waits to know whether it was given.
        if isNews { await inApp.changed() }
        kick()
        // With somebody there the launch is over, and the app had to set it by then.
        let checks = isOpen && locked { () -> Bool in
            defer { checkedDelegate = true }
            return !checkedDelegate
        }
        if checks, !(await environment.system.hasNotificationDelegate()) {
            log.log(.error, "nothing answers UNUserNotificationCenter: taps, buttons, replies and notifications in the foreground "
                + "never reach the SDK. Use PushAppDelegate, or set UNUserNotificationCenter.current().delegate in "
                + "application(_:didFinishLaunchingWithOptions:) and forward to Push.Notifications")
        }
    }

    func requestPermission(provisional: Bool, critical: Bool = false) async -> Bool {
        // Asking for notifications is a choice: an erased installation starts again.
        update {
            persisted.erased = false
            chosenUnread.startsAgain = true
        }
        let granted = await environment.system.requestPermission(provisional: provisional, critical: critical)
        await refresh()
        return granted
    }

    func openSettings() async -> Bool {
        let opened = await environment.system.openSettings()
        if !opened { log.log(.warning, "the notification settings could not be opened") }
        return opened
    }

    /// Only what came through the platform: a notification of the app's own, or of another service, stays.
    func clearAll() async {
        let removed = await environment.system.removeDelivered { PushMessage(userInfo: $0) != nil }
        log.log(.debug, "\(removed) notifications taken off the screen")
    }

    func setBadge(_ count: Int) async -> Bool {
        let set = await environment.system.setBadge(max(count, 0))
        if !set { log.log(.warning, "the number on the app's icon could not be set") }
        return set
    }

    func received(deviceToken: Data) {
        let hex = deviceToken.hexadecimal
        guard !hex.isEmpty, hex.count <= PushLimits.token else {
            log.log(.warning, "the system gave a token the server does not take: \(hex.count) characters")
            return
        }
        update { token = hex }
        log.log(.debug, "the system gave a token ending in \(hex.suffix(6))")
        kick()
    }

    private var silentHandler: (@Sendable (PushMessage) async -> Bool)?

    func onSilent(_ handler: (@Sendable (PushMessage) async -> Bool)?) {
        let old = locked { () -> Any? in
            defer { silentHandler = handler }
            return silentHandler
        }
        // What the last one held goes here, with nothing locked: it may call the SDK as it goes.
        _ = old
    }

    /// As `arrivedInBackground(userInfo:)`, and a silent message goes to the app's handler. `done` is called once:
    /// true when the handler says it got new data, false otherwise, and false at once with no handler.
    /// - Returns: false if the message is not of this platform; `done` was then not called.
    func arrivedInBackground(userInfo: [AnyHashable: Any], done: @escaping @Sendable (Bool) -> Void) -> Bool {
        guard arrivedInBackground(userInfo: userInfo) else { return false }
        let hasAlert = (userInfo["aps"] as? [String: Any])?["alert"] != nil
        // It is for the widgets, and there is nothing in it for the app.
        if Self.redraws(userInfo) {
            done(true)
            return true
        }
        guard !hasAlert, let message = PushMessage(userInfo: userInfo), let handler = locked({ silentHandler }) else {
            done(false)
            return true
        }
        let answer = AnswerOnce(done)
        let limit = environment.silentLimit
        let log = log
        Task {
            let newData = await handler(message)
            answer.give(newData)
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            if answer.give(false) { log.log(.warning, "the handler of silent messages took more than \(Int(limit)) seconds") }
        }
        return true
    }

    func setProofProvider(_ provider: (@Sendable (String) async -> String?)?) {
        let old = locked { () -> Any? in
            defer { (proofProvider, triedParkedLogin) = (provider, false) }
            return proofProvider
        }
        _ = old
        kick()
    }

    func onPersonChange(_ handler: @escaping @Sendable () -> Void) { locked { personHandler = handler } }
    func onRegistrationLost(_ handler: @escaping @Sendable () -> Void) { locked { registrationHandler = handler } }

    // MARK: Changes

    func changeTags(set: [String: PushTagValue] = [:], remove: [String] = []) {
        var valid: [String: PushTagValue] = [:]
        for (key, value) in set {
            if let problem = PushLimits.problem(key: key, value: value) {
                log.log(.warning, "tag ignored: \(problem)")
            } else {
                valid[key] = value
            }
        }
        let tooMany = update { () -> Bool in
            let view = stateLocked().tags
            let set = valid.filter { view[$0.key] != $0.value }
            let remove = remove.filter {
                PushLimits.isTagKey($0) && set[$0] == nil && (view[$0] != nil || mayStillHaveLocked(PendingChange.tag($0)))
            }
            refusedSubjects.subtract((Array(valid.keys) + remove).map(PendingChange.tag))
            guard !set.isEmpty || !remove.isEmpty else { return false }
            let count = Set(view.keys).subtracting(remove).union(set.keys).count
            guard count <= PushLimits.tags || set.isEmpty else { return true }
            persisted.erased = false
            notedRemovalLocked(remove.map(PendingChange.tag))
            // Changes in a row travel as one, unless the last is on its way.
            if let last = persisted.queue.last, last.id != inFlight, case .tags(var merged, var removed) = last.change {
                for key in remove {
                    merged[key] = nil
                    if !removed.contains(key) { removed.append(key) }
                }
                for (key, value) in set {
                    merged[key] = value
                    removed.removeAll { $0 == key }
                }
                persisted.queue[persisted.queue.count - 1].change = .tags(set: merged, remove: removed)
            } else {
                appendLocked(.tags(set: set, remove: remove))
            }
            return false
        }
        if tooMany { log.log(.warning, "tags ignored: a device has at most \(PushLimits.tags)") }
        kick()
    }

    func setGroup(_ name: String, joined: Bool) {
        guard PushLimits.isGroupName(name) else {
            log.log(.warning, "group ignored: a name has 1 to \(PushLimits.groupName) characters")
            return
        }
        update {
            let subject = PendingChange.group(name)
            refusedSubjects.remove(subject)
            let isMember = stateLocked().groups.contains(name)
            guard joined ? !isMember : isMember || mayStillHaveLocked(subject) else { return }
            persisted.erased = false
            if !joined { notedRemovalLocked([subject]) }
            // The last word on a group is the only one worth sending.
            persisted.queue.removeAll { $0.change.isGroup(name) && $0.id != inFlight }
            let onItsWay = persisted.queue.contains { $0.change.isGroup(name) }
            if onItsWay || (!joined && !isMember) || persisted.groups.contains(name) != joined {
                appendLocked(joined ? .join(name) : .leave(name))
            }
        }
        kick()
    }

    func login(user: String, proof: String) {
        guard !user.isEmpty, PushLimits.length(user) <= PushLimits.user, !proof.isEmpty else {
            log.log(.warning, "login ignored: it takes a user id of 1 to \(PushLimits.user) characters and a proof")
            return
        }
        update {
            proofs[user] = proof
            refusedSubjects.remove(PendingChange.user)
            persisted.erased = false
            let pending = persisted.queue.last { $0.change.isUser }?.change
            if pending == nil, persisted.parkedLogin == nil, persisted.user == user { return }
            if pending == .login(user) { return }
            // Somebody else: what they do did not come from what the last one opened.
            if let last = stateLocked().userId, last != user { persisted.lastOpened = nil }
            persisted.parkedLogin = nil
            persisted.queue.removeAll { $0.change.isUser && $0.id != inFlight }
            let onItsWay = persisted.queue.contains { $0.change.isUser }
            if onItsWay || persisted.user != user { appendLocked(.login(user)) }
        }
        kick()
    }

    func logout() {
        update {
            // The next person did not open what this one did. With nobody logged in
            // nothing ends: many apps call this at every launch.
            if stateLocked().userId != nil { persisted.lastOpened = nil }
            proofs = [:]
            refusedSubjects.remove(PendingChange.user)
            persisted.parkedLogin = nil
            persisted.queue.removeAll { $0.change.isUser && $0.id != inFlight }
            let onItsWay = persisted.queue.contains { $0.change.isUser }
            if onItsWay || persisted.user != nil || notesUnread { appendLocked(.logout) }
        }
        kick()
    }

    func setLanguage(_ language: String?) {
        let chosen = language.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if let chosen, PushLimits.length(chosen) > PushLimits.language {
            log.log(.warning, "language ignored: it has at most \(PushLimits.language) characters")
            return
        }
        update {
            persisted.language = chosen
            chosenUnread.language = .some(chosen)
        }
        inAppStore.judgedAgain()
        kick()
    }

    func setOptedIn(_ optedIn: Bool) {
        update {
            persisted.optedIn = optedIn
            chosenUnread.optedIn = optedIn
            if optedIn {
                persisted.erased = false
                chosenUnread.startsAgain = true
            }
        }
        kick()
    }

    // MARK: Notifications

    @discardableResult
    func observe(_ handler: @escaping @Sendable (PushState) -> Void) -> PushObservation {
        let id = locked { () -> Int in
            nextHandler += 1
            observers[nextHandler] = handler
            return nextHandler
        }
        // Out of the lock with it: what it holds may call the SDK as it goes.
        return PushObservation { [weak self] in _ = self?.locked { self?.observers.removeValue(forKey: id) } }
    }

    @discardableResult
    func onClick(_ handler: @escaping @Sendable (PushClickEvent) -> Void) -> PushObservation {
        let (id, held) = locked { () -> (Int, [PushClickEvent]) in
            nextHandler += 1
            clickHandlers[nextHandler] = handler
            defer { heldClicks = [] }
            return (nextHandler, heldClicks)
        }
        if !held.isEmpty { environment.deliver { held.forEach(handler) } }
        return PushObservation { [weak self] in _ = self?.locked { self?.clickHandlers.removeValue(forKey: id) } }
    }

    @discardableResult
    func onForeground(_ handler: @escaping @Sendable (PushForegroundEvent) -> Void) -> PushObservation {
        let id = locked { () -> Int in
            nextHandler += 1
            foregroundHandlers[nextHandler] = handler
            return nextHandler
        }
        return PushObservation { [weak self] in _ = self?.locked { self?.foregroundHandlers.removeValue(forKey: id) } }
    }

    @discardableResult
    func onRefusal(_ handler: @escaping @Sendable (PushRefusal) -> Void) -> PushObservation {
        let (id, held) = locked { () -> (Int, [PushRefusal]) in
            nextHandler += 1
            refusalHandlers[nextHandler] = handler
            defer { heldRefusals = [] }
            return (nextHandler, heldRefusals)
        }
        if !held.isEmpty { environment.deliver { held.forEach(handler) } }
        return PushObservation { [weak self] in _ = self?.locked { self?.refusalHandlers.removeValue(forKey: id) } }
    }

    /// Runs `body` as `update` does, and tells the app and the log of the refusal
    /// behind it. Nil: it was the registration.
    private func update(refused change: PendingChange?, _ refusal: ServerRefusal, _ body: () -> Void) {
        update {
            body()
            guard let told = change.map(\.asRefused) ?? .registration else { return }
            newRefusals.append(PushRefusal(change: told, status: refusal.status, code: refusal.code, message: refusal.text))
        }
        log.log(.warning, "the server refused \(change?.kind ?? "the registration"): \(refusal.summary)")
        if let text = refusal.text { log.log(.debug, "it said: \(text)") }
    }

    /// A notification arrived with the app on screen. Nil: it is not of this
    /// platform. Otherwise whether to show it. The handlers run on the calling
    /// thread, which the system makes the main one, since it waits for the answer.
    func willPresent(userInfo: [AnyHashable: Any], identifier: String? = nil) -> Bool? {
        guard let message = PushMessage(userInfo: userInfo, identifier: identifier) else { return nil }
        let event = PushForegroundEvent(message: message)
        let handlers = locked { Array(foregroundHandlers.values) }
        handlers.forEach { $0(event) }
        return event.isDisplayed
    }

    /// The person did something with a notification. False: it is not of this platform.
    func responded(userInfo: [AnyHashable: Any], identifier: String? = nil, action: String, text: String?) -> Bool {
        switch action {
        case UNNotificationDismissActionIdentifier: return PushMessage(userInfo: userInfo) != nil // swiped away: not an opening
        case UNNotificationDefaultActionIdentifier: return clicked(userInfo: userInfo, identifier: identifier, button: nil)
        default: return clicked(userInfo: userInfo, identifier: identifier, button: action, reply: text)
        }
    }

    /// A notification or one of its buttons was tapped. False: it is not of this platform.
    /// - Parameter button: nil for the notification itself.
    @discardableResult
    func clicked(userInfo: [AnyHashable: Any], identifier: String? = nil, button: String?, reply: String? = nil) -> Bool {
        guard let message = PushMessage(userInfo: userInfo, identifier: identifier) else { return false }
        var picture: PushPicture?
        if button == nil, !message.carousel.isEmpty {
            let group = locked { configuration?.keychainAccessGroup }
            picture = environment.choices(group).picture(of: message, now: environment.now())
        }
        let event = PushClickEvent(message: message, buttonId: button, replyText: reply?.isEmpty == true ? nil : reply, picture: picture)
        update { if !persisted.erased { persisted.lastOpened = .init(message: message.id, at: environment.now().timeIntervalSince1970) } }
        // An action of the app's own category may have a name the server does not take.
        report(.opened(message.id, button: button.flatMap { PushLimits.isId($0) ? $0 : nil }))
        let handlers = locked { () -> [@Sendable (PushClickEvent) -> Void] in
            if clickHandlers.isEmpty { heldClicks = Array((heldClicks + [event]).suffix(10)) }
            return Array(clickHandlers.values)
        }
        if !handlers.isEmpty { environment.deliver { handlers.forEach { $0(event) } } }
        // Whether an action of the app's own brings it to the front is not known here.
        if let url = event.url, button == nil || event.button != nil {
            let opens = locked { () -> Bool in
                if configuration == nil { heldLink = url }
                return configuration?.opensLinks == true
            }
            // After the handlers, which may prepare the app for it.
            if opens { environment.system.open(url) }
        }
        // A button may have launched the app in the background, where it is soon suspended.
        environment.system.stayAwake { [weak self] in
            await MainActor.run {} // the handlers, which were asked to run before this
            _ = await self?.synced(timeout: 15, kicks: false)
        }
        return true
    }

    /// See `Push.trackOutcome`.
    func trackOutcome(_ name: String, value: Double?, id: String?) {
        if let problem = PushLimits.problem(outcome: name, value: value, id: id) {
            log.log(.warning, "outcome ignored: \(problem)")
            return
        }
        let now = environment.now().timeIntervalSince1970
        update {
            // Counting is not asking for something: an erased installation stays silent.
            guard !persisted.erased else { return }
            let opened = persisted.lastOpened.flatMap { (0..<86_400).contains(now - $0.at) ? $0.message : nil }
            appendCountLocked(.outcome(.init(name: name, value: value, message: opened, id: id ?? UUID().uuidString)))
        }
        kick()
    }

    /// See `Push.track`.
    func track(_ name: String, properties: [String: PushTagValue]) {
        if let problem = PushLimits.problem(event: name, properties: properties) {
            log.log(.warning, "event ignored: \(problem)")
            return
        }
        update {
            // Counting is not asking for something: an erased installation stays silent.
            guard !persisted.erased else { return }
            appendCountLocked(.track(.init(name: name, properties: properties.isEmpty ? nil : properties, id: UUID().uuidString)))
        }
        kick()
    }

    /// A notification reached the app without passing through the service
    /// extension, as a silent one does. False: it is not of this platform.
    @discardableResult
    func arrivedInBackground(userInfo: [AnyHashable: Any]) -> Bool {
        guard let message = PushMessage(userInfo: userInfo) else { return false }
        if Self.redraws(userInfo) { environment.system.redrawWidgets() }
        // Somebody tries a message inside the app on this phone.
        let refreshes = message.data["pushroute.inApp"] != nil
        if refreshes { refreshInApp() }
        // One with an alert was confirmed by the extension already.
        let hasAlert = (userInfo["aps"] as? [String: Any])?["alert"] != nil
        let confirms = message.receipt && !hasAlert
        if confirms { report(.received(message.id)) }
        // The system woke the app for this, and suspends it soon after: what it has to say goes first.
        if confirms || refreshes {
            environment.system.stayAwake { [weak self] in _ = await self?.synced(timeout: 15, kicks: false) }
        }
        return true
    }

    /// A silent message that has the widgets of the app drawn again.
    private static func redraws(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard (userInfo["aps"] as? [String: Any])?["alert"] == nil else { return false }
        return PushMessage.isTrue((userInfo["push"] as? [String: Any])?["refresh"])
    }

    func report(_ event: PendingChange) {
        update {
            // An erased installation stays silent.
            guard !persisted.erased else { return }
            if case .received = event {
                // Once for each message, however many times the system hands it over.
                guard !persisted.queue.contains(where: { $0.change == event }) else { return }
                appendCountLocked(event)
            } else {
                appendCountLocked(event)
            }
        }
        kick()
    }

    // MARK: Erasing

    /// Deletes what the server keeps of this device, and then what is kept
    /// here. If the server cannot, it throws and nothing changes.
    func erase() async throws {
        let (appId, accessGroup, known) = locked { () -> (String?, String?, (any PushSecretStore)?) in
            isErasing = true
            needsAnother = false
            return (configuration?.appId, configuration?.keychainAccessGroup, self.secrets)
        }
        defer {
            locked { isErasing = false }
            kick() // after a failure, what was left waiting
        }
        await waitUntilIdle()

        // Not set up yet: an earlier launch left the address, the key and the secret in
        // one item. With no group named, every group the app may read is searched.
        // Not called `secrets`: Xcode 16 takes it for the property above, and stops.
        let store = known ?? environment.secrets(nil)
        let found: Installation?
        do { found = try store.load() } catch { throw PushError.keychainUnavailable }
        let (notes, heldFor, own, unread) = locked { (persisted, holdLocked(), identity, notesUnread) }
        let app = appId ?? notes.appId
        if app == nil {
            // Erased already, and nothing asked since.
            if notes.erased { return }
            // With no credentials here the server has nothing of this phone that it could be
            // asked to erase. What was asked before `initialize`, or came in a backup, goes.
            // With some, and nothing that says whose they are, they may be of another app of the same keychain group.
            if found != nil || notes == Persisted() { throw PushError.notInitialized }
        }
        // The one that this app was before is for its own server, which nobody waits for.
        let isBefore = found.map { $0.appId != app && $0.mark == notes.installationMark } ?? false
        // What this app has in memory is its own, whatever another app of the same keychain group did to the item since. With
        // nothing in memory the notes say which one it made, and with no such note, the app id.
        var mine = own.flatMap { $0.appId == app ? $0 : nil }
        if mine == nil, !notes.erased, let found, found.appId == app,
           known != nil || notes.installationMark == nil || found.mark == notes.installationMark {
            mine = found
        }
        // Another app wrote over the device of this one, which is still at the server and cannot be erased from here.
        if mine == nil, !isBefore, found != nil, unread || notes.installationMark != nil {
            throw known == nil ? PushError.notInitialized : PushError.keychainUnavailable
        }
        if known == nil { farewells.use(environment.farewells(nil)) }
        if isBefore, let found {
            do { try farewells.add(found) } catch { throw PushError.keychainUnavailable }
        } else if let mine {
            if heldFor != nil { throw PushError.refused(status: 429) }
            let server = PushServer(installation: mine, transport: environment.transport)
            switch await server.send("DELETE", ["device"]) {
            case .success: break
            case .failure(.offline): throw PushError.offline
            case let .failure(.refused(refusal)):
                // There was nothing to erase. Any other 404 means that the server was not really asked.
                if refusal.status == 404, refusal.code == nil || refusal.code == ServerRefusal.unknownDevice { break }
                if refusal.slowsDown { hold(refusal) }
                log.log(.warning, "the server refused to erase: \(refusal.summary)")
                throw PushError.refused(status: refusal.status)
            }
        }
        do { if let one = isBefore ? found : mine { try store.delete(one) } } catch { throw PushError.keychainUnavailable }
        environment.system.unregisterForRemoteNotifications()
        update {
            // Whatever the notes say, read or not, goes.
            notesUnread = false
            persisted = Persisted()
            persisted.appId = app ?? notes.appId
            persisted.erased = true
            persisted.personLeft = notes.personLeft
            refusedSubjects = []
            (identity, token, proofs, heldClicks, heldLink) = (nil, nil, [:], [], nil)
        }
        inAppStore.forget()
        environment.inAppPictures.forget()
        environment.system.forgetConversations()
        _ = environment.choices(accessGroup).take()
        farewells.kick(current: nil)
        log.log(.info, "erased: the server will not hear of this installation until something is asked again")
    }

    // MARK: Keeping the server up to date

    /// One at a time: a change made meanwhile goes right after.
    func kick() {
        lock.lock()
        defer { lock.unlock() }
        guard configuration != nil, !isErasing else { return }
        guard running == nil else {
            needsAnother = true
            return
        }
        running = Task { await self.run() }
    }

    private func run() async {
        while true {
            await syncOnce()
            sayFarewells()
            let again = locked { () -> Bool in
                if needsAnother {
                    needsAnother = false
                    return true
                }
                running = nil
                return false
            }
            if !again { return }
        }
    }

    /// Only once the server of this app has the phone: with a wrong app id, the device of before is the only one there is.
    /// Or once the person asked that nothing stays.
    private func sayFarewells() {
        let (may, current) = locked { (configuration != nil && (persisted.erased || persisted.lastReport != nil && identity != nil), identity?.deviceId) }
        if may { farewells.kick(current: current) }
    }

    func waitUntilIdle() async {
        while let task = locked({ running }) { await task.value }
    }

    /// See `Push.synced`.
    /// - Parameter kicks: false only waits for what is going on already.
    func synced(timeout: TimeInterval, kicks: Bool = true) async -> Bool {
        let id = locked { () -> Int in
            nextHandler += 1
            return nextHandler
        }
        if kicks { kick() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                let outcome = locked { () -> Bool? in
                    if Task.isCancelled { return false }
                    if let outcome = outcomeLocked() { return outcome }
                    waiters[id] = answer
                    return nil
                }
                if let outcome {
                    answer.resume(returning: outcome)
                    return
                }
                let limit = timeout.isFinite ? min(max(timeout, 0), 86_400) : 86_400
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                    self?.giveUp(id)
                }
            }
        } onCancel: {
            giveUp(id)
        }
    }

    private func giveUp(_ waiter: Int) {
        locked { waiters.removeValue(forKey: waiter) }?.resume(returning: false)
    }

    /// Whether the server has confirmed everything. Nil: it still may.
    private func outcomeLocked() -> Bool? {
        if blocked || persisted.erased || persisted.parkedLogin != nil || !refusedSubjects.isEmpty { return false }
        guard configuration != nil, permissionKnown, persisted.queue.isEmpty, !registrationLocked().isNeeded else { return nil }
        return true
    }

    private enum Step: Error {
        /// 404 to a change: the server lost this device.
        case unknownDevice
        /// The server holds this id with another secret, or answered 401 without saying why.
        case credentialsRefused(ServerRefusal)
        /// 401 to a change: a registration tells whether the credentials or the change are at fault.
        case verify
        /// The server refuses the app or the registration itself.
        case blocked(ServerRefusal)
        case transient
        /// The server asked to be left alone for a while.
        case slowDown(ServerRefusal)
        /// The app was set up again meanwhile, with another address or as another app: the answer is of the last one.
        case replaced

        init(_ failure: PushServer.Failure) {
            if case let .refused(refusal) = failure, refusal.slowsDown { self = .slowDown(refusal) } else { self = .transient }
        }
    }

    /// What one pass has already tried, so no answer of the server makes it go round forever.
    private final class Pass {
        var registrations = 0
        var verified = false
        var startedOver = false
        var askedForProof = false
    }

    /// The installation, made if there is none. Nil when the keychain cannot be used now.
    private func installation(create: Bool) -> Installation? {
        identityLock.lock()
        defer { identityLock.unlock() }
        let (cached, configuration, secrets, unread) = locked { (identity, self.configuration, self.secrets, notesUnread) }
        if let cached { return cached }
        // What the notes say of the installation is looked at only once.
        guard let configuration, let secrets, !unread else { return nil }
        let base = configuration.baseURL.absoluteString
        do {
            var found = try secrets.load()
            // The keychain outlives the app, and its notes do not: an installation in the keychain with no notes is an app
            // that was deleted and installed again. An update keeps the notes.
            let reinstalled = notesWereMissing && found?.appId == configuration.appId
            // The same app at another address, as a build moved to another environment: that server has not heard of the
            // device, and what this one confirmed is sent there again.
            let moved = found?.appId == configuration.appId && found?.baseURL != base
            if found?.appId != configuration.appId {
                guard create else { return nil }
                // Only one that this app made, as its own notes say: the keychain group may be of several apps of the team, and the
                // one of another app is a device that is in use.
                let made = locked { persisted.installationMark }
                if let found, found.mark == made {
                    try farewells.add(found)
                } else if found != nil, made != nil {
                    log.log(.warning, "another app wrote over the device of this one, which starts as a new one: each app needs a keychain group of its own")
                }
                found = Installation.new(appId: configuration.appId, appKey: configuration.appKey, baseURL: base)
                try secrets.save(found!)
            } else if found?.appKey != configuration.appKey || found?.baseURL != base {
                // The service extension reads these from the same item.
                (found!.appKey, found!.baseURL) = (configuration.appKey, base)
                try secrets.save(found!)
            }
            update {
                identity = found
                if reinstalled, persisted.installationMark == nil { noticeReinstallLocked() }
                noticeNewDeviceLocked(found!)
                if moved, persisted.lastReport != nil {
                    log.log(.info, "another address: the device registers there")
                    forgetRegistrationLocked()
                }
            }
            return found
        } catch {
            // A phone just restarted and still locked: the next launch tries again.
            log.log(.warning, "the keychain cannot be used now")
            return nil
        }
    }

    /// Whether the SDK still speaks to this server as this installation.
    private func isCurrentLocked(_ server: PushServer) -> Bool { identity == server.installation }

    private func prepare() -> PushServer? {
        let ready = locked { permissionKnown && !blocked && !persisted.erased && !isErasing }
        guard ready, let installation = installation(create: true) else { return nil }
        update {
            // Once per launch: a login that waited for a proof asks the app for one.
            if let user = persisted.parkedLogin, proofProvider != nil || proofs[user] != nil, !triedParkedLogin {
                triedParkedLogin = true
                persisted.parkedLogin = nil
                appendLocked(.login(user))
            }
        }
        return PushServer(installation: installation, transport: environment.transport)
    }

    /// For what goes apart from the queue, as the Live Activities: the server, once it knows this device
    /// and nothing that was asked before waits. Nil: not now.
    func registeredServer() async -> PushServer? {
        kick()
        await waitUntilIdle()
        return locked {
            guard let identity, !blocked, !isErasing, !persisted.erased, persisted.lastReport != nil, holdLocked() == nil,
                  !persisted.queue.contains(where: { $0.change.isUser }) else {
                return nil
            }
            return PushServer(installation: identity, transport: environment.transport)
        }
    }

    /// The server answered so to something that is not in the queue.
    func deviceIsUnknown() {
        update { forgetRegistrationLocked() }
        kick()
    }

    /// The same device, with its tags and groups, and nobody logged in: whoever was, signed in to the
    /// app that was deleted, and the new one does not know them. An app whose person is still there logs
    /// them in again. A login or logout the app asked for already stays as it is.
    private func noticeReinstallLocked() {
        guard !persisted.queue.contains(where: { $0.change.isUser }), persisted.parkedLogin == nil else { return }
        log.log(.info, "the app was installed again: nobody is logged in")
        appendLocked(.logout)
    }

    /// A backup restored on another phone brings the notes but not the
    /// installation: the server has never heard of this device, although the
    /// notes say that it has.
    private func noticeNewDeviceLocked(_ installation: Installation) {
        let last = persisted.installationMark
        guard last != installation.mark else { return }
        persisted.installationMark = installation.mark
        if last != nil { forgetRegistrationLocked() }
    }

    /// The server knows nothing of this device any more: what it had confirmed
    /// goes back to the front of the queue, to be sent again with the rest.
    private func forgetRegistrationLocked() {
        var front: [PendingChange] = []
        if !persisted.tags.isEmpty { front.append(.tags(set: persisted.tags, remove: [])) }
        front += persisted.groups.sorted().map { .join($0) }
        if let user = persisted.user, persisted.parkedLogin == nil, !persisted.queue.contains(where: { $0.change.isUser }) {
            front.append(.login(user))
        }
        let waiting = persisted.queue
        persisted.queue = []
        front.forEach(appendLocked)
        persisted.queue += waiting
        (persisted.tags, persisted.groups, persisted.user) = ([:], [], nil)
        (persisted.lastReport, persisted.reportedAt) = (nil, 0)
        persisted.registration += 1
    }

    private func syncOnce() async {
        // On every wake of the app, and in the next launch too.
        readNotesLeft()
        if locked({ !blocked && !persisted.erased && holdLocked() != nil }) {
            scheduleRetry(isFailure: false)
            return
        }
        guard var server = prepare() else { return }
        var pass = Pass()
        while true {
            do {
                try await registerIfNeeded(server)
                try await flush(server, pass)
                try await askForInApp(server)
                locked {
                    failures = 0
                    retry?.cancel()
                    retry = nil
                }
                return
            } catch Step.unknownDevice {
                pass.registrations += 1
                guard pass.registrations <= 2 else {
                    log.log(.error, "the server keeps answering that it does not know this device")
                    return
                }
                log.log(.info, "the server does not know this device: registering again, with everything")
                update { forgetRegistrationLocked() }
            } catch Step.verify {
                locked { mustRegister = true }
            } catch Step.replaced {
                guard let next = prepare() else { return }
                (server, pass) = (next, Pass())
            } catch let Step.credentialsRefused(refusal) {
                guard !pass.startedOver, let fresh = startOver(isCertain: refusal.code != nil) else {
                    block(refusal)
                    return
                }
                pass.startedOver = true
                server = fresh
            } catch let Step.blocked(refusal) {
                block(refusal)
                return
            } catch let Step.slowDown(refusal) {
                hold(refusal)
                scheduleRetry()
                return
            } catch {
                scheduleRetry()
                return
            }
        }
    }

    /// Nothing that waits is lost: it goes up once the app or the server is mended.
    private func block(_ refusal: ServerRefusal) {
        update(refused: nil, refusal) { blocked = true }
        log.log(.error, "nothing more is sent until the next launch: check the app id, the app key and the address")
    }

    /// The server holds this id with another secret, which nothing here can mend.
    /// - Parameter isCertain: the server said so. One that sends no code answers the
    ///   same to a wrong app key, so then it is tried seldom: a wrong key must not
    ///   make a new device at every launch.
    private func startOver(isCertain: Bool) -> PushServer? {
        let now = environment.now().timeIntervalSince1970
        let (configuration, secrets, last) = locked { (self.configuration, self.secrets, persisted.rekeyedAt) }
        guard let configuration, let secrets, isCertain || !(0..<30 * 86_400).contains(now - last) else { return nil }
        let new = Installation.new(
            appId: configuration.appId, appKey: configuration.appKey, baseURL: configuration.baseURL.absoluteString)
        guard (try? secrets.save(new)) != nil else { return nil }
        log.log(.warning, "the server refused this installation: starting over as a new device")
        update {
            identity = new
            persisted.rekeyedAt = now
            persisted.installationMark = new.mark
            forgetRegistrationLocked()
        }
        return PushServer(installation: new, transport: environment.transport)
    }

    /// At least what it asks for. Every phone it told at once would come back at once, so each waits
    /// up to half as much again.
    func hold(_ refusal: ServerRefusal) {
        let now = environment.now()
        let asked = refusal.wait(from: now) ?? 60
        let wait = min(max(asked, 1) * (1 + environment.jitter() / 2), Self.maxWait)
        update { persisted.waitUntil = now.timeIntervalSince1970 + wait }
        log.log(.info, "the server asked to slow down (\(refusal.summary)): nothing is sent for \(Int(wait)) seconds")
    }

    private func scheduleRetry(isFailure: Bool = true) {
        locked {
            retry?.cancel()
            retry = nil
            guard var delay = environment.retryDelay(failures) else { return }
            // Up to half as long again, at random: phones that failed together do not come back together.
            delay *= 1 + environment.jitter() / 2
            if let left = holdLocked() { delay = isFailure ? max(delay, left) : left }
            if isFailure { failures += 1 }
            let pause = delay
            if isFailure { log.log(.debug, "trying again in \(Int(pause.rounded())) seconds") }
            retry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                if !Task.isCancelled { self?.kick() }
            }
        }
    }

    /// What to report of this device, and whether the server still has to hear it.
    private func registrationLocked() -> (report: DeviceReport, isNeeded: Bool) {
        let system = environment.system
        let now = environment.now().timeIntervalSince1970
        let zoneWasRefused = persisted.timezoneRefusedAt.map { (0..<86_400).contains(now - $0) } ?? false
        let report = DeviceReport(
            token: token, sandbox: system.isSandbox, language: persisted.language ?? system.preferredLanguage,
            appVersion: system.appVersion, allowed: persisted.optedIn && permission.allowsNotifications,
            timezone: !zoneWasRefused && PushLimits.isTimezone(system.timezone) ? system.timezone : nil)
        // Before the system gives the token, the rest is compared with what was sent.
        var comparable = report
        comparable.token = report.token ?? persisted.lastReport?.token
        // Once a day is enough when nothing changed, and only with somebody there: it tells the server that
        // the app is in use, and the system launching it is not that.
        let isDue = isOpen && !(0..<86_400).contains(now - persisted.reportedAt)
        return (report, mustRegister || comparable != persisted.lastReport || isDue)
    }

    private func registerIfNeeded(_ server: PushServer) async throws {
        let now = environment.now().timeIntervalSince1970
        // As late as it can be known: a launch begins before its first screen shows.
        let isOpen = await environment.system.isOpen()
        var (report, isNeeded) = locked { () -> (DeviceReport, Bool) in
            self.isOpen = isOpen
            return registrationLocked()
        }
        let open = ["X-App-Open": isOpen ? "1" : "0"]
        guard isNeeded, let body = try? JSONEncoder().encode(report) else { return }
        log.log(.debug, "PUT device")
        var answer = await server.send("PUT", ["device"], body, open)
        var zoneRefusedAt: Double?
        if report.timezone != nil, case let .failure(.refused(refusal)) = answer, refusal.refusesAField {
            // A server from before the time zones refuses the field, and one that has them may not
            // know this one. Neither is worth a device that does not register.
            report.timezone = nil
            guard let shorter = try? JSONEncoder().encode(report) else { return }
            answer = await server.send("PUT", ["device"], shorter, open)
            zoneRefusedAt = now
        }
        let sent = report
        guard locked({ isCurrentLocked(server) }) else { throw Step.replaced }
        switch answer {
        case let .success(data):
            if zoneRefusedAt != nil { log.log(.info, "the server does not take the time zone: not sent for a day") }
            let isOurs = update { () -> Bool in
                guard isCurrentLocked(server) else { return false }
                if let zoneRefusedAt { persisted.timezoneRefusedAt = zoneRefusedAt }
                persisted.waitUntil = nil
                var confirmed = sent
                if sent.token == nil, let last = persisted.lastReport?.token {
                    // Sent before, and still the server's unless it says otherwise: Apple
                    // may have told it that the token died, or another device sent it.
                    let held = (try? JSONDecoder().decode(ServerDevice.self, from: data))?.token
                    confirmed.token = held == last ? last : nil
                }
                adoptLocked(data)
                persisted.lastReport = confirmed
                if isOpen { persisted.reportedAt = now }
                mustRegister = false
                return true
            }
            guard isOurs else { throw Step.replaced }
            log.log(.info, "registered")
        case let .failure(.refused(refusal)) where refusal.status == 401:
            let isSecret = refusal.code == nil || refusal.code == ServerRefusal.badDeviceSecret
            throw isSecret ? Step.credentialsRefused(refusal) : Step.blocked(refusal)
        case let .failure(.refused(refusal)) where !PushServer.Failure.refused(refusal).isTransient: throw Step.blocked(refusal)
        case let .failure(failure): throw Step(failure)
        }
    }

    /// The server's own view of the device replaces what was confirmed before:
    /// an app's backend may have changed it, and a login may bring what the
    /// person had on another device. Changes still waiting apply on top.
    private func adoptLocked(_ data: Data) {
        guard let device = try? JSONDecoder().decode(ServerDevice.self, from: data) else { return }
        if let tags = device.tags { persisted.tags = tags.compactMapValues(\.value) }
        if let groups = device.groups { persisted.groups = Set(groups) }
        persisted.user = device.user
        inAppStore.heard(refreshAfter: device.inApp?.value?.refreshAfter)
    }

    // MARK: Messages inside the app

    /// Asks which ones are for this device, when it is time: once in an hour at most, and only
    /// of an app that has some. Nothing else waits for them, so a failure is only for the next time.
    private func askForInApp(_ server: PushServer) async throws {
        guard !locked({ persisted.erased }), let turn = inAppStore.turnToAsk() else { return }
        log.log(.debug, "GET in-app")
        let answer = await server.send("GET", ["in-app"])
        guard locked({ isCurrentLocked(server) }) else { throw Step.replaced }
        switch answer {
        case let .success(data):
            if let answer = InAppAnswer(data) { inAppStore.take(answer, asked: turn) }
        case let .failure(.refused(refusal)) where refusal.slowsDown: throw Step.slowDown(refusal)
        // A server from before them.
        case let .failure(.refused(refusal)) where refusal.status == 404 && refusal.code != ServerRefusal.unknownDevice:
            inAppStore.take(InAppAnswer(), asked: turn)
        case .failure: break
        }
    }

    func refreshInApp() {
        inAppStore.want()
        kick()
    }

    @MainActor private func makeInApp() -> InAppCenter {
        let (system, log, pictures, uptime) = (environment.system, log, environment.inAppPictures, environment.uptime)
        let center = InAppCenter(store: inAppStore, environment: .init(
            now: { uptime().seconds },
            wait: { seconds, work in
                let task = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                    if !Task.isCancelled { work() }
                }
                return { task.cancel() }
            },
            fetch: { await pictures.picture($0) },
            canAsk: { [weak self] in
                guard let self else { return false }
                return self.locked { self.permissionKnown && (self.permission == .notAsked || self.permission == .provisional) }
            },
            ask: { [weak self] in Task { _ = await self?.requestPermission(provisional: false) } },
            open: { system.open($0) }, report: { [weak self] in self?.report(.inApp($0)) }, log: { log.log(.info, $0) }))
        inAppStore.onChange { [weak center] in Task { @MainActor in center?.changed() } }
        inAppStore.onAnotherPerson { [weak center] in Task { @MainActor in center?.anotherPerson() } }
        return center
    }

    private func flush(_ server: PushServer, _ pass: Pass) async throws {
        // Tags go by PATCH, which some networks stop while the rest passes, and no other
        // change depends on them: they wait for the next pass, and the rest goes on.
        var tagsWait = false
        while let item = locked({ () -> QueuedChange? in
            let next = persisted.queue.first { !(tagsWait && $0.change.isTags) }
            inFlight = next?.id
            return next
        }) {
            defer { locked { inFlight = nil } }
            do {
                try await send(item, server, pass)
            } catch Step.transient where item.change.isTags {
                tagsWait = true
            }
        }
        if tagsWait { throw Step.transient }
    }

    private func send(_ item: QueuedChange, _ server: PushServer, _ pass: Pass) async throws {
        struct TagChange: Encodable { let set: [String: PushTagValue]?; let remove: [String]? }
        let (method, path): (String, [String])
        var body: Data?
        var sentProof: String?
        var headers: [String: String] = [:]
        switch item.change {
        case let .tags(set, remove):
            (method, path) = ("PATCH", ["device", "tags"])
            body = try? JSONEncoder().encode(TagChange(set: set.isEmpty ? nil : set, remove: remove.isEmpty ? nil : remove))
        case let .join(group): (method, path) = ("PUT", ["device", "groups", group])
        case let .leave(group): (method, path) = ("DELETE", ["device", "groups", group])
        case let .login(user):
            let found = await proof(for: user, pass)
            guard locked({ isCurrentLocked(server) }) else { throw Step.replaced }
            guard let proof = found else {
                park(item, user)
                return
            }
            sentProof = proof
            (method, path) = ("PUT", ["device", "user"])
            body = try? JSONEncoder().encode(["user": user, "proof": proof])
        case .logout: (method, path) = ("DELETE", ["device", "user"])
        case let .opened(message, button):
            (method, path) = ("POST", ["messages", message, "opened"])
            body = button.flatMap { try? JSONEncoder().encode(["button": $0]) }
            headers["X-Ago"] = ago(item).map(String.init)
        case let .outcome(outcome):
            (method, path) = ("POST", ["device", "outcomes"])
            body = try? JSONEncoder().encode(outcome)
            headers["X-Ago"] = ago(item).map(String.init)
        case let .track(event):
            (method, path) = ("POST", ["device", "events"])
            body = try? JSONEncoder().encode(event)
            headers["X-Ago"] = ago(item).map(String.init)
        case let .received(message):
            // Too late to say anything about the message.
            if let at = item.at, !(0..<Self.maxReceiptAge).contains(environment.now().timeIntervalSince1970 - at) {
                update { persisted.queue.removeAll { $0.id == item.id } }
                return
            }
            (method, path) = ("POST", ["messages", message, "received"])
        case let .inApp(report):
            struct Happened: Encodable { let event: InAppReport.Event, ticket: String, button: String? }
            (method, path) = ("POST", ["in-app", report.campaign, "events"])
            body = try? JSONEncoder().encode(Happened(event: report.event, ticket: report.ticket, button: report.button))
            headers["X-Ago"] = ago(item).map(String.init)
        }

        log.log(.debug, "\(method) \(path.joined(separator: "/"))")
        let answer = await server.send(method, path, body, headers)
        guard locked({ isCurrentLocked(server) }) else { throw Step.replaced }
        switch answer {
        case let .success(data):
            let isOurs = update { () -> Bool in
                guard isCurrentLocked(server) else { return false }
                persisted.queue.removeAll { $0.id == item.id }
                applyLocked(item.change)
                if !item.change.isCount { adoptLocked(data) }
                return true
            }
            guard isOurs else { throw Step.replaced }
            // The server may judge otherwise who this device is for.
            if !item.change.isCount { inAppStore.judgedAgain() }
        // The device said all the events of its day, and is refused until the day ends: to wait for that would hold
        // everything else too.
        case let .failure(.refused(refusal)) where item.change.isTracked && refusal.isOverTheLimit:
            drop(item, refusal)
        case let .failure(failure) where failure.isTransient:
            throw Step(failure)
        case .failure(.offline):
            throw Step.transient
        case let .failure(.refused(refusal)):
            switch (refusal.status, refusal.code) {
            // A server from before the outcomes or the events: everything behind this one would wait for ever.
            case (404, nil) where item.change.isOutcome || item.change.isTracked || item.change.isInApp: drop(item, refusal)
            case (404, nil), (_, ServerRefusal.unknownDevice): throw Step.unknownDevice
            case (_, ServerRefusal.badDeviceSecret): throw Step.credentialsRefused(refusal)
            case (_, ServerRefusal.badAppKey), (_, "unknown_app"): throw Step.blocked(refusal)
            case (401, nil) where !pass.verified:
                pass.verified = true
                throw Step.verify
            case (401, nil), (_, ServerRefusal.badProof):
                // The credentials hold, so it is the change that is refused.
                guard case let .login(user) = item.change else { fallthrough }
                proofRefused(item, user, sentProof, refusal, pass)
            default: drop(item, refusal)
            }
        }
    }

    private func proofRefused(_ item: QueuedChange, _ user: String, _ sent: String?, _ refusal: ServerRefusal, _ pass: Pass) {
        let canTryAnother = locked { () -> Bool in
            // The app may have logged in again meanwhile, with a newer one.
            if let newer = proofs[user], newer != sent { return true }
            proofs[user] = nil
            return proofProvider != nil && !pass.askedForProof
        }
        guard !canTryAnother else { return }
        park(item, user, refusal)
    }

    private func applyLocked(_ change: PendingChange) {
        switch change {
        case let .tags(set, remove):
            remove.forEach { persisted.tags[$0] = nil }
            persisted.tags.merge(set) { $1 }
        case let .join(group): persisted.groups.insert(group)
        case let .leave(group): persisted.groups.remove(group)
        case let .login(user): persisted.user = user
        case .logout: persisted.user = nil
        case .opened, .received, .outcome, .track, .inApp: break
        }
    }

    /// The server will never take it: what the app sees goes back to what the server has.
    private func drop(_ item: QueuedChange, _ refusal: ServerRefusal) {
        update(refused: item.change, refusal) {
            persisted.queue.removeAll { $0.id == item.id }
            refusedSubjects.formUnion(item.change.subjects)
        }
    }

    /// A proof lasts an hour at most, so one made offline may be too old by the
    /// time it can be sent. The app is asked for another, once per pass.
    private func proof(for user: String, _ pass: Pass) async -> String? {
        let now = environment.now().timeIntervalSince1970
        let (kept, provider) = locked { (proofs[user], proofProvider) }
        if let kept, (proofExpiry(kept) ?? .infinity) > now + 5 { return kept }
        guard let provider, !pass.askedForProof else { return nil }
        pass.askedForProof = true
        locked { triedParkedLogin = true }
        guard let fresh = await ask(provider, for: user), !fresh.isEmpty else { return nil }
        locked { proofs[user] = fresh }
        return fresh
    }

    /// Nil also when it takes too long, as a backend that never answers: the queue does not wait for it for ever. If it
    /// does answer later, and the login still waits for a proof, it goes on then.
    private func ask(_ provider: @escaping @Sendable (String) async -> String?, for user: String) async -> String? {
        let limit = environment.proofLimit
        return await withCheckedContinuation { (answer: CheckedContinuation<String?, Never>) in
            let once = Once()
            Task { [weak self] in
                let proof = await provider(user)
                if once.isFirst() { return answer.resume(returning: proof) }
                guard let self, let proof, self.locked({ self.persisted.parkedLogin == user }) else { return }
                self.login(user: user, proof: proof)
            }
            Task { [log] in
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                guard once.isFirst() else { return }
                log.log(.warning, "the app gave no proof for the login in \(Int(limit)) seconds: the rest goes on without it")
                answer.resume(returning: nil)
            }
        }
    }

    /// - Parameter refusal: nil when there was no proof to send.
    private func park(_ item: QueuedChange, _ user: String, _ refusal: ServerRefusal? = nil) {
        let body = { [self] in
            let index = persisted.queue.firstIndex { $0.id == item.id }
            // Somebody logged in or out while this one was on its way: that is the last word.
            let isLast = !persisted.queue.contains { $0.change.isUser && $0.id > item.id }
            if isLast, let index, let other = persisted.user, other != user {
                // Somebody else is still logged in there, and it is not who uses the app now.
                persisted.queue[index] = QueuedChange(id: persisted.nextId, change: .logout)
                persisted.nextId += 1
            } else {
                persisted.queue.removeAll { $0.id == item.id }
            }
            guard isLast else { return }
            persisted.parkedLogin = user
            proofs[user] = nil
        }
        if let refusal { update(refused: item.change, refusal, body) } else { update(body) }
        log.log(.warning, "the login needs a new proof from the app's backend")
    }
}

/// Calls its function the first time only.
final class AnswerOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: (@Sendable (Bool) -> Void)?
    init(_ answer: @escaping @Sendable (Bool) -> Void) { self.answer = answer }
    /// - Returns: whether this was the first.
    @discardableResult
    func give(_ value: Bool) -> Bool {
        lock.lock()
        let call = answer
        answer = nil
        lock.unlock()
        guard let call else { return false }
        call(value)
        return true
    }
}

/// The clock that only goes forward, also while the phone sleeps, and which start of the phone it counts from.
enum PushUptime {
    static func now() -> (seconds: Double, boot: String) {
        (Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000, boot)
    }

    /// Another each time the phone starts. Not the time it started, which moves when the time is changed.
    static let boot: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(cString: bytes)
    }()
}
