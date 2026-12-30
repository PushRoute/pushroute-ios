import Foundation
import XCTest
@testable import Pushroute

/// A bad network and an app killed halfway: nothing is lost, nothing is done twice, and the start of the app waits for nothing.
final class BadConditionsTests: XCTestCase {
    func testAnAnswerLostAfterTheServerTookTheChangeSendsItAgainAndTheServerHasItOnce() async {
        let world = World()
        let losing = LosingTransport(world.server)
        world.transport = losing
        let core = await world.launch()
        losing.loseAnswer(to: "PATCH /device/tags")
        losing.loseAnswer(to: "PUT /device/groups/offers")
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        // Sent again, at once or at the next pass: the answer never came, so it was not taken as done.
        await sync(core)
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(world.device.tags["plan"] as? String, "pro")
        XCTAssertEqual(world.device.groups, ["offers"])
        XCTAssertEqual(world.server.lines.filter { $0 == "PATCH /device/tags" }.count, 2)
        XCTAssertEqual(world.server.lines.filter { $0 == "PUT /device/groups/offers" }.count, 2)
    }

    func testAnAppKilledWithAChangeOnItsWaySendsItAtTheNextStartOnce() async {
        let world = World()
        await world.launch()
        world.server.offline = true
        let before = await world.launch()
        before.changeTags(set: ["plan": "pro"])
        await before.waitUntilIdle()
        XCTAssertTrue(before.state.hasPendingChanges)

        // Killed: another process over the same notes.
        world.server.offline = false
        world.server.clearCalls()
        let after = await world.launch()
        XCTAssertFalse(after.state.hasPendingChanges)
        XCTAssertEqual(world.device.tags["plan"] as? String, "pro")
        XCTAssertEqual(world.server.lines.filter { $0 == "PATCH /device/tags" }.count, 1)

        world.server.clearCalls()
        await world.launch()
        XCTAssertFalse(world.server.lines.contains("PATCH /device/tags"))
    }

    func testAFullDiskLosesNothingInThisRun() async {
        let world = World()
        world.storage.full = true
        let core = await world.launch()
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertTrue(core.state.isRegistered)
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(world.device.tags["plan"] as? String, "pro")
        XCTAssertEqual(world.device.groups, ["offers"])
        XCTAssertNil(world.storage.load())
    }

    func testANetworkThatComesAndGoesLosesNothingAndKeepsTheOrder() async {
        let world = World()
        let core = await world.launch()
        for round in 1...4 {
            world.server.offline = round % 2 == 1
            core.changeTags(set: ["round": .string("\(round)")])
            if round == 2 { core.setGroup("two", joined: true) }
            if round == 3 { core.setGroup("two", joined: false) }
            await sync(core)
        }
        world.server.offline = false
        await sync(core)
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(world.device.tags["round"] as? String, "4")
        XCTAssertEqual(world.device.groups, [])
    }

    func testASlowServerDoesNotHoldUpTheCallsOfTheApp() async {
        let world = World()
        let slow = OneSecondTransport(world.server)
        world.transport = slow
        let core = world.process()
        core.configure(PushConfiguration(appId: world.server.app, appKey: world.appKey, baseURL: world.baseURL))
        let start = Date()
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        _ = core.state
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "the calls return before the server answers")
        XCTAssertEqual(core.state.tags["plan"], "pro")
        await core.refresh()
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.tags["plan"] as? String, "pro")
    }
}

/// Every answer takes a second.
final class OneSecondTransport: PushTransport, @unchecked Sendable {
    let server: FakeServer
    init(_ server: FakeServer) { self.server = server }
    func send(_ request: URLRequest) async throws -> HTTPAnswer {
        try await Task.sleep(nanoseconds: 1_000_000_000)
        return try await server.send(request)
    }
}
