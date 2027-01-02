import Foundation
import XCTest

@testable import Pushroute

final class RegistrationTests: XCTestCase {
    func testTheFirstLaunchRegistersWithTheContractsBodyAndHeaders() async throws {
        let world = World()
        let core = await world.launch()

        XCTAssertEqual(world.server.lines, ["PUT /device"])
        let call = try XCTUnwrap(world.server.calls.first)
        let installation = try XCTUnwrap(world.secrets.item)
        XCTAssertEqual(call.headers["X-App-Key"], "pk_demo")
        XCTAssertEqual(call.headers["X-Device-Id"], installation.deviceId)
        XCTAssertEqual(call.headers["X-Device-Secret"], installation.secret)
        XCTAssertEqual(call.headers["Content-Type"], "application/json")
        XCTAssertTrue(PushLimits.isId(installation.deviceId) && installation.deviceId.count >= 16)
        XCTAssertGreaterThanOrEqual(installation.secret.count, 32)
        XCTAssertEqual(Set(call.json.keys), ["platform", "sandbox", "language", "appVersion", "allowed", "timezone"])
        XCTAssertEqual(call.json["platform"] as? String, "ios")
        XCTAssertEqual(call.json["sandbox"] as? Bool, true)
        XCTAssertEqual(call.json["language"] as? String, "en-US")
        XCTAssertEqual(call.json["appVersion"] as? String, "1.2.3")
        XCTAssertEqual(call.json["timezone"] as? String, "America/Sao_Paulo")
        XCTAssertEqual(call.json["allowed"] as? Bool, false)
        XCTAssertEqual(core.state.deviceId, installation.deviceId)
        XCTAssertTrue(core.state.isRegistered)
        // What the extension needs is in the same keychain item.
        XCTAssertEqual(installation.appId, "demo")
        XCTAssertEqual(installation.baseURL, "https://push.example.test")
    }

    func testLaunchNeverAsksForThePermission() async {
        let world = World()
        let core = await world.launch()
        XCTAssertEqual(world.system.asked, 0)
        XCTAssertEqual(core.state.permission, .notAsked)
        // Asking for the token shows nothing.
        XCTAssertEqual(world.system.tokenRequests, 1)
    }

    func testTheTokenAndThePermissionGoUpWhenTheyArrive() async {
        let world = World()
        let core = await world.launch()
        let granted = await core.requestPermission(provisional: false)
        core.received(deviceToken: Data([0xAB, 0xCD, 0x01]))
        await core.waitUntilIdle()
        XCTAssertTrue(granted)
        XCTAssertEqual(world.system.asked, 1)
        XCTAssertEqual(core.state.permission, .granted)
        XCTAssertEqual(world.device.fields["token"] as? String, "abcd01")
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
    }

    func testADeniedPermissionIsReportedAsNotAllowed() async {
        let world = World()
        world.system.answer = false
        let core = await world.launch()
        let granted = await core.requestPermission(provisional: false)
        await core.waitUntilIdle()
        XCTAssertFalse(granted)
        XCTAssertEqual(core.state.permission, .denied)
        XCTAssertFalse(core.state.isSubscribed)
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, false)
    }

    func testCriticalAlertsAreAskedForOnlyWhenTheAppSaysSo() async {
        let world = World()
        let core = await world.launch()
        _ = await core.requestPermission(provisional: false)
        XCTAssertEqual(world.system.askedCritical, 0)
        let granted = await core.requestPermission(provisional: false, critical: true)
        await core.waitUntilIdle()
        XCTAssertTrue(granted)
        XCTAssertEqual([world.system.asked, world.system.askedCritical], [2, 1])
        XCTAssertEqual(core.state.permission, .granted)
    }

    func testAProvisionalPermissionAllows() async {
        let world = World()
        let core = await world.launch()
        _ = await core.requestPermission(provisional: true)
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.permission, .provisional)
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
    }

    func testItRegistersAtMostOnceADayWhenNothingChanged() async {
        let world = World()
        let first = await world.launch()
        first.received(deviceToken: Data([1, 2, 3]))
        await first.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device"])

        // The same day: nothing, also before the system gives the token again.
        world.clock.advance(3600)
        let second = await world.launch()
        await second.refresh()
        second.received(deviceToken: Data([1, 2, 3]))
        await second.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 2)

        // The next day: once.
        world.clock.advance(86_400)
        let third = await world.launch()
        await sync(third)
        XCTAssertEqual(world.server.lines.count, 3)
        XCTAssertNil(world.server.calls[2].json["token"], "the token was not handed over in this launch")
        XCTAssertEqual(world.device.fields["token"] as? String, "010203", "the server keeps the one it had")

        // A change is not made to wait.
        third.received(deviceToken: Data([9, 9]))
        await third.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 4)
        third.setLanguage("es-MX")
        await third.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 5)
        XCTAssertEqual(world.device.fields["language"] as? String, "es-MX")
        XCTAssertEqual(third.state.language, "es-MX")
    }

    func testInitializeIsIdempotent() async {
        let world = World()
        let core = await world.launch()
        XCTAssertFalse(core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: world.baseURL)))
        await sync(core)
        XCTAssertEqual(world.server.lines, ["PUT /device"])
    }

    func testCallsBeforeInitializeAreKeptAndSentAfterIt() async {
        let world = World()
        let core = world.process()
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        core.kick()
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.tags, ["plan": "pro"])
        XCTAssertEqual(core.state.groups, ["offers"])
        XCTAssertTrue(world.server.calls.isEmpty)

        await world.start(core)
        XCTAssertEqual(world.server.lines, ["PUT /device", "PATCH /device/tags", "PUT /device/groups/offers"])
        XCTAssertFalse(core.state.hasPendingChanges)
    }

    func testALockedKeychainIsNotTakenForANewPhone() async {
        let world = World()
        _ = await world.launch()
        let id = world.deviceId
        world.server.clearCalls()

        world.secrets.isLocked = true
        world.clock.advance(2 * 86_400)
        let core = await world.launch()
        XCTAssertTrue(world.server.calls.isEmpty)
        XCTAssertNil(core.state.deviceId)

        world.secrets.isLocked = false
        await sync(core)
        XCTAssertEqual(world.server.lines, ["PUT /device"])
        XCTAssertEqual(world.deviceId, id)
    }

    func testAReinstalledAppGetsBackWhatTheServerKept() async {
        let world = World()
        let first = await world.launch()
        first.changeTags(set: ["plan": "pro", "level": 3, "beta": true, "topics": ["a", "b"]])
        first.setGroup("offers", joined: true)
        await first.waitUntilIdle()

        // Deleting the app loses the notes and keeps the keychain.
        world.storage = FakeStorage()
        let second = await world.launch()
        XCTAssertEqual(second.state.tags, ["plan": "pro", "level": 3, "beta": true, "topics": ["a", "b"]])
        XCTAssertEqual(second.state.groups, ["offers"])
        XCTAssertEqual(world.server.devices.count, 1)
    }

    func testWhatAnAppsBackendChangedShowsAtTheNextRegistration() async {
        let world = World()
        let core = await world.launch()
        world.server.change(world.deviceId) { $0.tags = ["tier": "gold", "odd": ["nested": 1]]; $0.groups = ["vip"] }
        world.clock.advance(86_400)
        await sync(core)
        // A value of a kind this version does not know is skipped, not fatal.
        XCTAssertEqual(core.state.tags, ["tier": "gold"])
        XCTAssertEqual(core.state.groups, ["vip"])
    }
}

