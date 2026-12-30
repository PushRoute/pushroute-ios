import XCTest

@testable import Pushroute

/// Deleting the app erases its notes and keeps the keychain: the next installation is the same device,
/// with nobody logged in. An update keeps both, and whoever was logged in.
final class ReinstallTests: XCTestCase {
    private func loggedIn(_ world: World) async -> PushCore {
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        core.login(user: "user-1", proof: good)
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.user, "user-1")
        return core
    }

    func testAnAppInstalledAgainStartsWithNobodyLoggedIn() async {
        let world = World()
        _ = await loggedIn(world)
        let device = world.deviceId

        world.storage = FakeStorage()
        let second = await world.launch()
        XCTAssertNil(second.state.userId)
        XCTAssertEqual(second.state.loginStatus, .loggedOut)
        XCTAssertNil(world.device.user)
        // Still the same device, with what it had.
        XCTAssertEqual(world.deviceId, device)
        XCTAssertEqual(world.server.devices.count, 1)
        XCTAssertEqual(second.state.tags, ["plan": "pro"])
        XCTAssertEqual(second.state.groups, ["offers"])

        // And it stays so in the launches after.
        world.server.clearCalls()
        let third = await world.launch()
        XCTAssertNil(third.state.userId)
        XCTAssertFalse(world.server.lines.contains("DELETE /device/user"))
    }

    func testNobodyIsLoggedInBeforeTheServerIsReached() async {
        let world = World()
        _ = await loggedIn(world)

        world.storage = FakeStorage()
        world.server.offline = true
        let second = await world.launch()
        XCTAssertNil(second.state.userId)
        XCTAssertEqual(world.device.user, "user-1")

        world.server.offline = false
        await sync(second)
        XCTAssertNil(second.state.userId)
        XCTAssertNil(world.device.user)
    }

    func testAnUpdateKeepsWhoeverWasLoggedIn() async {
        let world = World()
        _ = await loggedIn(world)
        world.server.clearCalls()

        // A new version of the app: the same notes and the same keychain.
        let second = await world.launch()
        XCTAssertEqual(second.state.userId, "user-1")
        XCTAssertEqual(second.state.loginStatus, .loggedIn)
        XCTAssertEqual(world.device.user, "user-1")
        XCTAssertFalse(world.server.lines.contains("DELETE /device/user"))
    }

    func testAnUpdateFromNotesWithoutTheMarkKeepsWhoeverWasLoggedIn() async {
        let world = World()
        _ = await loggedIn(world)
        // Notes as a version before the mark of the installation wrote them.
        var notes = try! JSONSerialization.jsonObject(with: world.storage.load()!) as! [String: Any]
        notes["installationMark"] = nil
        world.storage.save(try! JSONSerialization.data(withJSONObject: notes))

        let second = await world.launch()
        XCTAssertEqual(second.state.userId, "user-1")
        XCTAssertEqual(world.device.user, "user-1")
    }

    func testTheFirstInstallationLogsNobodyOut() async {
        let world = World()
        _ = await world.launch()
        XCTAssertFalse(world.server.lines.contains("DELETE /device/user"))
    }

    func testAPersonWhoLogsInAtTheStartOfTheNewInstallationStays() async {
        let world = World()
        _ = await loggedIn(world)

        world.storage = FakeStorage()
        let second = world.process()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        second.login(user: "user-2", proof: good)
        await world.start(second)
        XCTAssertEqual(second.state.userId, "user-2")
        XCTAssertEqual(world.device.user, "user-2")

        let other = World()
        _ = await loggedIn(other)
        other.storage = FakeStorage()
        let again = await other.launch()
        let same = proof(expiring: other.clock.now + 600)
        other.server.accept(proof: same)
        again.login(user: "user-1", proof: same)
        await again.waitUntilIdle()
        XCTAssertEqual(again.state.userId, "user-1")
        XCTAssertEqual(other.device.user, "user-1")
    }

    /// Launched in the background of a locked phone, by an app whose files are readable only unlocked.
    private func lock(_ world: World, _ locked: Bool) {
        world.storage.locked = locked
        world.system.filesReadable = !locked
    }

    private func allowed(_ world: World) -> Bool? { world.device.fields["allowed"] as? Bool }

    func testWithTheFilesOfTheAppLockedNobodyIsLoggedOut() async {
        let world = World()
        _ = await loggedIn(world)
        world.server.clearCalls()

        // Its notes cannot be read, and that is not a new installation: nothing is sent, and nothing is written over them.
        lock(world, true)
        world.storage.clearCounts()
        let second = await world.launch()
        XCTAssertEqual(world.server.lines, [])
        XCTAssertEqual(world.storage.saves, 0)

        lock(world, false)
        await sync(second)
        XCTAssertEqual(second.state.userId, "user-1")
        XCTAssertEqual(second.state.loginStatus, .loggedIn)
        XCTAssertEqual(second.state.tags, ["plan": "pro"])
        XCTAssertEqual(world.device.user, "user-1")
        XCTAssertEqual(world.server.devices.count, 1)
    }

    func testAPhoneUnlockedLaterInTheSameLaunchLogsNobodyOut() async {
        let world = World()
        _ = await loggedIn(world)

        // The notes were asked for with the phone still locked; it is unlocked before the keychain is read.
        lock(world, true)
        let second = world.process()
        lock(world, false)
        await world.start(second)
        XCTAssertEqual(second.state.userId, "user-1")
        XCTAssertEqual(world.device.user, "user-1")
    }

    func testTheSwitchOfThePersonIsKeptInALockedPhone() async {
        let world = World()
        let first = await world.launch()
        first.setOptedIn(false)
        await first.waitUntilIdle()
        XCTAssertEqual(allowed(world), false)

        lock(world, true)
        let second = await world.launch()
        second.changeTags(set: ["plan": "pro"])
        await second.waitUntilIdle()
        XCTAssertEqual(allowed(world), false)

        lock(world, false)
        await sync(second)
        XCTAssertFalse(second.state.isOptedIn)
        XCTAssertEqual(allowed(world), false)
        XCTAssertEqual(world.device.tags as NSDictionary, ["plan": "pro"])

        let third = await world.launch()
        XCTAssertFalse(third.state.isOptedIn)
    }

    func testWhatIsAskedInALockedPhoneIsDoneOnceItsNotesAreRead() async {
        let world = World()
        _ = await loggedIn(world)

        lock(world, true)
        let second = await world.launch()
        second.setOptedIn(false)
        second.setLanguage("fr")
        second.setGroup("offers", joined: false)
        second.changeTags(set: ["city": "Lima"])
        second.logout()
        await second.waitUntilIdle()
        XCTAssertEqual(world.device.user, "user-1")

        lock(world, false)
        await sync(second)
        XCTAssertNil(world.device.user)
        XCTAssertNil(second.state.userId)
        XCTAssertFalse(second.state.isOptedIn)
        XCTAssertEqual(second.state.language, "fr")
        XCTAssertEqual(second.state.groups, [])
        XCTAssertEqual(second.state.tags, ["plan": "pro", "city": "Lima"])
        XCTAssertFalse(second.state.hasPendingChanges)
    }

    func testThePersonOfTheNotesDoesNotLogInAgain() async {
        let world = World()
        _ = await loggedIn(world)
        world.server.clearCalls()

        lock(world, true)
        let second = await world.launch()
        second.login(user: "user-1", proof: proof(expiring: world.clock.now + 600))
        lock(world, false)
        await sync(second)
        XCTAssertEqual(second.state.loginStatus, .loggedIn)
        XCTAssertFalse(world.server.lines.contains("PUT /device/user"))
    }

    func testWhoErasedTheirDataStaysErasedWhenTheAppStartsInALockedPhone() async throws {
        let world = World()
        let first = await loggedIn(world)
        try await first.erase()
        world.server.clearCalls()

        lock(world, true)
        let second = await world.launch()
        lock(world, false)
        await sync(second)
        XCTAssertEqual(world.server.lines, [])
        XCTAssertNil(world.secrets.item)
    }

    /// Many apps call `logout` at every launch with nobody logged in, and that asks for nothing.
    func testTakingThingsAwayInALockedPhoneDoesNotEndAnErase() async throws {
        let world = World()
        let first = await loggedIn(world)
        try await first.erase()
        world.server.clearCalls()

        lock(world, true)
        let second = await world.launch()
        second.logout()
        second.setGroup("offers", joined: false)
        second.changeTags(remove: ["plan"])
        lock(world, false)
        await sync(second)
        XCTAssertEqual(world.server.lines, [])
        XCTAssertNil(world.secrets.item)

        // A group does.
        second.setGroup("offers", joined: true)
        await second.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device/groups/offers"])
    }

    /// An app that got the SDK in an update made at night, launched before anybody unlocked the phone: there is nothing to
    /// wait for, and the process may live for days.
    func testTheFirstLaunchWithTheSDKInALockedPhoneStartsOnceItIsUnlocked() async {
        let world = World()
        lock(world, true)
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        core.login(user: "user-1", proof: good)
        core.setLanguage("fr")
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, [])

        lock(world, false)
        await sync(core)
        XCTAssertEqual(world.device.user, "user-1")
        XCTAssertEqual(core.state.language, "fr")
        let second = await world.launch()
        XCTAssertEqual(second.state.userId, "user-1")
        XCTAssertEqual(world.server.devices.count, 1)
    }

    /// The system may go on giving no notes to a process that started locked, and the keychain says that there were some.
    func testNotesThatStayUnreadableAreNotTakenForAFirstLaunch() async {
        let world = World()
        let first = await loggedIn(world)
        first.setOptedIn(false)
        await first.waitUntilIdle()
        world.server.clearCalls()

        lock(world, true)
        let second = await world.launch()
        second.changeTags(set: ["city": "Lima"])
        world.system.filesReadable = true
        await sync(second)
        XCTAssertEqual(world.server.lines, [])
        world.storage.locked = false
        let third = await world.launch()
        XCTAssertFalse(third.state.isOptedIn)
    }

    /// What of the messages inside the app was kept waits for the unlock too: how often each showed, above all.
    func testALockedPhoneDoesNotForgetWhichMessagesInTheAppItShowed() async {
        let world = World()
        world.server.inApp = ["campaigns": [["id": "a", "ticket": "t-a", "form": "banner", "title": "Hi", "body": "",
            "light": Self.colors, "dark": Self.colors]], "refreshAfter": 3_600]
        let first = await loggedIn(world)
        let one = first.inAppStore.campaigns.first
        XCTAssertNotNil(one)
        guard let one else { return }
        first.inAppStore.shown(one)
        XCTAssertFalse(first.inAppStore.isDue(one))

        lock(world, true)
        world.inAppStorage.locked = true
        world.inAppStorage.clearCounts()
        let second = await world.launch()
        XCTAssertEqual(world.inAppStorage.saves, 0)
        lock(world, false)
        world.inAppStorage.locked = false
        world.server.answer("GET /in-app", with: 500)
        await sync(second)
        XCTAssertEqual(second.inAppStore.campaigns, [one])
        XCTAssertFalse(second.inAppStore.isDue(one), "it showed once, which is all")

        // And if somebody else logged in meanwhile, what was for the last one goes.
        lock(world, true)
        world.inAppStorage.locked = true
        let third = await world.launch()
        let other = proof(expiring: world.clock.now + 600, "2")
        world.server.accept(proof: other)
        third.login(user: "user-2", proof: other)
        lock(world, false)
        world.inAppStorage.locked = false
        world.server.answer("GET /in-app", with: 500)
        await sync(third)
        XCTAssertEqual(third.state.userId, "user-2")
        XCTAssertEqual(third.inAppStore.campaigns, [])
    }

    private static let colors = ["background": "#FFFFFF", "text": "#000000", "button": "#000000", "buttonText": "#FFFFFF"]

    /// An activity that ended while the phone was locked is still taken back from the server.
    func testALockedPhoneDoesNotForgetWhichActivitiesItToldOf() async {
        let world = World(), notes = FakeStorage()
        world.server.sendsCodes = true
        world.server.setActivity("trip-7", #"{"state": {"minutes": 7}, "timestamp": 1800000000, "ended": false}"#)
        let first = ActivityDesk(core: await loggedIn(world), storage: notes) { _ in nil }
        await first.allowsStarts(of: "Trip", token: "aa", channels: true)
        await first.shows("trip-7", of: "Trip", token: "bb") { _ in }
        world.server.clearCalls()

        lock(world, true)
        notes.locked = true
        notes.clearCounts()
        let core = await world.launch()
        let second = ActivityDesk(core: core, storage: notes) { _ in nil }
        await second.allowsStarts(of: "Trip", token: "aa", channels: true)
        await second.isShowing([], of: "Trip")
        XCTAssertEqual(notes.saves, 0)
        XCTAssertEqual(world.server.lines, [])

        lock(world, false)
        notes.locked = false
        await sync(core)
        await second.sync()
        XCTAssertFalse(world.server.lines.contains("PUT /device/activity-types/Trip"), "it was told already")
        XCTAssertEqual(world.server.lines.filter { $0 == "DELETE /device/activities/trip-7" }.count, 1)
    }
}
