import Foundation
import XCTest

@testable import Pushroute

/// What the app hears back: the token, that everything is confirmed, and what was refused.
final class ConfirmationTests: XCTestCase {
    func testTheStateTellsWhetherTheServerHasTheToken() async {
        let world = World()
        let core = await world.launch()
        XCTAssertTrue(core.state.isRegistered)
        XCTAssertFalse(core.state.isTokenRegistered)

        world.server.offline = true
        core.received(deviceToken: Data([1, 2]))
        await core.waitUntilIdle()
        XCTAssertFalse(core.state.isTokenRegistered, "given by the system and not confirmed")
        world.server.offline = false
        await sync(core)
        XCTAssertTrue(core.state.isTokenRegistered)

        // The next launch knows it before the system gives the token again.
        let next = await world.launch()
        XCTAssertTrue(next.state.isTokenRegistered)
        world.server.offline = true
        next.received(deviceToken: Data([3, 4]))
        XCTAssertFalse(next.state.isTokenRegistered, "the server has the old one")
        world.server.offline = false
        await sync(next)
        XCTAssertTrue(next.state.isTokenRegistered)
        XCTAssertEqual(world.device.fields["token"] as? String, "0304")
    }

    func testATokenTheServerLostIsSentAgain() async {
        let world = World()
        let first = await world.launch()
        first.received(deviceToken: Data([1, 2]))
        await first.waitUntilIdle()
        // Apple told the server that the token died, or another device sent it.
        world.server.change(world.deviceId) { $0.fields["token"] = nil }
        world.clock.advance(86_400)

        let next = await world.launch()
        XCTAssertFalse(next.state.isTokenRegistered)
        next.received(deviceToken: Data([1, 2]))
        await next.waitUntilIdle()
        XCTAssertEqual(world.device.fields["token"] as? String, "0102")
        XCTAssertTrue(next.state.isTokenRegistered)
    }

    func testABackupOnANewPhoneDoesNotClaimTheOldPhonesToken() async {
        let world = World()
        let old = await world.launch()
        old.received(deviceToken: Data([1, 2]))
        await old.waitUntilIdle()
        world.secrets = FakeSecrets()
        world.server.offline = true
        let core = await world.launch()
        XCTAssertFalse(core.state.isRegistered)
        XCTAssertFalse(core.state.isTokenRegistered)
    }

    func testSyncedReturnsOnceEverythingIsConfirmedTheTokenIncluded() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.received(deviceToken: Data([1, 2]))
        core.changeTags(set: ["plan": "pro"])
        core.setLanguage("es-MX")
        await core.waitUntilIdle()

        async let done = core.synced(timeout: 10)
        try? await Task.sleep(nanoseconds: 20_000_000)
        world.server.offline = false
        core.kick()
        let confirmed = await done
        XCTAssertTrue(confirmed)
        XCTAssertEqual(world.device.fields["token"] as? String, "0102")
        XCTAssertEqual(world.device.fields["language"] as? String, "es-MX")
        XCTAssertEqual(world.device.tags as NSDictionary, ["plan": "pro"])