final class ChangeTests: XCTestCase {
    func testOfflineChangesAreQueuedAndSentInOrder() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.offline = true

        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        core.changeTags(set: ["level": 2])
        core.setGroup("news", joined: true)
        core.changeTags(remove: ["plan"])
        await core.waitUntilIdle()
        // It shows at once.
        XCTAssertEqual(core.state.tags, ["level": 2])
        XCTAssertEqual(core.state.groups, ["offers", "news"])
        XCTAssertTrue(core.state.hasPendingChanges)

        // And survives the app being closed.
        let next = await world.launch()
        XCTAssertEqual(next.state.tags, ["level": 2])
        world.server.offline = false
        await sync(next)
        XCTAssertEqual(world.server.lines, [
            "PATCH /device/tags", "PUT /device/groups/offers", "PATCH /device/tags", "PUT /device/groups/news",
            "PATCH /device/tags",
        ])
        XCTAssertEqual(world.device.tags as NSDictionary, ["level": 2])
        XCTAssertEqual(world.device.groups, ["offers", "news"])
        XCTAssertFalse(next.state.hasPendingChanges)
        XCTAssertEqual(next.state.tags, ["level": 2])
    }

    func testTagChangesInARowTravelAsOne() async throws {
        let world = World()
        var core = await world.launch()
        core.changeTags(set: ["old": "x", "keep": 1])
        await core.waitUntilIdle()
        world.server.clearCalls()

        // Made before the SDK is set up, so nothing is on its way meanwhile.
        core = world.process()
        core.changeTags(set: ["a": "1", "b": 2.5])
        core.changeTags(remove: ["a", "old", "never-there"])
        core.changeTags(set: ["old": true, "list": ["x", "y"]])
        core.changeTags(set: ["keep": 1]) // already so
        await world.start(core)

        XCTAssertEqual(world.server.lines, ["PATCH /device/tags"])
        let body = try XCTUnwrap(world.server.calls.first).json
        XCTAssertEqual(body["set"] as? NSDictionary, ["b": 2.5, "old": true, "list": ["x", "y"]])
        // Also the one that does not show: the app's backend may have added it.
        XCTAssertEqual(body["remove"] as? [String], ["a", "never-there"])
        XCTAssertEqual(core.state.tags, ["keep": 1, "b": 2.5, "old": true, "list": ["x", "y"]])
        XCTAssertEqual(world.device.tags as NSDictionary, ["keep": 1, "b": 2.5, "old": true, "list": ["x", "y"]])
    }

    func testTheLastWordOnAGroupIsTheOnlyOneSent() async {
        let world = World()
        var core = await world.launch()
        core.setGroup("was in", joined: true)
        await core.waitUntilIdle()
        world.server.clearCalls()
        // Made before the SDK is set up, so nothing is on its way meanwhile.
        core = world.process()

        core.setGroup("a/b", joined: true)
        core.setGroup("a/b", joined: false) // never joined: nothing to send
        core.setGroup("was in", joined: false)
        core.setGroup("was in", joined: true) // back where it was
        core.setGroup("new", joined: true)
        core.setGroup("new", joined: true)
        core.setGroup("gone", joined: false) // not a member, as far as is known here
        await world.start(core)

        XCTAssertEqual(world.server.lines, ["PUT /device/groups/new", "DELETE /device/groups/gone"])
        XCTAssertEqual(core.state.groups, ["was in", "new"])

        // Any text is a name: it travels escaped.
        core.setGroup("a/b ñ", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.groups, ["was in", "new", "a/b ñ"])
        core.setGroup("a/b ñ", joined: false)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.groups, ["was in", "new"])
    }

    func testWhatTheServerWouldRefuseIsNotQueued() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        core.changeTags(set: [
            "": "x", String(repeating: "k", count: 65): "x", "long": .string(String(repeating: "x", count: 257)),
            "nan": .number(.nan), "list": .list(Array(repeating: "x", count: 51)),
        ])
        core.setGroup("", joined: true)
        core.setGroup(String(repeating: "g", count: 65), joined: true)
        core.setGroup("..", joined: true)
        core.login(user: "", proof: "p")
        core.setLanguage("")
        await core.waitUntilIdle()
        XCTAssertTrue(world.server.calls.isEmpty)
        XCTAssertEqual(core.state.tags, [:])
        XCTAssertEqual(core.state.groups, [])

        var many: [String: PushTagValue] = [:]
        for index in 0..<101 { many["k\(index)"] = .number(Double(index)) }
        core.changeTags(set: many)
        await core.waitUntilIdle()
        XCTAssertTrue(world.server.calls.isEmpty)
    }

    func testAChangeTheServerRefusesIsDroppedAndTheRestGoesOn() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.answer("PATCH /device/tags", with: 400)
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PATCH /device/tags", "PUT /device/groups/offers"])
        // The app sees what the server has.
        XCTAssertEqual(core.state.tags, [:])
        XCTAssertEqual(core.state.groups, ["offers"])
        XCTAssertFalse(core.state.hasPendingChanges)
    }

    func testAServerInTroubleIsTriedAgainLater() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.answer("PATCH", with: 503)
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        XCTAssertTrue(core.state.hasPendingChanges)
        await sync(core)
        XCTAssertEqual(world.server.lines, ["PATCH /device/tags", "PATCH /device/tags"])
        XCTAssertFalse(core.state.hasPendingChanges)
    }

    func testOptingOutAndInIsThePersonsOwnSwitch() async {
        let world = World()
        world.system.current = .granted
        let core = await world.launch()
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)

        core.setOptedIn(false)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, false)
        XCTAssertFalse(core.state.isOptedIn)
        XCTAssertFalse(core.state.isSubscribed)
        XCTAssertEqual(core.state.permission, .granted)

        // It is remembered.
        let next = await world.launch()
        XCTAssertFalse(next.state.isOptedIn)
        next.setOptedIn(true)
        await next.waitUntilIdle()
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device", "PUT /device"])
    }

    func testObserversHearOfEveryChange() async {
        let world = World()
        let core = await world.launch()
        let seen = LogLines()
        let observation = core.observe { seen.add(.info, $0.tags.keys.sorted().joined(separator: ",")) }
        core.changeTags(set: ["a": 1])
        await core.waitUntilIdle()
        XCTAssertEqual(seen.lines.first?.1, "a")
        let count = seen.lines.count
        observation.cancel()
        core.changeTags(set: ["b": 1])
        await core.waitUntilIdle()
        XCTAssertEqual(seen.lines.count, count)
    }

    func testOfChangesMadeAtOnceOnSeveralThreadsAnObserverEndsWithTheNewestState() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        let last = Last()
        let observation = core.observe { last.value = $0 }
        defer { observation.cancel() }
        for round in 0..<30 {
            DispatchQueue.concurrentPerform(iterations: 4) { n in core.changeTags(set: ["t\(n)": .string("\(round)")]) }
            await core.waitUntilIdle()
            // What was queued for the main thread before this is told by now.
            await MainActor.run {}
            XCTAssertEqual(last.value, core.state, "round \(round)")
        }
    }
}

