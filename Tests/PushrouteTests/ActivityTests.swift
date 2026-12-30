import Foundation
import XCTest

@testable import Pushroute

/// What is told of the Live Activities, without ActivityKit, which exists only on an iPhone.
final class ActivityTests: XCTestCase {
    private let state = #"{"state": {"minutes": 7}, "timestamp": 1800000000, "ended": false}"#

    private func desk(_ core: PushCore, _ storage: FakeStorage = FakeStorage(), delays: [TimeInterval] = []) -> ActivityDesk {
        ActivityDesk(core: core, storage: storage) { delays.dropFirst($0).first }
    }

    private func world() -> World {
        let world = World()
        world.server.sendsCodes = true
        return world
    }

    func testAStartTokenIsToldOncePerDayAndWhenItChanges() async {
        let (world, storage) = (world(), FakeStorage())
        let core = await world.launch()
        let first = desk(core, storage)
        await first.allowsStarts(of: "Trip", token: "aa", channels: true)
        await first.allowsStarts(of: "Trip", token: "aa", channels: true)
        await first.allowsStarts(of: "Trip", token: "not hexadecimal", channels: true)
        XCTAssertEqual(world.device.starts, ["Trip": "aa"])
        XCTAssertEqual(world.server.bodies("PUT /device/activity-types/Trip"), [["token": "aa", "channels": true]])

        // The next launch says nothing new, and a new token replaces the old one.
        let second = desk(await world.launch(), storage)
        await second.allowsStarts(of: "Trip", token: "aa", channels: true)
        XCTAssertEqual(world.server.bodies("PUT /device/activity-types").count, 1)
        await second.allowsStarts(of: "Trip", token: "bb", channels: true)
        XCTAssertEqual(world.device.starts, ["Trip": "bb"])
        world.clock.advance(86_401)
        await second.sync()
        XCTAssertEqual(world.server.bodies("PUT /device/activity-types").count, 3)
    }

    func testAServerThatNeverKnowsTheDeviceIsNotAskedWithoutAPause() async throws {
        let world = world()
        let core = await world.launch()
        let desk = desk(core)
        core.onRegistrationLost { Task { await desk.registrationLost() } }
        for _ in 0..<50 { world.server.answer("PUT /device/activity-types/Trip", with: 404, code: "unknown_device") }
        await desk.allowsStarts(of: "Trip", token: "aa", channels: true)
        try await Task.sleep(nanoseconds: 200_000_000)
        await core.waitUntilIdle()
        XCTAssertLessThan(world.server.lines.filter { $0 == "PUT /device/activity-types/Trip" }.count, 3)
    }

    func testNothingIsToldBeforeTheDeviceIsRegistered() async {
        let world = world()
        world.server.offline = true
        let core = await world.launch()
        let desk = desk(core)
        await desk.allowsStarts(of: "Trip", token: "aa", channels: false)
        XCTAssertEqual(world.server.lines, [])
        world.server.offline = false
        await desk.sync()
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device/activity-types/Trip"])
    }

    func testAnActivityIsFollowedAndTakesTheStateOfTheServer() async {
        let world = world()
        let storage = FakeStorage()
        world.server.setActivity("trip-7", state)
        let core = await world.launch()
        let desk = desk(core, storage)
        let answers = Box<Data>()
        await desk.shows("trip-7", of: "Trip", token: "aa") { answers.add($0) }
        await desk.shows("trip-7", of: "Trip", token: "aa") { answers.add($0) }
        XCTAssertEqual(world.device.follows, ["trip-7": "aa"])
        XCTAssertEqual(answers.all.count, 1)
        struct Minutes: Decodable { let minutes: Int }
        let now = try? JSONDecoder().decode(ActivityNow<Minutes>.self, from: answers.all[0])
        XCTAssertEqual(now?.state.minutes, 7)
        XCTAssertEqual(now?.ended, false)
        await desk.shows("trip-7", of: "Trip", token: "bb") { answers.add($0) }
        XCTAssertEqual(world.device.follows, ["trip-7": "bb"])

        await desk.ended("trip-7")
        await desk.ended("trip-7")
        await desk.ended("another")
        XCTAssertEqual(world.device.follows, [:])
        XCTAssertEqual(world.server.lines.filter { $0.hasPrefix("DELETE") }, ["DELETE /device/activities/trip-7"])
    }