        // With nothing to wait for it answers at once, and calls nobody.
        world.server.clearCalls()
        let again = await core.synced(timeout: 0)
        XCTAssertTrue(again)
        XCTAssertTrue(world.server.calls.isEmpty)
    }

    func testSyncedGivesUp() async {
        let world = World()
        world.system.current = .granted
        let core = await world.launch()
        world.server.offline = true
        core.setOptedIn(false) // nothing in the queue, and still not confirmed
        for timeout in [0.02, 0, -1] {
            let confirmed = await core.synced(timeout: timeout)
            XCTAssertFalse(confirmed)
        }
        let task = Task { await core.synced(timeout: .infinity) }
        task.cancel()
        let canceled = await task.value
        XCTAssertFalse(canceled)

        // Before `initialize` there is nobody to ask.
        let early = await World().process().synced(timeout: 0.02)
        XCTAssertFalse(early)
    }

    func testSyncedAnswersAtOnceWhenItCannotBe() async throws {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        // These would last a day.
        world.server.answer("PUT /device/groups", with: 400, code: "invalid")
        core.setGroup("full", joined: true)
        async let refusedOne = core.synced(timeout: 86_400)
        _ = await refusedOne
        core.login(user: "user-1", proof: "bad")
        let login = await core.synced(timeout: 86_400)
        XCTAssertFalse(login)
        core.logout()
        let out = await core.synced(timeout: 86_400)
        XCTAssertFalse(out, "the server still has not got the group")
        // Undone, there is nothing left to confirm.
        core.setGroup("full", joined: false)
        let undone = await core.synced(timeout: 86_400)
        XCTAssertTrue(undone)
        try await core.erase()
        let erased = await core.synced(timeout: 86_400)
        XCTAssertFalse(erased)

        let wrong = World()
        (wrong.appKey, wrong.server.sendsCodes) = ("pk_wrong", true)
        let blocked = await wrong.launch()
        let answer = await blocked.synced(timeout: 86_400)
        XCTAssertFalse(answer)
    }

    func testARefusedChangeIsReportedWithItsKindAndCode() async {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        let seen = Refusals()
        world.server.answer("PATCH /device/tags", with: 400, code: "invalid")
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        // It came before the handler, which gets it all the same.
        let observation = core.onRefusal { seen.add($0) }
        XCTAssertEqual(seen.all, [PushRefusal(
            change: .tags(set: ["plan": "pro"], removed: []), status: 400, code: "invalid", message: "scripted")])

        world.server.answer("PUT /device/groups", with: 400, code: "invalid")
        core.setGroup("the-group", joined: true)
        core.login(user: "person-7", proof: "bad")
        await core.waitUntilIdle()
        XCTAssertEqual(seen.all.dropFirst().map(\.change), [.joinGroup("the-group"), .login(userId: "person-7")])
        XCTAssertEqual(seen.all.last?.code, "bad_proof")
        XCTAssertTrue(world.logs.lines.contains { $0.0 == .warning && $0.1.contains("joining a group") && $0.1.contains("400 invalid") })
        XCTAssertFalse(world.logs.lines.contains { $0.0 < .debug && $0.1.contains("person-7") })

        // Waiting for a connection is not a refusal, nor a server in trouble.
        world.server.offline = true
        core.setGroup("other", joined: true)
        await core.waitUntilIdle()
        world.server.offline = false
        world.server.answer("PUT /device/groups", with: 503, code: "internal")
        await sync(core)
        XCTAssertEqual(seen.all.count, 3)

        observation.cancel()
        world.server.answer("PUT /device/groups", with: 400, code: "invalid")
        await sync(core)
        XCTAssertEqual(seen.all.count, 3)
    }

    func testTheTokenMayWaitForThePermission() async {
        let world = World()
        world.tokenRequest = .onceAllowed
        let core = await world.launch()
        XCTAssertEqual(world.system.tokenRequests, 0)
        _ = await core.requestPermission(provisional: false)
        XCTAssertEqual(world.system.tokenRequests, 1)
        await core.refresh()
        XCTAssertEqual(world.system.tokenRequests, 2)
        world.system.current = .denied
        await core.refresh()
        XCTAssertEqual(world.system.tokenRequests, 2)
        world.system.current = .provisional
        await core.refresh()
        XCTAssertEqual(world.system.tokenRequests, 3)
        await core.waitUntilIdle()
    }
}

/// A server that says which 401 or 404 it is.
final class CodeTests: XCTestCase {
    private func world() -> World {
        let world = World()
        world.server.sendsCodes = true
        return world
    }

    func testAWrongAppKeyNeverMakesANewDevice() async {
        let world = world()
        _ = await world.launch()
        let id = world.deviceId
        world.server.clearCalls()
        world.appKey = "pk_wrong"
        let seen = Refusals()
        let core = world.process()
        core.onRefusal { seen.add($0) }
        core.changeTags(set: ["a": 1])
        await world.start(core)
        // The key is found wrong by the change, since the registration is of today.
        XCTAssertEqual(world.server.lines, ["PATCH /device/tags"])
        world.clock.advance(86_400)
        _ = await world.launch()
        XCTAssertEqual(world.server.lines, ["PATCH /device/tags", "PUT /device"])
        XCTAssertEqual(world.deviceId, id)
        XCTAssertEqual(seen.all.map(\.change), [.registration])
        XCTAssertEqual(seen.all.map(\.code), ["bad_app_key"])

        world.appKey = "pk_demo"
        let fixed = await world.launch()
        XCTAssertEqual(world.device.tags as NSDictionary, ["a": 1])
        XCTAssertFalse(fixed.state.hasPendingChanges)
        XCTAssertEqual(world.server.devices.count, 1)
    }