/// The state an observer heard last.
private final class Last: @unchecked Sendable {
    private let lock = NSLock()
    private var held: PushState?
    var value: PushState? {
        get { lock.lock(); defer { lock.unlock() }; return held }
        set { lock.lock(); held = newValue; lock.unlock() }
    }
}

final class LoginTests: XCTestCase {
    func testLoginAndLogout() async throws {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)

        core.login(user: "user-1", proof: good)
        XCTAssertEqual(core.state.userId, "user-1")
        XCTAssertEqual(core.state.loginStatus, .pending)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device/user"])
        XCTAssertEqual(world.server.calls[0].json as NSDictionary, ["user": "user-1", "proof": good])
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
        XCTAssertEqual(world.device.user, "user-1")

        // The same login at every launch costs nothing.
        core.login(user: "user-1", proof: good)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 1)

        core.logout()
        XCTAssertNil(core.state.userId)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device/user", "DELETE /device/user"])
        XCTAssertNil(world.device.user)
        XCTAssertEqual(core.state.loginStatus, .loggedOut)

        core.logout()
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 2)
    }

    func testALoginMadeOfflineGoesUpWhenTheConnectionReturns() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.offline = true
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)

        core.changeTags(set: ["a": 1])
        core.login(user: "user-1", proof: good)
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.loginStatus, .pending)

        world.server.offline = false
        await sync(core)
        XCTAssertEqual(world.server.lines, ["PATCH /device/tags", "PUT /device/user"])
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
    }

    func testAnotherLoginOrALogoutReplacesTheOneStillWaiting() async {
        let world = World()
        _ = await world.launch()
        world.server.clearCalls()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)

        // Made before the SDK is set up, so nothing is on its way meanwhile.
        var core = world.process()
        core.login(user: "user-1", proof: good)
        core.login(user: "user-2", proof: good)
        core.logout()
        XCTAssertNil(core.state.userId)
        await world.start(core)
        XCTAssertTrue(world.server.calls.isEmpty, "it was never logged in: there is nothing to undo")

        core = world.process()
        core.login(user: "user-1", proof: good)
        core.login(user: "user-2", proof: good)
        await world.start(core)
        XCTAssertEqual(world.server.lines, ["PUT /device/user"])
        XCTAssertEqual(world.device.user, "user-2")
    }

    func testAProofTooOldByTheTimeItCanBeSentIsAskedForAgain() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.offline = true
        core.login(user: "user-1", proof: proof(expiring: world.clock.now + 600, "old"))
        await core.waitUntilIdle()

        // Two hours without connection, and no way to get another proof.
        world.clock.advance(7200)
        world.server.offline = false
        await sync(core)
        XCTAssertFalse(world.server.lines.contains("PUT /device/user"), "an expired proof is not worth a call")
        XCTAssertEqual(core.state.loginStatus, .needsProof)
        XCTAssertEqual(core.state.userId, "user-1")

        // The app's backend makes a new one.
        let fresh = proof(expiring: world.clock.now + 600, "fresh")
        world.server.accept(proof: fresh)
        core.setProofProvider { user in user == "user-1" ? fresh : nil }
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
        XCTAssertEqual(world.device.user, "user-1")
    }

    func testARefusedProofIsNotSentAgain() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        core.login(user: "user-1", proof: "not-a-proof")
        core.changeTags(set: ["a": 1])
        await core.waitUntilIdle()
        // One registration in between tells a bad proof from bad credentials.
        XCTAssertEqual(world.server.lines, ["PUT /device/user", "PUT /device", "PUT /device/user", "PATCH /device/tags"])
        XCTAssertEqual(core.state.loginStatus, .needsProof)
        XCTAssertEqual(world.secrets.item?.deviceId, world.deviceId)

        world.server.clearCalls()
        await sync(core)
        XCTAssertTrue(world.server.calls.isEmpty)

        // The app logs in again with a good one.
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        core.login(user: "user-1", proof: good)
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
    }

    func testTheProofIsNeverWrittenToTheDevice() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.login(user: "user-1", proof: "the-proof-itself")
        await core.waitUntilIdle()
        let notes = String(decoding: world.storage.load() ?? Data(), as: UTF8.self)
        XCTAssertTrue(notes.contains("user-1"))
        XCTAssertFalse(notes.contains("the-proof-itself"))
    }
}