    func testOneThatWentWhileTheAppWasClosedIsTold() async {
        let world = world()
        let storage = FakeStorage()
        for id in ["trip-7", "trip-8", "order-1"] { world.server.setActivity(id, state) }
        let first = desk(await world.launch(), storage)
        await first.shows("trip-7", of: "Trip", token: "aa") { _ in }
        await first.shows("trip-8", of: "Trip", token: "bb") { _ in }
        await first.shows("order-1", of: "Order", token: "cc") { _ in }
        let second = desk(await world.launch(), storage)
        await second.isShowing(["trip-8"], of: "Trip")
        XCTAssertEqual(world.device.follows, ["trip-8": "bb", "order-1": "cc"])
        // Half a day later they are over, whatever anybody said.
        world.clock.advance(12 * 3_600)
        await second.allowsStarts(of: "Trip", token: "aa", channels: true)
        let notes = try? JSONDecoder().decode(ActivityDesk.Notes.self, from: storage.load()!)
        XCTAssertEqual(notes?.follows, [:])
    }

    func testTheBackendMayMakeTheActivityAMomentLater() async {
        let world = world()
        let core = await world.launch()
        let desk = desk(core)
        await desk.shows("late", of: "Order", token: "aa") { _ in }
        XCTAssertEqual(world.device.follows, [:])
        world.server.setActivity("late", state)
        await desk.sync()
        XCTAssertEqual(world.device.follows, ["late": "aa"])
        // One that never comes is not asked for without end.
        await desk.shows("never", of: "Order", token: "bb") { _ in }
        for _ in 0..<10 { await desk.sync() }
        XCTAssertEqual(world.server.lines.filter { $0 == "PUT /device/activities/never" }.count, 5)
    }

    func testItTriesAgainByItself() async throws {
        let world = world()
        let core = await world.launch()
        let desk = desk(core, delays: [0.01, 0.01])
        world.server.answer("PUT /device/activity-types", with: 502)
        await desk.allowsStarts(of: "Trip", token: "aa", channels: true)
        for _ in 0..<200 where world.device.starts.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(world.device.starts, ["Trip": "aa"])
    }

    func testARefusalIsNotRepeatedAndAServerThatForgotTheDeviceIsToldAgain() async {
        let world = world()
        let core = await world.launch()
        let desk = desk(core)
        // A server from before the Live Activities.
        world.server.answer("PUT /device/activity-types", with: 404, code: "not_found")
        await desk.allowsStarts(of: "Trip", token: "aa", channels: true)
        await desk.sync()
        XCTAssertEqual(world.server.bodies("PUT /device/activity-types").count, 1)

        await desk.allowsStarts(of: "Trip", token: "bb", channels: true)
        world.server.forgetEverything()
        await desk.allowsStarts(of: "Order", token: "cc", channels: true)
        await desk.sync()
        XCTAssertEqual(world.device.starts, ["Trip": "bb", "Order": "cc"])

        // Asked to wait, it waits with the rest of the SDK.
        world.server.answer("PUT /device/activity-types", HTTPAnswer(status: 429, retryAfter: "100"))
        await desk.allowsStarts(of: "Order", token: "dd", channels: true)
        world.server.clearCalls()
        await desk.sync()
        XCTAssertEqual(world.server.lines, [])
        world.clock.advance(200)
        await desk.sync()
        XCTAssertEqual(world.device.starts["Order"], "dd")
    }

