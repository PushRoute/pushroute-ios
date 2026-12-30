import Foundation
import XCTest

@testable import Pushroute

/// What a launch costs the app, counted and not timed: how often the SDK reads and writes, and what it sends. The time and
/// the memory need a phone.
final class LaunchCostTests: XCTestCase {
    func testALaunchWithNothingNewReadsOnceAndSendsNothing() async {
        let world = World()
        world.system.current = .granted
        let first = await world.launch()
        first.received(deviceToken: Data(repeating: 0xab, count: 32))
        first.changeTags(set: ["plan": "pro"])
        first.setGroup("offers", joined: true)
        await first.waitUntilIdle()

        world.server.clearCalls()
        world.storage.clearCounts()
        world.secrets.clearCounts()
        let second = await world.launch()
        second.received(deviceToken: Data(repeating: 0xab, count: 32))
        await second.waitUntilIdle()
        XCTAssertTrue(second.state.isTokenRegistered)
        XCTAssertEqual(world.server.lines, [])
        XCTAssertEqual(world.storage.loads, 1)
        XCTAssertEqual(world.storage.saves, 0)
        XCTAssertEqual(world.secrets.loads, 1)
        XCTAssertEqual(world.secrets.saves, 0)

        // The day after, one call says that the app is in use.
        world.clock.advance(86_401)
        await second.refresh()
        await second.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["PUT /device"])
    }

    func testTheFirstLaunchIsOneSmallCall() async {
        let world = World()
        _ = await world.launch()
        XCTAssertEqual(world.server.lines, ["PUT /device"])
        XCTAssertLessThan(world.server.calls[0].body.utf8.count, 512)
        XCTAssertEqual(world.secrets.saves, 1)
    }
}
