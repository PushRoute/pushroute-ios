import Foundation
import XCTest
@testable import Pushroute

private func silent(_ id: String, data: [String: String] = [:]) -> [AnyHashable: Any] {
    ["aps": ["content-available": 1], "push": ["id": id, "data": data]]
}

/// Collects what the system would be told.
private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Bool] = []
    var given: [Bool] { lock.guarded { all } }
    func add(_ value: Bool) { lock.guarded { all.append(value) } }
    func wait(for count: Int, seconds: TimeInterval = 5) async {
        let end = Date().addingTimeInterval(seconds)
        while given.count < count, Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    }
}

final class SilentTests: XCTestCase {
    func testASilentMessageReachesTheHandlerAndTheSystemIsToldAfterIt() async {
        let world = World()
        let core = await world.launch()
        let seen = Box<String>()
        core.onSilent { message in
            try? await Task.sleep(nanoseconds: 50_000_000)
            seen.add(message.data["sync"] ?? "")
            return true
        }
        let answers = Answers()
        XCTAssertTrue(core.arrivedInBackground(userInfo: silent("m1", data: ["sync": "orders"])) { answers.add($0) })
        await answers.wait(for: 1)
        XCTAssertEqual(seen.all, ["orders"], "the handler ended before the system was told")
        XCTAssertEqual(answers.given, [true])
    }

    func testWithNoHandlerTheSystemIsToldAtOnce() async {
        let world = World()
        let core = await world.launch()
        let answers = Answers()
        XCTAssertTrue(core.arrivedInBackground(userInfo: silent("m1")) { answers.add($0) })
        XCTAssertEqual(answers.given, [false])
        core.onSilent { _ in true }
        core.onSilent(nil)
        XCTAssertTrue(core.arrivedInBackground(userInfo: silent("m2")) { answers.add($0) })
        XCTAssertEqual(answers.given, [false, false])
    }

    func testAMessageWithSomethingToShowIsNotHandedOver() async {
        let world = World()
        let core = await world.launch()
        let calls = Box<String>()
        core.onSilent { _ in calls.add("called"); return true }
        let answers = Answers()
        let visible: [AnyHashable: Any] = ["aps": ["alert": ["title": "Hi"], "content-available": 1], "push": ["id": "m1"]]
        XCTAssertTrue(core.arrivedInBackground(userInfo: visible) { answers.add($0) })
        XCTAssertEqual(answers.given, [false])
        XCTAssertEqual(calls.all, [])
    }

    func testAMessageOfAnotherPlatformIsLeftAlone() async {
        let world = World()
        let core = await world.launch()
        core.onSilent { _ in true }
        let answers = Answers()
        XCTAssertFalse(core.arrivedInBackground(userInfo: ["aps": ["content-available": 1]]) { answers.add($0) })
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(answers.given, [])
    }

    func testAHandlerThatTakesTooLongDoesNotHoldTheSystemAndIsToldOnce() async {
        let world = World()
        world.silentLimit = 0.1
        let core = await world.launch()
        core.onSilent { _ in
            try? await Task.sleep(nanoseconds: 400_000_000)
            return true
        }
        let answers = Answers()
        XCTAssertTrue(core.arrivedInBackground(userInfo: silent("m1")) { answers.add($0) })
        await answers.wait(for: 1)
        XCTAssertEqual(answers.given, [false])
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(answers.given, [false], "the late answer of the handler is not given again")
        XCTAssertTrue(world.logs.lines.contains { $0.1.contains("took more than") })
    }

    func testTheArrivalIsConfirmedAlsoWithAHandler() async {
        let world = World()
        let core = await world.launch()
        core.onSilent { _ in false }
        let answers = Answers()
        _ = core.arrivedInBackground(userInfo: silent("m1").merging(["push": ["id": "m1", "receipt": true]]) { $1 }) { answers.add($0) }
        await answers.wait(for: 1)
        await sync(core)
        XCTAssertEqual(answers.given, [false])
        XCTAssertTrue(world.server.lines.contains { $0.hasPrefix("POST /messages/m1/received") }, "\(world.server.lines)")
    }
}
