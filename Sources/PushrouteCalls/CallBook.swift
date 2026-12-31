import Foundation
@_spi(PushrouteCalls) import Pushroute

/// The screen of the calls: CallKit, or one of the tests.
@MainActor protocol CallScreen: AnyObject {
    /// - Parameter done: whether it shows. The system does not show a call of somebody blocked, or in a Focus.
    func ring(_ call: PushCall, done: @escaping @MainActor (Bool) -> Void)
    func end(_ uuid: UUID, _ reason: PushCallEnd)
}

/// What the system asks to be done with a call, once. CallKit's, or one of the tests.
@MainActor protocol CallAction {
    /// Of the action, and not of the call.
    var id: UUID { get }
    var isComplete: Bool { get }
    func fulfill()
    func fail()
}

/// The calls of this phone. It knows nothing of PushKit nor of CallKit, so it is tested without them.
///
/// **Every push shows a call**, also one that cannot be read or that is over: Apple ends an app that gets one of these
/// pushes and shows none, and after a few times it sends it no more.
@MainActor final class CallBook {
    private struct Entry {
        let call: PushCall
        var isAnswered = false
        var watch: Task<Void, Never>?
    }

    private let door: PushCallsDoor
    private let screen: any CallScreen
    private let sleep: @Sendable (Double) async -> Void
    /// The answers that the system no longer waits for. It takes nothing said of them.
    private var late: Set<UUID> = []
    private var entries: [UUID: Entry] = [:]
    /// The last ones that are over: the same push may come twice.
    private var over: [UUID] = []
    /// The call ended and it was not the app that did it.
    var onEnd: (PushCall, PushCallEnd) -> Void = { _, _ in }

    /// Apple lets no second push say that a call is over, so the phone asks.
    static let askEvery = 4.0
    private static let remembered = 50

    init(
        door: PushCallsDoor, screen: any CallScreen,
        sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        (self.door, self.screen, self.sleep) = (door, screen, sleep)
    }

    func call(_ uuid: UUID) -> PushCall? { entries[uuid]?.call }

    /// - Parameter done: called once the system has the call, and never before.
    func arrived(_ call: PushCall?, done: @escaping @MainActor () -> Void) {
        guard let call else {
            door.warn("a VoIP push that is no call of the platform was shown and ended")
            let none = PushCall(unreadable: UUID())
            return screen.ring(none) { [screen] _ in
                screen.end(none.uuid, .failed)
                done()
            }
        }
        let uuid = call.uuid
        // It rings already: the system refuses the second one, and that counts as shown.
        if entries[uuid] != nil { return screen.ring(call) { _ in done() } }
        guard !over.contains(uuid) else {
            return screen.ring(call) { [screen] _ in
                screen.end(uuid, .ended)
                done()
            }
        }
        entries[uuid] = Entry(call: call)
        screen.ring(call) { [weak self] shows in
            defer { done() }
            guard let self, self.entries[uuid] != nil else { return }
            guard shows else { return self.finish(uuid, .failed, tellScreen: false) }
            self.watch(uuid)
        }
    }

    /// While it rings: whether it is over, and when nobody answered.
    private func watch(_ uuid: UUID) {
        guard let call = entries[uuid]?.call, entries[uuid]?.isAnswered == false else { return }
        entries[uuid]?.watch = Task { [weak self, sleep] in
            var left = call.ringSeconds
            while left > 0 {
                // At once too: a push may come late.
                guard let self, self.isRinging(uuid) else { return }
                Task { await self.ask(uuid) }
                let wait = min(Self.askEvery, left)
                await sleep(wait)
                left -= wait
            }
            guard let self, self.isRinging(uuid) else { return }
            self.finish(uuid, .unanswered)
        }
    }

    private func isRinging(_ uuid: UUID) -> Bool { !Task.isCancelled && entries[uuid]?.isAnswered == false }

    private func ask(_ uuid: UUID) async {
        struct Now: Decodable { let state: String, reason: String? }
        guard let id = entries[uuid]?.call.id, let answer = await door.ask("GET", ["device", "calls", id]) else { return }
        // Meanwhile somebody may have answered here.
        guard entries[uuid]?.isAnswered == false else { return }
        // It was of who used the app before, or of long ago.
        if answer.status == 404 { return finish(uuid, .ended) }
        guard answer.status == 200, let now = try? JSONDecoder().decode(Now.self, from: answer.body), now.state != "ringing" else { return }
        finish(uuid, now.reason.flatMap(PushCallEnd.init) ?? (now.state == "expired" ? .unanswered : .ended))
    }

    // MARK: What the system asks