final class RecoveryTests: XCTestCase {
    private func settled(_ world: World) async -> PushCore {
        world.system.current = .granted
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        core.received(deviceToken: Data([0xAA, 0xBB]))
        core.changeTags(set: ["plan": "pro", "level": 3])
        core.setGroup("offers", joined: true)
        core.setGroup("news", joined: true)
        core.login(user: "user-1", proof: good)
        await core.waitUntilIdle()
        world.server.clearCalls()
        return core
    }

    func testA404MakesTheDeviceRegisterAgainWithEverything() async {
        let world = World()
        let core = await settled(world)
        world.server.forgetEverything()
        let fresh = proof(expiring: world.clock.now + 600, "fresh")
        world.server.accept(proof: fresh)
        core.setProofProvider { _ in fresh }

        core.setGroup("late", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, [
            "PUT /device/groups/late", "PUT /device", "PATCH /device/tags", "PUT /device/groups/news",
            "PUT /device/groups/offers", "PUT /device/user", "PUT /device/groups/late",
        ])
        XCTAssertEqual(world.device.tags as NSDictionary, ["plan": "pro", "level": 3])
        XCTAssertEqual(world.device.groups, ["offers", "news", "late"])
        XCTAssertEqual(world.device.user, "user-1")
        XCTAssertEqual(world.device.fields["token"] as? String, "aabb")
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
        XCTAssertFalse(core.state.hasPendingChanges)
    }

