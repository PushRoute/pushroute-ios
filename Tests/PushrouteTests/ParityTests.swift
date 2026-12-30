import Foundation
import XCTest

@testable import Pushroute

/// What both SDKs do alike, where they did not.
final class ParityTests: XCTestCase {
    func testLeavingAGroupTheBackendAddedReachesTheServerOnceADay() async {
        let world = World()
        let core = await world.launch()
        world.server.change(world.deviceId) { $0.groups = ["vip"]; $0.tags = ["tier": "gold"] }
        world.server.clearCalls()
        core.setGroup("vip", joined: false)
        core.changeTags(remove: ["tier"])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["DELETE /device/groups/vip", "PATCH /device/tags"])
        XCTAssertEqual(world.device.groups, [])
        XCTAssertEqual(world.device.tags.count, 0)

        // An app that says it at every launch does not call at every launch.
        let next = await world.launch()
        for _ in 0..<3 { next.setGroup("vip", joined: false); next.changeTags(remove: ["tier"]) }
        await next.waitUntilIdle()
        XCTAssertEqual(world.server.lines.count, 2)
        world.clock.advance(86_400)
        await sync(next)
        world.server.clearCalls()
        next.setGroup("vip", joined: false)
        await next.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["DELETE /device/groups/vip"])
        // Joining and leaving is as before.
        next.setGroup("vip", joined: true)
        await next.waitUntilIdle()
        next.setGroup("vip", joined: false)
        await next.waitUntilIdle()
        XCTAssertEqual(world.device.groups, [])
    }

    func testLeavingDoesNotWakeAnErasedInstallation() async throws {
        let world = World()
        let core = await world.launch()
        try await core.erase()
        world.server.clearCalls()
        core.setGroup("g", joined: false)
        core.changeTags(remove: ["t"])
        core.logout()
        core.setOptedIn(false)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.calls.count, 0)
        XCTAssertNil(world.secrets.item)
    }

    func testErasingForgetsTheLanguageAndTheSwitchAndWhatWaitedForIt() async throws {
        let world = World()
        world.system.current = .granted
        let core = await world.launch()
        core.setLanguage("fr")
        core.setOptedIn(false)
        core.clicked(userInfo: ["push": ["id": "m1", "url": "myapp://x"]], button: nil)
        await core.waitUntilIdle()
        try await core.erase()
        XCTAssertEqual(core.state.language, "en-US")
        XCTAssertTrue(core.state.isOptedIn)
        let clicks = Box<String>()
        core.onClick { clicks.add($0.messageId) }
        XCTAssertEqual(clicks.all, [])
        // Set again before the app asks for something, it goes with the new device.
        core.setLanguage("pt-BR")
        core.setGroup("g", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.fields["language"] as? String, "pt-BR")
    }

    func testErasingBeforeInitializeWithNothingInTheKeychainForgetsWhatWaits() async throws {
        let world = World()
        let core = world.process()
        core.changeTags(set: ["plan": "pro"])
        core.login(user: "user-1", proof: "p")
        try await core.erase()
        XCTAssertEqual(core.state.tags, [:])
        XCTAssertNil(core.state.userId)
        XCTAssertFalse(core.state.hasPendingChanges)
        try await core.erase()
        await world.start(core)
        XCTAssertTrue(world.server.calls.isEmpty, "silent until something is asked")
        core.setGroup("g", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device/groups/g"])

        // With nothing at all, it says that it was not set up.
        do {
            try await World().process().erase()
            XCTFail("it must throw")
        } catch {
            XCTAssertEqual(error as? PushError, .notInitialized)
        }
    }

    func testTheTokenIsAskedForAgainWhenTheErasedComesBack() async throws {
        for policy in [PushTokenRequest.always, .onceAllowed] {
            let world = World()
            world.system.current = .granted
            world.tokenRequest = policy
            let core = await world.launch()
            try await core.erase()
            let before = world.system.tokenRequests
            core.setGroup("g", joined: true)
            XCTAssertEqual(world.system.tokenRequests, before + 1, "and not at the next return to the app")
            await core.waitUntilIdle()
            core.setOptedIn(false)
            await core.refresh()
            let out = world.system.tokenRequests
            XCTAssertEqual(out, before + (policy == .always ? 2 : 1))
            core.setOptedIn(true)
            XCTAssertEqual(world.system.tokenRequests, out + 1)
            await core.waitUntilIdle()
        }
    }

    func testARefusedLoginLeavesNobodyElseLoggedIn() async {
        for sendsCodes in [true, false] {
            let world = World()
            world.server.sendsCodes = sendsCodes
            let core = await world.launch()
            let good = proof(expiring: world.clock.now + 600)
            world.server.accept(proof: good)
            core.login(user: "one", proof: good)
            await core.waitUntilIdle()
            core.login(user: "two", proof: "bad")
            await core.waitUntilIdle()
            XCTAssertNil(world.device.user, "the notifications of the first are not for the second")
            XCTAssertEqual(core.state.userId, "two")
            XCTAssertEqual(core.state.loginStatus, .needsProof)
            core.setProofProvider { _ in good }
            await core.waitUntilIdle()
            XCTAssertEqual(world.device.user, "two")
            XCTAssertEqual(core.state.loginStatus, .loggedIn)

            // And back to who was there.
            core.setProofProvider(nil)
            core.login(user: "three", proof: "bad")
            core.login(user: "two", proof: good)
            await core.waitUntilIdle()
            XCTAssertEqual(world.device.user, "two")
        }
    }

    func testALogoutWhileARefusedLoginIsOnItsWayIsTheLastWord() async {
        let world = World()
        let core = await world.launch()
        world.server.sendsCodes = true
        for _ in 0..<50 {
            core.login(user: "one", proof: "bad")
            await Task.yield()
            core.logout()
            await core.waitUntilIdle()
            XCTAssertEqual(core.state.loginStatus, .loggedOut)
            XCTAssertNil(core.state.userId)
        }
    }

    func testLengthsAreThoseOfTheServer() {
        // One character for a reader, and two for the server.
        let accent = "e\u{301}"
        XCTAssertNil(PushLimits.problem(key: "k", value: .string(String(repeating: accent, count: 128))))
        XCTAssertNotNil(PushLimits.problem(key: "k", value: .string(String(repeating: accent, count: 129))))
        XCTAssertFalse(PushLimits.isGroupName(String(repeating: accent, count: 33)))
        XCTAssertTrue(PushLimits.isGroupName(String(repeating: "🎉", count: 64)))
    }

    func testATokenTheServerWouldNotTakeDoesNotStopTheRegistration() async {
        let world = World()
        let core = await world.launch()
        core.received(deviceToken: Data(repeating: 1, count: 257))
        core.received(deviceToken: Data())
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device"])
        core.received(deviceToken: Data(repeating: 1, count: 256))
        await core.waitUntilIdle()
        XCTAssertEqual((world.device.fields["token"] as? String)?.count, 512)
    }

    func testABlankLanguageIsTheOneOfTheSystem() async {
        let world = World()
        let core = await world.launch()
        core.setLanguage("fr")
        core.setLanguage(String(repeating: "x", count: 36))
        XCTAssertEqual(core.state.language, "fr")
        core.setLanguage(" ")
        XCTAssertEqual(core.state.language, "en-US")
        await core.waitUntilIdle()
    }

    func testTheNotificationSettingsOpenAndSayWhenTheyCannot() async {
        let world = World()
        let core = await world.launch()
        let opened = await core.openSettings()
        XCTAssertTrue(opened)
        XCTAssertEqual(world.system.settingsOpened, 1)
        // As from an app extension.
        world.system.settingsCanOpen = false
        let again = await core.openSettings()
        XCTAssertFalse(again)
        XCTAssertEqual(world.system.settingsOpened, 1)
        // Nothing is sent for it.
        world.server.clearCalls()
        _ = await core.openSettings()
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, [])
    }

    func testClearAllTakesOnlyThePlatformsNotificationsOffTheScreen() async {
        let world = World()
        let core = await world.launch()
        world.system.delivered = [
            ["push": #"{"id":"m1"}"#, "title": "ours"],
            ["title": "the app's own"],
            ["push": "not a message of the platform"],
            ["push": #"{"id":"m2"}"#],
        ]
        world.server.clearCalls()
        await core.clearAll()
        XCTAssertEqual(world.system.delivered, [["title": "the app's own"], ["push": "not a message of the platform"]])
        // Nothing is sent for it, and a second time finds nothing.
        await core.clearAll()
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, [])
    }

    func testTheBadgeIsSetAndSaysWhenTheSystemDoesNotTakeIt() async {
        let world = World()
        let core = await world.launch()
        let set = await core.setBadge(3)
        XCTAssertTrue(set)
        XCTAssertEqual(world.system.badge, 3)
        _ = await core.setBadge(-2)
        XCTAssertEqual(world.system.badge, 0, "below zero is no number")
        world.system.badgeTaken = false
        let again = await core.setBadge(5)
        XCTAssertFalse(again)
        XCTAssertEqual(world.system.badge, 0)
    }
}