    /// The person answered here.
    /// - Parameter connect: the app's. False when it cannot be, or when there is nobody to do it.
    func answer(_ uuid: UUID, _ action: any CallAction, connect: @escaping @MainActor (PushCall) async -> Bool) {
        guard let call = answered(uuid) else { return action.fail() }
        Task {
            let connects = await connect(call)
            if late.remove(action.id) == nil, !action.isComplete {
                // It may have ended while the app connected it.
                if connects, entries[uuid] != nil { action.fulfill() } else { action.fail() }
            }
            if !connects { ended(uuid, .failed) }
        }
    }

    /// The system waited enough for `answer`, and may have ended the call: the app hears that it is over.
    func answerIsLate(_ uuid: UUID, _ action: any CallAction) {
        late.insert(action.id)
        finish(uuid, .failed)
    }

    /// Mute, or hold. What nobody does is refused, so that the screen does not show it as done.
    /// - Parameter tell: the app's. False when there is nobody to do it.
    func change(_ uuid: UUID, _ action: any CallAction, tell: (PushCall) -> Bool) {
        if let call = call(uuid), tell(call) { action.fulfill() } else { action.fail() }
    }

    /// The person said no, or hung up.
    func end(_ uuid: UUID, _ action: any CallAction) {
        hungUp(uuid)
        action.fulfill()
    }

    /// Nil: it is over.
    private func answered(_ uuid: UUID) -> PushCall? {
        entries[uuid]?.isAnswered = true
        entries[uuid]?.watch?.cancel()
        return entries[uuid]?.call
    }

    /// The person said no, or hung up: the screen knows.
    func hungUp(_ uuid: UUID) {
        guard let entry = entries[uuid] else { return }
        finish(uuid, entry.isAnswered ? .ended : .declined, tellScreen: false)
    }

    /// The app says that it is over, by its own connection. It is not told back.
    func ended(_ uuid: UUID, _ reason: PushCallEnd) {
        guard close(uuid) != nil else { return }
        screen.end(uuid, reason)
    }

    /// The system lost every call.
    func reset() { for uuid in Array(entries.keys) { finish(uuid, .failed, tellScreen: false) } }

    private func finish(_ uuid: UUID, _ reason: PushCallEnd, tellScreen: Bool = true) {
        guard let call = close(uuid) else { return }
        if tellScreen { screen.end(uuid, reason) }
        onEnd(call, reason)
    }

    private func close(_ uuid: UUID) -> PushCall? {
        guard let entry = entries.removeValue(forKey: uuid) else { return nil }
        entry.watch?.cancel()
        over = over.suffix(Self.remembered - 1) + [uuid]
        return entry.call
    }
}

/// Tells the server the token that calls come by.
actor CallsDesk {
    private struct Told: Codable { var token: String, installation: String, at: Double }

    private let door: PushCallsDoor
    private let now: @Sendable () -> Double
    private let retries: [Double]
    private var token: String?
    private var isBusy = false
    /// The server forgets one that Apple calls dead: once a day it hears it again.
    private static let toldFor = 86_400.0

    init(
        door: PushCallsDoor, retries: [Double] = [2, 5, 15, 30, 60, 300],
        now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }
    ) {
        (self.door, self.retries, self.now) = (door, retries, now)
    }

    func has(_ token: String) async {
        self.token = token
        await sync()
    }

    /// The system took it back.
    func lost() async {
        token = nil
        door.save(nil)
        _ = await door.ask("DELETE", ["device", "calls"])
    }

    /// Says it if the server does not know it. Call it also when the app wakes.
    func sync() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        for wait in [0] + retries {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            if await tell() { return }
        }
    }

    /// True when there is nothing left to say.
    private func tell() async -> Bool {
        guard let token else { return true }
        let told = door.notes.flatMap { try? JSONDecoder().decode(Told.self, from: $0) }
        if let told, told.token == token, told.installation == door.installation, (0..<Self.toldFor).contains(now() - told.at) { return true }
        guard let answer = await door.ask("PUT", ["device", "calls"], try? JSONEncoder().encode(["token": token])) else { return false }
        // The system gave another one meanwhile.
        guard token == self.token else { return false }
        guard answer.status == 200 || answer.isFinal, let installation = door.installation else {
            door.warn("the server did not take the token of the calls: \(answer.status)")
            return false
        }
        // One that is refused for good, as by a server from before the calls, is said again a day later.
        if answer.isFinal { door.warn("the server does not take the token of the calls: \(answer.status)") }
        door.save(try? JSONEncoder().encode(Told(token: token, installation: installation, at: now())))
        return true
    }
}