    func testWithoutAWayToGetAProofTheLoginWaitsAndTheRestIsRestored() async {
        let world = World()
        let core = await settled(world)
        world.server.forgetEverything()
        // The proof of an hour ago is too old to send again.
        world.clock.advance(7200)
        core.changeTags(set: ["extra": true])
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.tags as NSDictionary, ["plan": "pro", "level": 3, "extra": true])
        XCTAssertEqual(world.device.groups, ["offers", "news"])
        XCTAssertNil(world.device.user)
        XCTAssertEqual(core.state.userId, "user-1")
        XCTAssertEqual(core.state.loginStatus, .needsProof)
    }

    func testAnOpeningAnsweredWith404AlsoRegistersAgain() async {
        let world = World()
        let core = await settled(world)
        core.logout()
        await core.waitUntilIdle()
        world.server.forgetEverything()
        world.server.clearCalls()
        core.clicked(userInfo: ["push": ["id": "m1"]], button: nil)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines.first, "POST /messages/m1/opened")
        XCTAssertEqual(world.server.lines.last, "POST /messages/m1/opened")
        XCTAssertEqual(world.server.events, ["m1 opened"])
        XCTAssertEqual(world.device.groups, ["offers", "news"])
    }

    func testAServerThatNeverKnowsTheDeviceDoesNotMakeItGoRoundForEver() async {
        let world = World()
        let core = await settled(world)
        for _ in 0..<10 { world.server.answer("PUT /device/groups/late", with: 404) }
        core.setGroup("late", joined: true)
        await core.waitUntilIdle()
        XCTAssertLessThan(world.server.calls.count, 30)
    }

    func testABackupRestoredOnANewPhoneRegistersItWithEverything() async {
        let world = World()
        let old = await settled(world)
        let oldId = world.deviceId
        _ = old

        // The notes came with the backup; the keychain item did not.
        world.secrets = FakeSecrets()
        world.clock.advance(60)
        let core = await world.launch()
        XCTAssertNotEqual(world.deviceId, oldId)
        XCTAssertEqual(world.server.lines, [
            "PUT /device", "PATCH /device/tags", "PUT /device/groups/news", "PUT /device/groups/offers",
        ])
        XCTAssertEqual(world.server.calls[0].headers["X-Device-Id"], world.deviceId)
        XCTAssertNil(world.server.calls[0].json["token"], "the other phone's token is not this one's")
        XCTAssertEqual(world.device.tags as NSDictionary, ["plan": "pro", "level": 3])
        XCTAssertEqual(world.device.groups, ["offers", "news"])
        XCTAssertEqual(core.state.tags, ["plan": "pro", "level": 3])
        // The login needs a proof made now.
        XCTAssertEqual(core.state.userId, "user-1")
        XCTAssertEqual(core.state.loginStatus, .needsProof)
        // The old phone keeps its own record.
        XCTAssertEqual(world.server.devices[oldId]?.user, "user-1")
    }

    func testAnInstallationTheServerHoldsWithAnotherSecretStartsOverOnce() async {
        let world = World()
        let core = await settled(world)
        let oldId = world.deviceId
        world.server.change(oldId) { $0.secret = String(repeating: "z", count: 40) }
        world.clock.advance(86_400)
        await sync(core)
        XCTAssertNotEqual(world.deviceId, oldId)
        XCTAssertEqual(Array(world.server.lines.prefix(3)), ["PUT /device", "PUT /device", "PATCH /device/tags"])
        XCTAssertEqual(world.device.groups, ["offers", "news"])
        XCTAssertEqual(core.state.deviceId, world.deviceId)
    }

    func testAWrongAppKeyStopsInsteadOfMakingDevicesForEver() async {
        let world = World()
        world.appKey = "pk_wrong"
        let core = await world.launch()
        let first = world.secrets.item?.deviceId
        // One new installation is tried, since the answer does not say what is wrong.
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device"])
        core.changeTags(set: ["a": 1])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 2, "nothing more in this launch")
        XCTAssertEqual(core.state.tags, ["a": 1])

        let next = await world.launch()
        XCTAssertEqual(world.server.lines.count, 3, "and no third installation at the next one")
        XCTAssertEqual(world.secrets.item?.deviceId, first)
        XCTAssertEqual(next.state.deviceId, first)
        XCTAssertTrue(world.server.devices.isEmpty)

        // The key is fixed in a later version: what waited goes up.
        world.appKey = "pk_demo"
        let fixed = await world.launch()
        XCTAssertEqual(world.device.tags as NSDictionary, ["a": 1])
        XCTAssertFalse(fixed.state.hasPendingChanges)
    }

    func testA401ToAChangeIsCheckedWithARegistration() async {
        let world = World()
        let core = await settled(world)
        world.server.answer("PUT /device/groups/x", with: 401)
        world.server.answer("PUT /device/groups/x", with: 401)
        core.setGroup("x", joined: true)
        core.setGroup("y", joined: true)
        await core.waitUntilIdle()
        // The credentials hold, so the change is what was refused: dropped, and the rest goes on.
        XCTAssertEqual(world.server.lines, [
            "PUT /device/groups/x", "PUT /device", "PUT /device/groups/x", "PUT /device/groups/y",
        ])
        XCTAssertEqual(core.state.groups, ["offers", "news", "y"])
    }

    func testAnUnknownAppStops() async {
        let world = World()
        let core = world.process()
        core.configure(PushConfiguration(appId: "other", appKey: "pk_demo", baseURL: world.baseURL))
        await core.refresh()
        core.changeTags(set: ["a": 1])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.calls.count, 1)
    }

    func testABackendThatDoesNotAnswerWithAProofStopsNothingElse() async throws {
        let world = World()
        world.proofLimit = 0.05
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        let late = Box<CheckedContinuation<String?, Never>>()
        core.setProofProvider { _ in await withCheckedContinuation { late.add($0) } }
        core.login(user: "user-1", proof: proof(expiring: world.clock.now - 60))
        core.changeTags(set: ["plan": "pro"])
        for _ in 0..<500 where world.device.tags.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(world.device.tags as NSDictionary, ["plan": "pro"])
        XCTAssertEqual(core.state.loginStatus, .needsProof)

        // It answers in the end, and the login goes on.
        XCTAssertEqual(late.all.count, 1)
        late.all.forEach { $0.resume(returning: good) }
        for _ in 0..<500 where world.device.user == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(world.device.user, "user-1")
    }

    func testAProofThatComesAfterTheLogoutLogsNobodyIn() async throws {
        let world = World()
        world.proofLimit = 0.05
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        let late = Box<CheckedContinuation<String?, Never>>()
        core.setProofProvider { _ in await withCheckedContinuation { late.add($0) } }
        core.login(user: "user-1", proof: proof(expiring: world.clock.now - 60))
        for _ in 0..<500 where core.state.loginStatus != .needsProof { try await Task.sleep(nanoseconds: 10_000_000) }
        core.logout()
        await core.waitUntilIdle()
        late.all.forEach { $0.resume(returning: good) }
        try await Task.sleep(nanoseconds: 50_000_000)
        await core.waitUntilIdle()
        XCTAssertNil(core.state.userId)
        XCTAssertNil(world.device.user)
    }

    func testAnotherAddressOfTheSameAppRegistersThereAtOnce() async {
        let world = World()
        let first = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        first.login(user: "user-1", proof: good)
        first.changeTags(set: ["plan": "pro"])
        first.setGroup("offers", joined: true)
        await first.waitUntilIdle()
        let device = world.deviceId

        // The same version of the app, now pointed at another server, which has never seen this device.
        world.baseURL = URL(string: "https://other.example.test")!
        world.server.forgetEverything()
        world.server.clearCalls()
        let second = world.process()
        second.setProofProvider { _ in good }
        await world.start(second)
        await second.waitUntilIdle()

        XCTAssertTrue(world.server.lines.contains("PUT /device"))
        XCTAssertEqual(Set(world.server.calls.map(\.host)), ["other.example.test"])
        XCTAssertEqual(world.deviceId, device)
        let there = world.server.devices[device]
        XCTAssertEqual(there?.tags as NSDictionary?, ["plan": "pro"])
        XCTAssertEqual(there?.groups, ["offers"])
        XCTAssertEqual(there?.user, "user-1")
        XCTAssertTrue(second.state.isRegistered)
    }

    /// Set up again with another address, while `line` of the first one is still to be answered.
    private func moves(_ world: World, _ core: PushCore, while transport: HoldingTransport) async {
        let isHolding = await transport.isHolding()
        XCTAssertTrue(isHolding)
        world.baseURL = URL(string: "https://other.example.test")!
        core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: world.baseURL))
        transport.letGo()
        await core.refresh()
        await core.waitUntilIdle()
    }

    private func lines(_ world: World) -> [String] {
        world.server.calls.filter { $0.host == "other.example.test" }.map(\.line)
    }

    func testAnAnswerOfTheLastAddressDoesNotRegisterAtTheNext() async {
        let world = World()
        let transport = HoldingTransport(world.server)
        world.transport = transport
        transport.hold("PUT /device")
        let core = world.process()
        core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: world.baseURL))
        await core.refresh()
        await moves(world, core, while: transport)
        XCTAssertEqual(lines(world), ["PUT /device"])
        XCTAssertTrue(core.state.isRegistered)
    }

    func testAChangeAnsweredByTheLastAddressGoesToTheNext() async {
        let world = World()
        let transport = HoldingTransport(world.server)
        world.transport = transport
        let core = await world.launch()
        transport.hold("PATCH /device/tags")
        core.changeTags(set: ["plan": "pro"])
        await moves(world, core, while: transport)
        XCTAssertEqual(lines(world), ["PUT /device", "PATCH /device/tags"])
        XCTAssertEqual(core.state.tags, ["plan": "pro"])
        XCTAssertFalse(core.state.hasPendingChanges)
    }

    func testARefusalOfTheLastAddressDoesNotStopTheNext() async {
        let world = World()
        let transport = HoldingTransport(world.server)
        world.transport = transport
        world.server.sendsCodes = true
        world.server.answer("PUT /device", with: 401, code: "bad_app_key")
        transport.hold("PUT /device")
        let core = world.process()
        core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: world.baseURL))
        await core.refresh()
        await moves(world, core, while: transport)
        XCTAssertEqual(lines(world), ["PUT /device"])
        XCTAssertTrue(core.state.isRegistered)
    }

    func testWhatAHandlerHoldsMayCallTheSDKAsItGoes() async {
        final class Screen: @unchecked Sendable {
            let core: PushCore
            init(_ core: PushCore) { self.core = core }
            deinit { _ = core.state }
        }
        let core = World().process()
        // Each handler is the only one that holds its screen.
        func handler<Value>() -> @Sendable (Value) -> Void {
            let screen = Screen(core)
            return { _ in _ = screen }
        }
        let observations = [core.observe(handler()), core.onClick(handler()), core.onForeground(handler()), core.onRefusal(handler())]
        core.setProofProvider { [screen = Screen(core)] _ in screen.core.state.userId }
        core.onSilent { [screen = Screen(core)] _ in screen.core.state.isRegistered }
        let done = expectation(description: "every handler went")
        DispatchQueue.global().async {
            observations.forEach { $0.cancel() }
            core.setProofProvider(nil)
            core.onSilent(nil)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
    }

    func testTheSameAddressDoesNotRegisterAgain() async {
        let world = World()
        _ = await world.launch()
        world.server.clearCalls()
        _ = await world.launch()
        XCTAssertFalse(world.server.lines.contains("PUT /device"))
    }

    func testAnotherAppIdStartsFromNothing() async {
        let world = World()
        let first = await settled(world)
        _ = first
        let oldId = world.deviceId
        let core = world.process()
        core.configure(PushConfiguration(appId: "other", appKey: "pk_demo", baseURL: world.baseURL))
        XCTAssertEqual(core.state.tags, [:])
        XCTAssertNotEqual(core.state.deviceId, oldId)
    }

    /// Two apps, each with its server.
    private final class Both: PushTransport, @unchecked Sendable {
        let first: FakeServer
        let second = FakeServer(app: "other")
        init(_ first: FakeServer) { self.first = first }
        func send(_ request: URLRequest) async throws -> HTTPAnswer {
            try await (request.url!.path.contains("/apps/other/") ? second : first).send(request)
        }
    }

    private func moved(_ world: World, _ core: PushCore) async {
        core.configure(PushConfiguration(appId: "other", appKey: world.appKey, baseURL: world.baseURL))
        await core.refresh()
        await core.waitUntilIdle()
        await core.farewells.waitUntilIdle()
    }

    func testAnotherAppIdErasesTheDeviceOfTheFirst() async {
        let world = World()
        let both = Both(world.server)
        world.transport = both
        let core = await settled(world)
        let oldId = world.deviceId
        XCTAssertEqual(Array(world.server.devices.keys), [oldId])

        await moved(world, core)
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertEqual(world.server.lines.last, "DELETE /device")
        XCTAssertEqual(Array(both.second.devices.keys), [core.state.deviceId!])
        XCTAssertEqual(world.farewells.all, [])
    }

    func testTheDeviceOfTheFirstAppIsErasedInALaterLaunchToo() async {
        let world = World()
        let both = Both(world.server)
        world.transport = both
        let core = await settled(world)
        world.server.offline = true
        await moved(world, core)
        XCTAssertTrue(core.state.isRegistered)
        XCTAssertEqual(world.server.devices.count, 1)
        XCTAssertEqual(world.farewells.all.count, 1)

        world.server.offline = false
        world.clock.advance(60)
        await moved(world, world.process())
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertEqual(both.second.devices.count, 1)
        XCTAssertEqual(world.farewells.all, [])
    }

    func testErasingDoesNotDependOnTheServerOfTheAppBefore() async throws {
        let world = World()
        let both = Both(world.server)
        world.transport = both
        let core = await settled(world)
        world.server.offline = true
        await moved(world, core)
        try await core.erase()
        XCTAssertTrue(both.second.devices.isEmpty)
        XCTAssertNil(world.secrets.item)
        XCTAssertTrue(core.state.deviceId == nil)

        // The one before is still told, in a launch where the app asks for nothing.
        XCTAssertEqual(world.farewells.all.count, 1)
        world.server.offline = false
        world.clock.advance(3_600)
        await moved(world, world.process())
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertTrue(both.second.devices.isEmpty)
        XCTAssertEqual(world.farewells.all, [])
    }

    func testErasingBeforeInitializeWithAnAppBefore() async throws {
        let world = World()
        let both = Both(world.server)
        world.transport = both
        let core = await settled(world)
        world.server.offline = true
        await moved(world, core)
        world.server.offline = false
        world.clock.advance(60)
        let next = world.process()
        try await next.erase()
        await next.farewells.waitUntilIdle()
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertTrue(both.second.devices.isEmpty)
        XCTAssertEqual(world.farewells.all, [])
    }

    /// The calls to the first app never end.
    private final class Hangs: PushTransport, @unchecked Sendable {
        let other: FakeServer
        init(_ other: FakeServer) { self.other = other }
        func send(_ request: URLRequest) async throws -> HTTPAnswer {
            if !request.url!.path.contains("/apps/other/") { try await Task.sleep(nanoseconds: 60_000_000_000) }
            return try await other.send(request)
        }
    }

    func testNothingWaitsForTheServerOfTheAppBefore() async throws {
        let world = World()
        await settled(world)
        let second = FakeServer(app: "other")
        world.transport = Hangs(second)
        let core = world.process()
        core.configure(PushConfiguration(appId: "other", appKey: world.appKey, baseURL: world.baseURL))
        let started = Date()
        await core.refresh()
        let server = await core.registeredServer()
        XCTAssertNotNil(server)
        core.setGroup("offers", joined: true)
        let synced = await core.synced(timeout: 5)
        XCTAssertTrue(synced)
        try await core.erase()
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(world.farewells.all.count, 1)
    }

    func testAnAppBeforeIsToldEachTimeLaterAndNotForEver() async {
        let world = World()
        let both = Both(world.server)
        world.transport = both
        let core = await settled(world)
        world.server.offline = true
        let told = { world.server.lines.filter { $0 == "DELETE /device" }.count }
        // Offline the fake server hears nothing: it is counted by the tries.
        let tries = { world.farewells.all.first?.tries }
        await moved(world, core)
        XCTAssertEqual(tries(), 1)
        await moved(world, world.process())
        XCTAssertEqual(tries(), 1, "its time has not come")
        for expected in 2...12 {
            world.clock.advance(9 * 3_600 + 1)
            await moved(world, world.process())
            XCTAssertEqual(tries(), expected)
        }
        // A clock set back does not make it wait.
        world.clock.setTime(by: -40 * 86_400)
        await moved(world, world.process())
        XCTAssertEqual(tries(), 13)
        world.clock.advance(29 * 86_400)
        await moved(world, world.process())
        XCTAssertEqual(tries(), 14)
        world.clock.advance(86_401)
        await moved(world, world.process())
        XCTAssertEqual(world.farewells.all, [])
        XCTAssertEqual(told(), 0)
        XCTAssertEqual(both.second.devices.count, 1)
    }

    /// Two apps of one team with the same keychain group: one item for both, and the notes of each are its own.
    private func neighbours() -> (first: World, second: World, other: FakeServer) {
        let (first, second) = (World(), World())
        second.secrets = first.secrets
        let both = Both(first.server)
        (first.transport, second.transport) = (both, both)
        return (first, second, both.second)
    }

    private func open(_ world: World, _ app: String) async -> PushCore {
        let core = world.process()
        core.configure(PushConfiguration(appId: app, appKey: world.appKey, baseURL: world.baseURL))
        await core.refresh()
        await core.waitUntilIdle()
        await core.farewells.waitUntilIdle()
        return core
    }

    func testAnAppNeverErasesTheDeviceOfAnotherAppOfTheSameKeychainGroup() async {
        let (first, second, other) = neighbours()
        for _ in 1...3 {
            _ = await open(first, first.server.app)
            _ = await open(second, "other")
        }
        _ = await open(first, first.server.app)
        XCTAssertFalse((first.server.lines + other.lines).contains("DELETE /device"))
        XCTAssertEqual(first.farewells.all + second.farewells.all, [])
    }

    func testErasingInAnAppLeavesTheOtherOfTheSameKeychainGroupAsItWas() async throws {
        let (first, second, other) = neighbours()
        let core = await open(first, first.server.app)
        let mine = core.state.deviceId!
        let neighbour = await open(second, "other").state.deviceId!

        // While it runs it still knows its own device.
        try await core.erase()
        await core.farewells.waitUntilIdle()
        XCTAssertNil(first.server.devices[mine])
        XCTAssertEqual(Array(other.devices.keys), [neighbour])
        XCTAssertEqual(first.secrets.item?.deviceId, neighbour)

        // And not set up yet, in another launch: what is in the keychain is not its own, and its own is still at the server.
        let again = await open(first, first.server.app)
        again.setGroup("offers", joined: true)
        await again.waitUntilIdle()
        let left = again.state.deviceId!
        let next = await open(second, "other").state.deviceId!
        let late = first.process()
        await refusesToErase(late, .notInitialized)
        XCTAssertNotNil(first.server.devices[left])
        XCTAssertNotNil(other.devices[next])
        XCTAssertEqual(first.secrets.item?.deviceId, next)
        XCTAssertFalse(other.lines.contains("DELETE /device"))
    }

    private func refusesToErase(_ core: PushCore, _ expected: PushError, line: UInt = #line) async {
        do {
            try await core.erase()
            XCTFail("it must throw", line: line)
        } catch {
            XCTAssertEqual(error as? PushError, expected, line: line)
        }
        await core.farewells.waitUntilIdle()
    }

    func testErasingBeforeInitializeWithNoNotesLeavesWhatIsInTheKeychain() async {
        let (first, second, other) = neighbours()
        let neighbour = await open(second, "other").state.deviceId!
        let new = first.process()
        await refusesToErase(new, .notInitialized)
        // Nor when something was asked for.
        new.setGroup("offers", joined: true)
        await refusesToErase(new, .notInitialized)
        XCTAssertEqual(new.state.groups, ["offers"])
        XCTAssertEqual(Array(other.devices.keys), [neighbour])
        XCTAssertEqual(first.secrets.item?.deviceId, neighbour)
    }

    func testErasingBeforeInitializeErasesTheDeviceThatTheNotesAreOf() async throws {
        let world = World()
        await settled(world)
        try await world.process().erase()
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertNil(world.secrets.item)
    }

    func testErasingErasesItsOwnDeviceWhenAnotherAppTookTheItemAway() async throws {
        let (first, second, _) = neighbours()
        let core = await open(first, first.server.app)
        let mine = core.state.deviceId!
        try await open(second, "other").erase()
        XCTAssertNil(first.secrets.item)
        try await core.erase()
        XCTAssertNil(first.server.devices[mine])
    }

    func testErasingDoesNotSayThatItIsDoneWithTheDeviceOfAnotherAppInTheKeychain() async {
        let (first, second, other) = neighbours()
        let mine = await open(first, first.server.app).state.deviceId!
        let neighbour = await open(second, "other").state.deviceId!
        let core = first.process()
        // As a phone that is unlocked right after the app started.
        first.secrets.isLocked = true
        core.configure(PushConfiguration(appId: first.server.app, appKey: first.appKey, baseURL: first.baseURL))
        first.secrets.isLocked = false
        await refusesToErase(core, .keychainUnavailable)
        XCTAssertNotNil(first.server.devices[mine])
        XCTAssertNotNil(other.devices[neighbour])
    }

    func testTheDeviceInUseIsNeverSaidGoodbye() async throws {
        let world = World()
        await settled(world)
        let real = world.deviceId
        // As left by a change to another app that could write this list and then not the keychain.
        try world.farewells.save([Farewell(installation: world.secrets.item!, since: world.clock.now.timeIntervalSince1970)])
        world.farewells.full = true
        let core = await open(world, world.server.app)
        XCTAssertEqual(core.state.deviceId, real)
        XCTAssertFalse(world.server.lines.contains("DELETE /device"))
        XCTAssertEqual(Array(world.server.devices.keys), [real])
    }

    func testAWrongAppIdLeavesTheDeviceOfTheFirst() async {
        let world = World()
        let both = Both(world.server)
        world.transport = both
        await settled(world)
        let real = world.deviceId
        // No server has this one.
        both.second.app = "nobody's"
        for _ in 1...2 {
            let core = await open(world, "other")
            XCTAssertFalse(core.state.isRegistered)
            XCTAssertEqual(Array(world.server.devices.keys), [real])
            XCTAssertEqual(world.farewells.all.map(\.installation.deviceId), [real])
        }
        // Once the server has it, this phone is of that one and of no other.
        both.second.app = "other"
        let core = await open(world, "other")
        XCTAssertTrue(core.state.isRegistered)
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertEqual(world.farewells.all, [])
    }

    func testAnInstallationOfTheVersionBeforeIsRead() throws {
        let old = Data(#"{"deviceId":"d","secret":"s","appId":"a","appKey":"k","baseURL":"https://push.example.test"}"#.utf8)
        let read = try JSONDecoder().decode(Installation.self, from: old)
        XCTAssertEqual(read.deviceId, "d")
    }
}

final class EraseTests: XCTestCase {
    func testErasingForgetsThePictureThatWasTapped() async throws {
        let (world, choices) = (World(), FakeChoices())
        world.choices = choices
        let core = await world.launch()
        choices.save(PictureChoice(message: "m1", index: 0, at: 1))
        try await core.erase()
        XCTAssertNil(choices.kept)
    }

    func testErasingDeletesOnTheServerAndHere() async throws {
        let world = World()
        world.system.current = .granted
        let core = await world.launch()
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        world.server.clearCalls()

        try await core.erase()
        XCTAssertEqual(world.server.lines, ["DELETE /device"])
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertNil(world.secrets.item)
        XCTAssertEqual(world.system.tokenDrops, 1)
        XCTAssertNil(core.state.deviceId)
        XCTAssertEqual(core.state.tags, [:])
        XCTAssertEqual(core.state.groups, [])
        XCTAssertFalse(core.state.isRegistered)

        // The server does not hear of this phone again by itself, in this launch or the next.
        await core.refresh()
        await core.waitUntilIdle()
        world.clock.advance(2 * 86_400)
        let next = await world.launch()
        next.received(deviceToken: Data([1]))
        next.setLanguage("es")
        next.clicked(userInfo: ["push": ["id": "m1"]], button: nil)
        await next.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["DELETE /device"])
        XCTAssertNil(world.secrets.item)

        // Until the person asks for something: then it is a new device.
        next.setGroup("offers", joined: true)
        await next.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["DELETE /device", "PUT /device", "PUT /device/groups/offers"])
        XCTAssertEqual(world.device.tags.count, 0)
        XCTAssertNotNil(next.state.deviceId)
    }

    func testIfTheServerCannotEraseNothingChanges() async {
        let world = World()
        let core = await world.launch()
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        let id = world.deviceId

        world.server.offline = true
        core.setGroup("offers", joined: true)
        do {
            try await core.erase()
            XCTFail("it must throw")
        } catch {
            XCTAssertEqual(error as? PushError, .offline)
        }
        XCTAssertEqual(world.secrets.item?.deviceId, id)
        XCTAssertEqual(core.state.tags, ["plan": "pro"])

        world.server.offline = false
        world.server.answer("DELETE /device", with: 500)
        do {
            try await core.erase()
            XCTFail("it must throw")
        } catch {
            XCTAssertEqual(error as? PushError, .refused(status: 500))
        }
        // What was waiting goes up afterwards.
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.groups, ["offers"])
    }

    func testErasingADeviceTheServerLostSucceeds() async throws {
        let world = World()
        let core = await world.launch()
        world.server.forgetEverything()
        try await core.erase()
        XCTAssertNil(world.secrets.item)
    }

    func testErasingBeforeInitializeThrows() async {
        let core = World().process()
        do {
            try await core.erase()
            XCTFail("it must throw")
        } catch {
            XCTAssertEqual(error as? PushError, .notInitialized)
        }
    }

    func testAskingForThePermissionAfterErasingStartsAgain() async throws {
        let world = World()
        let core = await world.launch()
        try await core.erase()
        world.server.clearCalls()
        _ = await core.requestPermission(provisional: false)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device"])
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, true)
    }
}

