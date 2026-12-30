import Foundation

/// Tells the server what starts Live Activities on this phone and which ones it shows. It knows
/// nothing of ActivityKit, so it is tested without it.
///
/// Apart from the queue of `PushCore`: that one keeps what somebody chose, in order. Here only the last
/// word on each thing counts, and what is not said in time is worth nothing.
actor ActivityDesk {
    typealias Apply = @Sendable (Data) async -> Void
    /// Takes the activity off the screen, at once.
    typealias End = @Sendable () async -> Void

    /// What the server knows, as far as this phone does.
    struct Notes: Codable, Equatable {
        struct Start: Codable, Equatable { var token: String, channels: Bool, at: Double }
        struct Follow: Codable, Equatable { var type: String, token: String, at: Double, isOfUser: Bool }
        /// Of which installation they are.
        var deviceId: String?
        /// And of which of its registrations: see `Persisted.registration`. Nil in notes of an earlier version.
        var registration: Int?
        var starts: [String: Start] = [:]
        var follows: [String: Follow] = [:]
        /// Who uses the app, to notice when it is another.
        var user: String?
        /// When somebody left.
        var leftAt: Double?
        /// What was of who left and may still be on the screen: it goes as soon as it is seen.
        var ending: [String: Double] = [:]
        /// Those that the app started itself, by when it asked how.
        var own: [String: Double] = [:]
    }

    private struct Shown {
        var type: String
        var token: String
        var apply: Apply
        /// How many times the server did not know the activity.
        var unknown = 0
        var isRefused = false
    }

    private let core: PushCore
    private let storage: any PushStorage
    /// How long to wait after the nth try that did not work. Nil: until the app wakes.
    private let delay: @Sendable (Int) -> TimeInterval?
    private var notes: Notes
    private var types: Set<String> = []
    private var starts: [String: (token: String, channels: Bool)] = [:]
    private var refusedStarts: Set<String> = []
    private var shown: [String: Shown] = [:]
    /// Those that are over, which the server may still believe are here.
    private var over: Set<String> = []
    /// Every activity on the screen, also those that have no token.
    private var enders: [String: End] = [:]
    private var isBusy = false
    private var needsAnother = false
    private var failures = 0
    private var retry: Task<Void, Never>?
    /// The notes could not be read, in a phone still locked: until they are, nothing is written over them.
    private var isUnread: Bool
    /// What was on the screen meanwhile, by type.
    private var presentUnread: [String: [String]] = [:]

    /// The backend may make the activity a moment after the app shows it.
    private static let unknownTries = 5
    /// The server forgets a start token that Apple calls dead: once a day it hears it again.
    private static let startsFor: Double = 86_400
    /// The system ends an activity after eight hours, and shows it four more.
    private static let followsFor: Double = 12 * 3_600
    /// A start for who left may still arrive: Apple holds it for a quarter of an hour.
    private static let startsArriveFor: Double = 3_600

    init(
        core: PushCore, storage: any PushStorage,
        delay: @escaping @Sendable (Int) -> TimeInterval? = { [2, 5, 15, 30, 60, 300].dropFirst($0).first }
    ) {
        (self.core, self.storage, self.delay) = (core, storage, delay)
        // Asked before they are read: a phone unlocked in between only makes them be read twice.
        isUnread = core.isWaitingForNotes
        notes = storage.load().flatMap { try? JSONDecoder().decode(Notes.self, from: $0) } ?? Notes()
    }

    /// True the first time for each type.
    func begins(_ type: String) -> Bool { types.insert(type).inserted }

    func allowsStarts(of type: String, token: String, channels: Bool) async {
        guard PushLimits.isActivityToken(token) else { return }
        starts[type] = (token, channels)
        refusedStarts.remove(type)
        await sync()
    }

    /// The activities of a type that are on the phone at launch: the others that the server had are over.
    func isShowing(_ ids: [String], of type: String) async {
        await readNotesLeft()
        if isUnread { presentUnread[type] = ids }
        changeNotes { notes in notes.ending = notes.ending.filter { ids.contains($0.key) || (0..<Self.startsArriveFor).contains(now() - $0.value) } }
        let gone = notes.follows.filter { $0.value.type == type && !ids.contains($0.key) && shown[$0.key] == nil }
        guard !gone.isEmpty else { return }
        over.formUnion(gone.keys)
        await sync()
    }

    /// An activity is on the screen, with a token or without one yet.
    func appears(_ id: String, end: @escaping End) async {
        await checkUser()
        enders[id] = end
        if notes.ending[id] != nil { await finish(id) }
    }

    /// Takes off the screen what was of somebody who does not use the app any more.
    private func finish(_ id: String) async {
        shown[id] = nil
        if notes.follows[id] != nil { over.insert(id) }
        guard let end = enders.removeValue(forKey: id) else {
            // It may not have been seen yet, at launch: it goes when it is.
            changeNotes { $0.ending[id] = now() }
            return
        }
        changeNotes { $0.ending[id] = nil }
        await end()
    }

    /// Whoever used the app may have left. Then what was theirs goes at once, and what nobody knows whose it is.
    func checkUser() async {
        await readNotesLeft()
        guard !isUnread else { return }
        let user = core.state.userId
        guard user != notes.user else { return }
        let somebodyLeft = notes.user != nil
        changeNotes {
            $0.user = user
            if somebodyLeft { $0.leftAt = now() }
        }
        guard somebodyLeft else { return }
        let unanswered = shown.keys.filter { notes.follows[$0] == nil }
        let theirs = Set(notes.follows.filter(\.value.isOfUser).keys).union(unanswered)
        for id in theirs { await finish(id) }
        if !theirs.isEmpty { await sync() }
    }

    /// Whether a start for who left may still be on its way here.
    private func mayBeOfWhoLeft(_ id: String) -> Bool {
        guard let left = notes.leftAt, notes.own[id] == nil else { return false }
        return (0..<Self.startsArriveFor).contains(now() - left)
    }

    /// - Parameter apply: takes the answer of the server, which is how the activity is now.
    func shows(_ id: String, of type: String, token: String, apply: @escaping Apply) async {
        guard PushLimits.isActivityToken(token) else { return }
        await checkUser()
        // An erased phone has nobody to ask.
        if core.state.deviceId == nil, mayBeOfWhoLeft(id) { return await finish(id) }
        shown[id] = Shown(type: type, token: token, apply: apply)
        over.remove(id)
        await sync()
    }

    func ended(_ id: String) async {
        (shown[id], enders[id]) = (nil, nil)
        guard notes.follows[id] != nil || isUnread else { return }
        over.insert(id)
        await sync()
    }

    /// Once the core knows who uses the app, the notes can be read too.
    private func readNotesLeft() async {
        guard isUnread, !core.isWaitingForNotes else { return }
        isUnread = false
        let early = notes
        if let kept = storage.load().flatMap({ try? JSONDecoder().decode(Notes.self, from: $0) }) {
            notes = kept
            notes.own.merge(early.own) { $1 }
            early.own.keys.forEach { notes.ending[$0] = nil }
        }
        storage.save(try? JSONEncoder().encode(notes))
        let present = presentUnread
        presentUnread = [:]
        for (type, ids) in present {
            over.formUnion(notes.follows.filter { $0.value.type == type && !ids.contains($0.key) && shown[$0.key] == nil }.keys)
        }
        for id in enders.keys where notes.ending[id] != nil { await finish(id) }
    }

    /// The app is about to start this one itself: it is not one that was on its way for somebody who left.
    func isOwn(_ id: String) {
        changeNotes {
            $0.own = $0.own.filter { (0..<Self.followsFor).contains(now() - $0.value) }
            $0.own[id] = now()
            $0.ending[id] = nil
        }
    }

    /// What the server says of an activity. Nil: it did not, in the time there is before an
    /// activity that the app wants to show.
    func ask(_ id: String) async -> Data? {
        isOwn(id)
        guard PushLimits.isId(id), var server = await core.registeredServer() else { return nil }
        server.timeout = 5
        guard case let .success(data) = await server.send("PUT", ["device", "activities", id]) else { return nil }
        return data
    }

    /// After `eraseData`: the server has nothing of this phone, and here nothing stays.
    func forget() async {
        await checkUser()
        isUnread = false
        // In memory only: a start may still be on its way.
        notes = Notes(leftAt: notes.leftAt)
        storage.save(nil)
        over = []
    }

    // MARK: Telling

    /// Says what the server does not know yet. Call it also when the app wakes.
    func sync() async {
        await checkUser()
        guard !isBusy else {
            needsAnother = true
            return
        }
        isBusy = true
        var isDone = true
        repeat {
            needsAnother = false
            isDone = await syncOnce()
        } while needsAnother
        // Lost again while it was told: from the start, after the wait.
        if !isUnread, core.registration != notes.registration ?? 0 { isDone = false }
        isBusy = false
        retry?.cancel()
        retry = nil
        guard !isDone else {
            failures = 0
            return
        }
        let pause = delay(failures)
        failures += 1
        guard let wait = pause else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            if !Task.isCancelled { await self?.sync() }
        }
    }

    /// The device has to register again, and what was told of the activities is told again after it. Not at once when the
    /// last try failed or one is going on: a server that never knows the device would be asked with no pause.
    func registrationLost() async {
        guard !isBusy, failures == 0 else { return }
        await sync()
    }

    private func changeNotes(_ change: (inout Notes) -> Void) {
        let before = notes
        change(&notes)
        if notes != before, !isUnread { storage.save(try? JSONEncoder().encode(notes)) }
    }

    private func now() -> Double { core.environment.now().timeIntervalSince1970 }

    private func newStart() -> (String, String, Bool)? {
        for (type, start) in starts where !refusedStarts.contains(type) {
            if let told = notes.starts[type], told.token == start.token, told.channels == start.channels,
               (0..<Self.startsFor).contains(now() - told.at) { continue }
            return (type, start.token, start.channels)
        }
        return nil
    }

    private func newFollow(except waiting: Set<String>) -> (String, Shown)? {
        shown.first { id, one in
            if one.isRefused || waiting.contains(id) { return false }
            guard let told = notes.follows[id] else { return true }
            return told.token != one.token
        }
    }

    /// What was told before the device had to register again, nobody has any more.
    private func noticeNewRegistration() {
        let registration = core.registration
        guard !isUnread, registration != notes.registration ?? 0 else { return }
        changeNotes { ($0.registration, $0.starts, $0.follows) = (registration, [:], [:]) }
    }

    /// False when something is left to be said later.
    private func syncOnce() async -> Bool {
        noticeNewRegistration()
        guard newStart() != nil || newFollow(except: []) != nil || !over.isEmpty else { return true }
        // Not now is not never: the next wake of the app tries again.
        guard let server = await core.registeredServer() else { return false }
        // The core may have read its notes just now.
        if isUnread { await checkUser() }
        noticeNewRegistration()
        let device = server.installation.deviceId
        if notes.deviceId != device { changeNotes { ($0.deviceId, $0.starts, $0.follows) = (device, [:], [:]) } }
        var waiting: Set<String> = []

        while let (type, token, channels) = newStart() {
            struct Body: Encodable { let token: String, channels: Bool }
            let body = try? JSONEncoder().encode(Body(token: token, channels: channels))
            switch await tell(server, "PUT", ["device", "activity-types", type], body) {
            case .done: changeNotes { $0.starts[type] = .init(token: token, channels: channels, at: now()) }
            case .refused: refusedStarts.insert(type)
            case .later, .unknown: return false
            }
        }
        while let (id, one) = newFollow(except: waiting) {
            let body = try? JSONEncoder().encode(["token": one.token])
            switch await tell(server, "PUT", ["device", "activities", id], body) {
            case let .done(answer):
                struct Whose: Decodable { let forUser: Bool? }
                let isOfUser = (try? JSONDecoder().decode(Whose.self, from: answer))?.forUser ?? false
                changeNotes { $0.follows[id] = .init(type: one.type, token: one.token, at: now(), isOfUser: isOfUser) }
                // It ended, or its person left, while the server answered.
                if shown[id] == nil { over.insert(id) } else { await one.apply(answer) }
            case .unknown where mayBeOfWhoLeft(id):
                await finish(id)
            case .unknown:
                // Somebody may have changed it meanwhile.
                shown[id]?.unknown += 1
                if (shown[id]?.unknown ?? 0) >= Self.unknownTries { shown[id]?.isRefused = true } else { waiting.insert(id) }
            case .refused: shown[id]?.isRefused = true
            case .later: return false
            }
        }
        while let id = over.first {
            switch await tell(server, "DELETE", ["device", "activities", id], nil) {
            case .later: return false
            case .done, .unknown, .refused:
                over.remove(id)
                changeNotes { $0.follows[id] = nil }
            }
        }
        // Nobody said that these ended, and by now they have.
        changeNotes { notes in notes.follows = notes.follows.filter { (0..<Self.followsFor).contains(now() - $0.value.at) } }
        return waiting.isEmpty
    }

    private enum Told {
        case done(Data)
        /// The server has no such activity for this phone.
        case unknown
        case refused
        case later
    }

    private func tell(_ server: PushServer, _ method: String, _ path: [String], _ body: Data?) async -> Told {
        let log = core.environment.logger
        log.log(.debug, "\(method) \(path.joined(separator: "/"))")
        switch await server.send(method, path, body) {
        case let .success(data): return .done(data)
        case .failure(.offline): return .later
        case let .failure(.refused(refusal)):
            if refusal.slowsDown {
                core.hold(refusal)
                return .later
            }
            if refusal.code == ServerRefusal.unknownDevice {
                // Nor what was told of it.
                changeNotes { ($0.starts, $0.follows) = ([:], [:]) }
                core.deviceIsUnknown()
                return .later
            }
            if refusal.code == ServerRefusal.unknownActivity { return .unknown }
            if PushServer.Failure.refused(refusal).isTransient { return .later }
            // Also a server from before the Live Activities, which has no such call.
            log.log(.warning, "the server refused to follow a Live Activity: \(refusal.summary)")
            return .refused
        }
    }
}
