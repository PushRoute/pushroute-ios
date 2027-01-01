import Foundation
import XCTest

@testable import Pushroute

/// What an app calls, from `Push` and from Objective-C: each call must do its own work, and not that of its neighbour.
final class PublicFaceTests: XCTestCase {
    private var world: World!
    private var core: PushCore!

    override func setUp() async throws {
        world = World()
        world.system.current = .granted
        core = world.process()
        Push.stand.core = core
        await world.start(core)
        world.server.clearCalls()
    }

    override func tearDown() async throws { Push.stand.core = nil }

    private func called(_ calls: () -> Void) async -> [String] {
        world.server.clearCalls()
        calls()
        await core.waitUntilIdle()
        return world.server.lines
    }

    /// The first answer of a call with a completion handler.
    private func answer<Value>(_ call: (@escaping @Sendable (Value) -> Void) -> Void) async -> Value? {
        let (box, done) = (Box<Value>(), expectation(description: "answered"))
        call { box.add($0); done.fulfill() }
        await fulfillment(of: [done], timeout: 10)
        return box.all.first
    }

    func testEveryKindOfTag() async {
        _ = await called {
            Push.User.addTag("text", "pro")
            Push.User.addTag("whole", 3)
            Push.User.addTag("half", 2.5)
            Push.User.addTag("yes", true)
            Push.User.addTag("list", ["a", "b"])
            Push.User.addTag("day", Date(timeIntervalSince1970: 100.4))
            Push.User.addTag("value", PushTagValue.string("v"))
            Push.User.addTags(["many": 1])
            Push.User.addTags(dictionary: ["bridge": "b"])
        }
        let kept: [String: PushTagValue] = [
            "text": "pro", "whole": 3, "half": 2.5, "yes": true, "list": ["a", "b"], "day": 100, "value": "v", "many": 1, "bridge": "b",
        ]
        XCTAssertEqual(Push.User.tags, kept)
        XCTAssertEqual(Set(world.device.tags.keys), Set(kept.keys))
        XCTAssertEqual(world.device.tags["yes"] as? Bool, true)

        _ = await called {
            Push.User.removeTag("text")
            Push.User.removeTags(["whole", "half"])
        }
        XCTAssertEqual(Set(world.device.tags.keys), Set(kept.keys).subtracting(["text", "whole", "half"]))
    }