    func testAWrongSecretStartsOverEachTimeItHappens() async {
        let world = world()
        let core = await world.launch()
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        // Twice within the month that a server without codes would have to wait.
        for extra in ["one", "two"] {
            let id = world.deviceId
            world.server.change(id) { $0.secret = String(repeating: "z", count: 40) }
            world.server.clearCalls()
            core.setGroup(extra, joined: true)
            await core.waitUntilIdle()
            XCTAssertNotEqual(world.deviceId, id)
            XCTAssertEqual(Array(world.server.lines.prefix(2)), ["PUT /device/groups/\(extra)", "PUT /device"])
        }
        XCTAssertEqual(world.device.groups, ["offers", "one", "two"])
    }

    func testAServerThatRefusesEverySecretDoesNotMakeDevicesForEver() async {
        let world = world()
        for _ in 0..<10 { world.server.answer("PUT /device", with: 401, code: "bad_device_secret") }
        _ = await world.launch()
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device"])
    }

    func testARefusedProofNeedsNoRegistrationToBeTold() async {
        let world = world()
        let core = await world.launch()
        world.server.clearCalls()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        core.setProofProvider { _ in good }
        core.login(user: "user-1", proof: "bad")
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device/user", "PUT /device/user"])
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
    }

    func testOnlyAnUnknownDeviceRegistersAgain() async {
        let world = world()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.answer("POST /messages/m1", with: 404, code: "not_found")
        core.clicked(userInfo: ["push": ["id": "m1"]], button: nil)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["POST /messages/m1/opened"])
        XCTAssertFalse(core.state.hasPendingChanges)

        world.server.forgetEverything()
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.groups, ["offers"])
    }

    func testAnUnknownAppKeepsWhatWaits() async {
        let world = world()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.answer("PUT /device/groups", with: 404, code: "unknown_app")
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device/groups/offers"])
        XCTAssertTrue(core.state.hasPendingChanges)
    }
}

final class EarlyEraseTests: XCTestCase {
    func testErasingBeforeInitializeUsesWhatAnEarlierLaunchLeft() async throws {
        let world = World()
        world.server.sendsCodes = true
        let first = await world.launch()
        first.changeTags(set: ["plan": "pro"])
        await first.waitUntilIdle()
        world.server.clearCalls()

        let core = world.process()
        try await core.erase()
        XCTAssertEqual(world.server.lines, ["DELETE /device"])
        XCTAssertTrue(world.server.devices.isEmpty)
        XCTAssertNil(world.secrets.item)
        XCTAssertEqual(core.state.tags, [:])

        // Once more has nothing to do, and the app may be set up afterwards: it stays silent.
        try await core.erase()
        await world.start(core)
        XCTAssertEqual(world.server.lines, ["DELETE /device"])
        XCTAssertNil(core.state.deviceId)
    }

    func testItStillThrowsWhenItCannot() async {
        let world = World()
        world.server.sendsCodes = true
        _ = await world.launch()
        let id = world.deviceId
        let core = world.process()
        world.server.offline = true
        await assertErase(core, throws: .offline)
        world.server.offline = false
        // The address or the app is wrong: what the server keeps was not erased.
        world.server.answer("DELETE /device", with: 404, code: "unknown_app")
        await assertErase(core, throws: .refused(status: 404))
        world.secrets.isLocked = true
        await assertErase(core, throws: .keychainUnavailable)
        world.secrets.isLocked = false
        XCTAssertEqual(world.deviceId, id)
        XCTAssertEqual(world.server.devices.count, 1)
    }

    private func assertErase(_ core: PushCore, throws expected: PushError) async {
        do {
            try await core.erase()
            XCTFail("it must throw")
        } catch {
            XCTAssertEqual(error as? PushError, expected)
        }
    }
}

final class Refusals: @unchecked Sendable {
    private let lock = NSLock()
    private var refusals: [PushRefusal] = []
    var all: [PushRefusal] { lock.guarded { refusals } }
    func add(_ refusal: PushRefusal) { lock.guarded { refusals.append(refusal) } }
}
