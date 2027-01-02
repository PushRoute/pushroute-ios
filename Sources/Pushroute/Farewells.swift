import Foundation

/// A device that this phone was in another app, until its server has heard that it is not: what that app sends comes to the
/// same token.
struct Farewell: Codable, Equatable, Sendable {
    var installation: Installation
    /// When the phone left it.
    var since: Double
    /// How many times it was said with no answer, and when it is to be said again.
    var tries = 0
    var next = 0.0
}

/// Where they are kept. Tests replace it.
protocol FarewellStore: Sendable {
    func load() throws -> [Farewell]
    func save(_ waiting: [Farewell]) throws
}

/// In the keychain, for they have the secret of each device. An item for each app: several of one team may share the group.
struct KeychainFarewellStore: FarewellStore {
    private let item: KeychainSecretStore

    init(accessGroup: String?) { item = KeychainSecretStore(accessGroup: accessGroup, account: "farewells." + (Bundle.main.bundleIdentifier ?? "")) }

    func load() throws -> [Farewell] { try item.read().flatMap { try? JSONDecoder().decode([Farewell].self, from: $0) } ?? [] }
    func save(_ waiting: [Farewell]) throws { waiting.isEmpty ? try item.delete() : try item.write(JSONEncoder().encode(waiting)) }
}

/// Takes this phone out of the apps it was of before. Nothing waits for it: neither what this app has to say, nor `eraseData`.
///
/// A server that refuses has nothing to forget, or never will. One that does not answer is asked again, each time later, and
/// no more after `life`.
final class Farewells: @unchecked Sendable {
    /// More wait only on a phone that changes of app again and again with no connection.
    static let most = 10
    static let life = 30.0 * 86_400
    static let longestWait = 6.0 * 3_600

    private let environment: PushCore.Environment
    private let lock = NSLock()
    // Everything below is read and written under `lock`.
    private var store: (any FarewellStore)?
    /// What the store has. Nil: not read yet.
    private var known: [Farewell]?
    private var running: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var whenDue: @Sendable () -> Void = {}

    init(environment: PushCore.Environment) { self.environment = environment }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Whoever knows whether they may be said is told when the time of one comes.
    func whenDue(_ tell: @escaping @Sendable () -> Void) { locked { whenDue = tell } }

    func use(_ store: any FarewellStore) { locked { (self.store, known) = (store, nil) } }

    /// Kept before the phone becomes another device, so that none is lost in between. Throws when it cannot be.
    func add(_ installation: Installation) throws {
        try locked {
            var waiting = try waitingLocked()
            guard !waiting.contains(where: { $0.installation.deviceId == installation.deviceId }) else { return }
            waiting.append(Farewell(installation: installation, since: environment.now().timeIntervalSince1970))
            try keepLocked(waiting.suffix(Self.most))
        }
    }

    /// Says those whose time has come, on its own. One that is added meanwhile waits for the next time.
    /// - Parameter current: the device that this phone is, which is never one of them.
    func kick(current: String?) {
        locked {
            guard let kept = try? waitingLocked() else { return }
            let waiting = kept.filter { $0.installation.deviceId != current }
            if waiting.count < kept.count {
                // Also when it cannot be written: a goodbye to the device in use would leave the phone without notifications.
                known = waiting
                try? store?.save(waiting)
            }
            guard running == nil, !waiting.isEmpty else { return }
            let now = Set(waiting.map(\.installation.deviceId))
            running = Task { await self.run(now) }
        }
    }

    func waitUntilIdle() async { while let task = locked({ running }) { await task.value } }

    private func run(_ those: Set<String>) async {
        var left = those
        while let one = nextOrEnd(of: left) {
            left.remove(one.deviceId)
            let answer = await PushServer(installation: one, transport: environment.transport).send("DELETE", ["device"])
            settle(one, answer)
        }
    }

    private func nextOrEnd(of left: Set<String>) -> Installation? {
        locked {
            let now = environment.now().timeIntervalSince1970
            let waiting = known ?? []
            // A clock set back does not make the wait longer.
            let due = waiting.first { left.contains($0.installation.deviceId) && !(0..<86_400).contains($0.next - now) }
            if let due { return due.installation }
            running = nil
            timer?.cancel()
            timer = waiting.map(\.next).min().map { next in
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(min(max(next - now, 1), 86_400) * 1_000_000_000))
                    if !Task.isCancelled, let self { self.locked { self.whenDue }() }
                }
            }
            return nil
        }
    }

    private func settle(_ one: Installation, _ answer: Result<Data, PushServer.Failure>) {
        locked {
            var waiting = known ?? []
            guard let index = waiting.firstIndex(where: { $0.installation.deviceId == one.deviceId }) else { return }
            if case let .failure(failure) = answer, failure.isTransient {
                let now = environment.now()
                var again = waiting[index]
                again.since = min(again.since, now.timeIntervalSince1970)
                var wait = min(30 * pow(2, Double(again.tries)), Self.longestWait) * (1 + environment.jitter() / 2)
                if case let .refused(refusal) = failure { wait = min(max(wait, refusal.wait(from: now) ?? 0), 86_399) }
                again.tries += 1
                again.next = now.timeIntervalSince1970 + wait
                waiting[index] = again
                if now.timeIntervalSince1970 - again.since >= Self.life {
                    waiting.remove(at: index)
                    environment.logger.log(.warning, "the server of an earlier app never answered: it is not asked to erase this phone any more")
                }
            } else {
                waiting.remove(at: index)
            }
            // What could not be kept is said again in the next launch, which does no harm.
            known = waiting
            try? store?.save(waiting)
        }
    }

    private func waitingLocked() throws -> [Farewell] {
        if let known { return known }
        let found = try store?.load() ?? []
        known = found
        return found
    }

    private func keepLocked(_ waiting: [Farewell]) throws {
        try store?.save(waiting)
        known = waiting
    }
}