    func testGroupsLanguageAndTheSwitch() async {
        _ = await called {
            Push.User.joinGroup("a")
            Push.User.joinGroup("b")
            Push.User.leaveGroup("a")
            Push.User.setLanguage("es-MX")
            Push.optOut()
        }
        XCTAssertEqual(Push.User.groups, ["b"])
        XCTAssertEqual(world.device.groups, ["b"])
        XCTAssertEqual(world.device.fields["language"] as? String, "es-MX")
        XCTAssertFalse(Push.state.isOptedIn)
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, false)
        _ = await called { Push.optIn() }
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
    }

    func testWhoIsLoggedIn() async {
        let first = proof(expiring: world.clock.now.addingTimeInterval(300))
        world.server.accept(proof: first)
        _ = await called { Push.login(userId: "ana", proof: first) }
        XCTAssertEqual(world.device.user, "ana")
        XCTAssertEqual(Push.User.id, "ana")
        XCTAssertEqual(Push.User.loginStatus, .loggedIn)
        XCTAssertEqual(Push.deviceId, world.deviceId)
        _ = await called { Push.logout() }
        XCTAssertNil(world.device.user)
        XCTAssertNil(Push.User.id)
    }

    /// Both names set the same provider, and nil takes it away.
    func testWhoGivesTheProof() async {
        let asked = Box<String>()
        let good = proof(expiring: world.clock.now.addingTimeInterval(300), "good")
        world.server.accept(proof: good)
        Push.onLoginProofNeeded { asked.add("old " + $0); return good }
        Push.setLoginProofProvider { asked.add("new " + $0); return good }
        _ = await called { Push.login(userId: "ana", proof: proof(expiring: world.clock.now.addingTimeInterval(300), "bad")) }
        XCTAssertEqual(asked.all, ["new ana"])
        XCTAssertEqual(world.device.user, "ana")
    }

    func testOutcomesObserversAndRefusals() async {
        let (states, refusals) = (Box<PushState>(), Box<PushRefusal>())
        let watching = Push.addObserver { states.add($0) }
        Push.onChangeRefused { refusals.add($0) }
        let lines = await called { Push.trackOutcome("purchase", value: 9.5, id: "order-1") }
        XCTAssertEqual(lines, ["POST /device/outcomes"])
        XCTAssertEqual(world.server.bodies("POST /device/outcomes"), [["name": "purchase", "value": 9.5, "id": "order-1"]])
        _ = await called { Push.User.addTag("a", 1) }
        XCTAssertEqual(states.all.last?.tags, ["a": 1])
        let before = states.all.count
        watching.cancel()
        _ = await called { Push.User.addTag("a", 2) }
        XCTAssertEqual(states.all.count, before)
        let synced = await Push.synced(timeout: 5)
        XCTAssertTrue(synced)
        XCTAssertTrue(refusals.all.isEmpty)
        world.server.answer("PATCH /device/tags", with: 400, code: "invalid")
        _ = await called { Push.User.addTag("a", 3) }
        XCTAssertEqual(refusals.all.map(\.change.type), ["tags"])
    }

    func testTheSystemsSide() async {
        world.system.current = .notAsked
        let granted = await Push.Notifications.requestPermission()
        XCTAssertTrue(granted)
        XCTAssertEqual(world.system.asked, 1)
        XCTAssertEqual(Push.Notifications.permission, .granted)
        let opened = await Push.Notifications.openSettings()
        XCTAssertTrue(opened)
        XCTAssertEqual(world.system.settingsOpened, 1)
        let numbered = await Push.Notifications.setBadge(4)
        XCTAssertTrue(numbered)
        XCTAssertEqual(world.system.badge, 4)
        world.system.delivered = [["other": "x"]]
        await Push.Notifications.clearAll()
        XCTAssertEqual(world.system.delivered, [["other": "x"]], "of somebody else")
        _ = await called { Push.Notifications.didRegisterForRemoteNotifications(deviceToken: Data([0xAB, 0xCD])) }
        XCTAssertEqual(world.device.fields["token"] as? String, "abcd")
        Push.Notifications.didFailToRegisterForRemoteNotifications(error: URLError(.timedOut))
        XCTAssertTrue(world.logs.lines.contains { $0.0 == .warning && $0.1.contains("no token") })
    }

    func testTheOnesWithACompletionHandlerAnswerOnTheMainThread() async {
        let threads = Box<Bool>()
        let synced = await answer { (done: @escaping @Sendable (Bool) -> Void) in Push.synced(timeout: 5) { threads.add(Thread.isMainThread); done($0) } }
        let granted = await answer { (done: @escaping @Sendable (Bool) -> Void) in
            Push.Notifications.requestPermission { threads.add(Thread.isMainThread); done($0) }
        }
        world.system.settingsCanOpen = false
        let opened = await answer { (done: @escaping @Sendable (Bool) -> Void) in
            Push.Notifications.openSettings { threads.add(Thread.isMainThread); done($0) }
        }
        world.system.badgeTaken = false
        let numbered = await answer { (done: @escaping @Sendable (Bool) -> Void) in
            Push.Notifications.setBadge(1) { threads.add(Thread.isMainThread); done($0) }
        }
        let cleared = await answer { (done: @escaping @Sendable (Bool) -> Void) in
            Push.Notifications.clearAll { threads.add(Thread.isMainThread); done(true) }
        }
        XCTAssertEqual([synced, granted, opened, numbered, cleared], [true, true, false, false, true])
        XCTAssertEqual(threads.all, [true, true, true, true, true])
    }

    func testErasingTellsWhatWentWrong() async {
        world.server.offline = true
        do {
            try await Push.eraseData()
            XCTFail("the server cannot be reached")
        } catch {
            XCTAssertNotNil(Push.deviceId, "nothing changed")
        }
        world.server.offline = false
        let error = await answer { (done: @escaping @Sendable (String) -> Void) in Push.eraseData { done($0.map { "\($0)" } ?? "none") } }
        XCTAssertEqual(error, "none")
        XCTAssertNil(Push.deviceId)
        XCTAssertTrue(world.server.devices.isEmpty)
    }

    func testTheLogGoesToTheAppToo() async {
        let lines = Box<String>()
        Push.setLogLevel(.debug)
        Push.setLogHandler { lines.add("\($0) \($1)") }
        _ = await called { Push.User.addTag("a", 1) }
        core.environment.logger.drain()
        XCTAssertFalse(lines.all.isEmpty)
        let before = lines.all.count
        Push.setLogLevel(.none)
        _ = await called { Push.User.addTag("a", 2) }
        core.environment.logger.drain()
        XCTAssertEqual(lines.all.count, before)
        Push.setLogLevel(.debug)
        Push.setLogHandler(nil)
        _ = await called { Push.User.addTag("a", 3) }
        core.environment.logger.drain()
        XCTAssertEqual(lines.all.count, before)
    }

    /// The one of SwiftUI starts with what is there and follows it.
    @MainActor func testTheStateThatAViewReads() async {
        guard #available(iOS 17.0, macOS 14.0, *) else { return }
        world.deliver = { work in
            if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
        }
        let core = world.process()
        core.changeTags(set: ["a": 1])
        let seen = PushObservableState(core: core)
        XCTAssertEqual(seen.tags, ["a": 1])
        core.setGroup("g", joined: true)
        core.setOptedIn(false)
        XCTAssertEqual(seen.groups, ["g"])
        XCTAssertFalse(seen.isOptedIn)
        XCTAssertEqual(seen.state, core.state)
        XCTAssertEqual(seen.deviceId, core.state.deviceId)
        XCTAssertEqual(seen.permission, core.state.permission)
    }

    // MARK: From Objective-C

    func testObjectiveCReachesTheSame() async {
        let states = Box<Int>()
        let watching = PushObjC.addObserver { states.add(($0["tags"] as? [String: Any])?.count ?? -1) }
        _ = await called {
            PushObjC.addTags(["plan": "pro", "level": 3, "beta": true])
            PushObjC.removeTags(["level"])
            PushObjC.joinGroup("b")
            PushObjC.joinGroup("a")
            PushObjC.leaveGroup("b")
            PushObjC.setLanguage("fr")
            PushObjC.optOut()
        }
        XCTAssertEqual(PushObjC.tags as NSDictionary, ["plan": "pro", "beta": true])
        XCTAssertEqual(PushObjC.groups, ["a"])
        XCTAssertEqual(Set(world.device.tags.keys), ["plan", "beta"])
        XCTAssertEqual(world.device.fields["language"] as? String, "fr")
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, false)
        XCTAssertEqual(PushObjC.state["isOptedIn"] as? Bool, false)
        XCTAssertEqual(PushObjC.deviceId, world.deviceId)
        _ = await called { PushObjC.optIn() }
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
        XCTAssertFalse(states.all.isEmpty)
        let before = states.all.count
        watching.cancel()
        _ = await called { PushObjC.addTags(["more": 1]) }
        XCTAssertEqual(states.all.count, before)
    }

    /// The block may answer twice, by mistake: the second is not heard.
    func testAProofFromObjectiveC() async {
        let good = proof(expiring: world.clock.now.addingTimeInterval(300), "good")
        world.server.accept(proof: good)
        PushObjC.setLoginProofProvider { userId, reply in
            reply(userId == "ana" ? good : nil)
            reply(nil)
        }
        _ = await called { PushObjC.login(userId: "ana", proof: proof(expiring: world.clock.now.addingTimeInterval(300), "bad")) }
        XCTAssertEqual(world.device.user, "ana")
        _ = await called { PushObjC.logout() }
        XCTAssertNil(world.device.user)
    }

    func testAMessageFromObjectiveC() {
        let message = PushObjC.message(userInfo: ["push": ["id": "m1", "receipt": false, "data": ["k": "v"]]])
        XCTAssertEqual(message?["id"] as? String, "m1")
        XCTAssertEqual(message?["data"] as? [String: String], ["k": "v"])
        XCTAssertNil(PushObjC.message(userInfo: ["aps": ["alert": "Hi"]]), "of somebody else")
    }
}