final class SafetyTests: XCTestCase {
    func testCallsFromManyThreadsAtOnce() async {
        let world = World()
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        let seen = LogLines()
        core.observe { _ in seen.add(.info, "") }

        DispatchQueue.concurrentPerform(iterations: 400) { index in
            switch index % 8 {
            case 0: core.changeTags(set: ["k\(index % 40)": .number(Double(index))])
            case 1: core.changeTags(remove: ["k\((index + 7) % 40)"])
            case 2: core.setGroup("g\(index % 20)", joined: true)
            case 3: core.setGroup("g\((index + 3) % 20)", joined: false)
            case 4: index % 16 == 4 ? core.login(user: "user-\(index % 3)", proof: good) : core.logout()
            case 5: _ = core.state; core.kick()
            case 6: core.clicked(userInfo: ["push": ["id": "m\(index)"]], button: nil)
            default: core.setOptedIn(index % 16 == 7); core.received(deviceToken: Data([UInt8(index % 250)]))
            }
        }
        await core.waitUntilIdle()
        await sync(core)

        // Whatever the order was, the server ends with what the app sees.
        let state = core.state
        XCTAssertFalse(state.hasPendingChanges)
        XCTAssertEqual(world.device.groups, state.groups)
        XCTAssertEqual(Set(world.device.tags.keys), Set(state.tags.keys))
        for (key, value) in state.tags { XCTAssertEqual(PushTagValue.number(world.device.tags[key] as? Double ?? -1), value) }
        XCTAssertEqual(world.device.user, state.userId)
        XCTAssertEqual(world.device.fields["allowed"] as? Bool, state.isSubscribed)
        XCTAssertEqual(world.server.devices.count, 1)
        XCTAssertFalse(seen.lines.isEmpty)
    }