    func testWhatIsRegisteredAgainIsToldOfTheActivitiesAgain() async {
        let world = world()
        world.server.setActivity("trip-7", state)
        let core = await world.launch()
        let desk = desk(core)
        await desk.allowsStarts(of: "Trip", token: "aa", channels: true)
        await desk.shows("trip-7", of: "Trip", token: "bb") { _ in }

        // The server lost the device, and it is a change of tags that finds out.
        world.server.forgetEverything()
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        await desk.sync()
        XCTAssertEqual(world.device.starts, ["Trip": "aa"])
        XCTAssertEqual(world.device.follows, ["trip-7": "bb"])

        // The same app at another address.
        world.server.forgetEverything()
        world.server.clearCalls()
        core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: URL(string: "https://other.example.test")!))
        await core.refresh()
        await core.waitUntilIdle()
        await desk.sync()
        XCTAssertEqual(Set(world.server.calls.map(\.host)), ["other.example.test"])
        XCTAssertEqual(world.device.starts, ["Trip": "aa"])
        XCTAssertEqual(world.device.follows, ["trip-7": "bb"])

        // And once only.
        world.server.clearCalls()
        await desk.sync()
        XCTAssertEqual(world.server.lines, [])
    }

    func testAnErasedPhoneSaysNothing() async throws {
        let world = world()
        let storage = FakeStorage()
        let core = await world.launch()
        let desk = desk(core, storage)
        await desk.allowsStarts(of: "Trip", token: "aa", channels: true)
        try await core.erase()
        await desk.forget()
        XCTAssertNil(storage.load())
        world.server.clearCalls()
        await desk.sync()
        XCTAssertEqual(world.server.lines, [])
        // It is another device from then on, and the new one can be told.
        core.setOptedIn(true)
        await desk.sync()
        XCTAssertEqual(world.device.starts, ["Trip": "aa"])
    }

    // MARK: A shared phone

    private let hers = #"{"state": {}, "timestamp": 1, "ended": false, "forUser": true}"#

    /// A phone where ana is logged in, with an activity of hers, one of everybody and one the server has not answered of.
    private func anasPhone(_ world: World, _ storage: FakeStorage, _ ended: Box<String>) async -> (PushCore, ActivityDesk) {
        world.server.setActivity("hers", hers)
        world.server.setActivity("open", state)
        let core = await world.launch()
        let desk = desk(core, storage)
        for user in ["ana", "bob"] { world.server.accept(proof: "proof-\(user)") }
        core.login(user: "ana", proof: "proof-ana")
        await core.waitUntilIdle()
        for id in ["hers", "open", "unanswered"] {
            await desk.appears(id) { ended.add(id) }
            await desk.shows(id, of: "Trip", token: "aa") { _ in }
        }
        XCTAssertEqual(ended.all, [])
        return (core, desk)
    }

    func testWhoLogsOutTakesTheirActivitiesAlong() async {
        let (world, ended) = (world(), Box<String>())
        let (core, desk) = await anasPhone(world, FakeStorage(), ended)
        core.logout()
        await desk.checkUser()
        XCTAssertEqual(Set(ended.all), ["hers", "unanswered"])
        XCTAssertEqual(world.device.follows, ["open": "aa"])
        XCTAssertNil(world.device.user)
        await desk.sync()
        XCTAssertEqual(ended.all.count, 2, "once each")
    }

    func testAnotherPersonDoesNotSeeThoseOfTheLast() async {
        let (world, ended) = (world(), Box<String>())
        let (core, desk) = await anasPhone(world, FakeStorage(), ended)
        core.login(user: "ana", proof: "proof-ana")
        await desk.checkUser()
        XCTAssertEqual(ended.all, [], "the same person")
        // Without a connection they go from the screen all the same, and the server is told later.
        world.server.offline = true
        core.login(user: "bob", proof: "proof-bob")
        await desk.checkUser()
        XCTAssertEqual(Set(ended.all), ["hers", "unanswered"])
        XCTAssertEqual(world.device.follows, ["hers": "aa", "open": "aa"])
        world.server.offline = false
        await desk.sync()
        XCTAssertEqual(world.device.follows, ["open": "aa"])
        XCTAssertEqual(world.device.user, "bob")
    }

    func testAStartThatWasOnItsWayWhenThePersonLeftIsEnded() async {
        let (world, ended) = (world(), Box<String>())
        let (core, desk) = await anasPhone(world, FakeStorage(), ended)
        core.logout()
        await desk.checkUser()
        // The server says it is not for this phone.
        await desk.appears("late") { ended.add("late") }
        await desk.shows("late", of: "Trip", token: "bb") { _ in }
        XCTAssertTrue(ended.all.contains("late"))
        // One that the app started by itself waits for its backend, as always.
        _ = await desk.ask("mine")
        await desk.appears("mine") { ended.add("mine") }
        await desk.shows("mine", of: "Trip", token: "cc") { _ in }
        // Also where there are no channels to ask for, as before iOS 18.
        await desk.isOwn("older")
        await desk.appears("older") { ended.add("older") }
        await desk.shows("older", of: "Trip", token: "cc") { _ in }
        // And an hour later none is of who left.
        world.clock.advance(3_601)
        await desk.appears("other") { ended.add("other") }
        await desk.shows("other", of: "Trip", token: "dd") { _ in }
        XCTAssertFalse(ended.all.contains("mine") || ended.all.contains("older") || ended.all.contains("other"))
    }

    func testNothingIsAskedWhileTheServerStillHasWhoLeft() async {
        let (world, ended) = (world(), Box<String>())
        let (core, desk) = await anasPhone(world, FakeStorage(), ended)
        world.server.setActivity("late", hers)
        for _ in 0..<20 { world.server.answer("DELETE /device/user", with: 502) }
        world.server.clearCalls()
        core.logout()
        await core.waitUntilIdle()
        await desk.appears("late") { ended.add("late") }
        await desk.shows("late", of: "Trip", token: "bb") { _ in }
        XCTAssertFalse(world.server.lines.contains("PUT /device/activities/late"))
    }

    func testALogoutJustBeforeTheAppDiedIsSeenAtTheNextLaunch() async {
        let (world, storage, ended) = (world(), FakeStorage(), Box<String>())
        let (core, _) = await anasPhone(world, storage, ended)
        core.logout()
        await core.waitUntilIdle()
        let next = desk(await world.launch(), storage)
        await next.appears("hers") { ended.add("hers") }
        await next.appears("open") { ended.add("open") }
        XCTAssertEqual(ended.all, ["hers"])
        await next.sync()
        XCTAssertEqual(world.device.follows, ["open": "aa"])
    }

    func testAnEraseEndsThemToo() async throws {
        let (world, ended) = (world(), Box<String>())
        let (core, desk) = await anasPhone(world, FakeStorage(), ended)
        try await core.erase()
        await desk.forget()
        XCTAssertEqual(Set(ended.all), ["hers", "unanswered"])
        await desk.appears("late") { ended.add("late") }
        await desk.shows("late", of: "Trip", token: "bb") { _ in }
        XCTAssertTrue(ended.all.contains("late"))
    }

    func testAskingSaysTheChannelAndNeverFollows() async {
        let world = world()
        world.server.setActivity("trip-7", #"{"state": {}, "timestamp": 1, "ended": false, "channel": "Y2g="}"#)
        let core = await world.launch()
        let desk = desk(core)
        let answer = await desk.ask("trip-7")
        XCTAssertTrue(String(decoding: answer ?? Data(), as: UTF8.self).contains("Y2g="))
        let (nothing, odd) = (await desk.ask("nothing"), await desk.ask("a/b"))
        XCTAssertNil(nothing)
        XCTAssertNil(odd)
        XCTAssertEqual(world.device.follows, [:])
        XCTAssertEqual(world.server.calls.filter { $0.path.hasPrefix("/device/activities") }.count, 2)
    }
}