    func testNoLogLineGivesAwayASecret() async throws {
        let world = World()
        world.system.current = .granted
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        core.received(deviceToken: Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04]))
        core.login(user: "person-42", proof: good)
        core.login(user: "person-43", proof: "bad-proof-text")
        core.changeTags(set: ["plan": "pro"])
        world.server.forgetEverything()
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        world.server.answer("PUT /device/groups", with: 400)
        core.setGroup("more", joined: true)
        await core.waitUntilIdle()
        let secret = try XCTUnwrap(world.secrets.item?.secret)
        try await core.erase()

        XCTAssertGreaterThan(world.logs.lines.count, 5)
        for (level, line) in world.logs.lines {
            XCTAssertFalse(line.contains(secret), "the device secret in: \(line)")
            XCTAssertFalse(line.contains(good) || line.contains("bad-proof-text"), "a proof in: \(line)")
            XCTAssertFalse(line.contains("deadbeef01020304"), "the whole token in: \(line)")
            XCTAssertFalse(line.contains("pk_demo"), "the app key in: \(line)")
            if level < .debug {
                XCTAssertFalse(line.contains("person-4"), "a user id above debug in: \(line)")
                XCTAssertFalse(line.contains("020304"), "part of the token above debug in: \(line)")
            }
        }
    }

    func testTheLogLevelFilters() {
        let lines = LogLines()
        let logger = PushLogger { lines.add($0, $1) }
        logger.log(.info, "quiet by default")
        logger.log(.warning, "shown")
        logger.level = .none
        logger.log(.error, "nothing at all")
        XCTAssertEqual(lines.lines.map(\.1), ["shown"])
    }
}
