import Foundation
import XCTest

@testable import Pushroute

/// What is told of the widgets, without WidgetKit, which exists only on an iPhone.
final class WidgetTests: XCTestCase {
    /// What the system would say. Nil: nothing.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _placed: PlacedWidgets?
        private var _knowsControls = true
        init(_ placed: PlacedWidgets?) { _placed = placed }
        var placed: PlacedWidgets? {
            get { lock.guarded { _placed } }
            set { lock.guarded { _placed = newValue } }
        }
        var knowsControls: Bool {
            get { lock.guarded { _knowsControls } }
            set { lock.guarded { _knowsControls = newValue } }
        }
        var seen: SeenWidgets? { placed.map { SeenWidgets(placed: $0, knowsControls: knowsControls) } }
    }

    private let line = "PUT /device/widgets"

    private func world() -> World {
        let world = World()
        world.server.sendsCodes = true
        return world
    }

    private func desk(_ core: PushCore, _ storage: FakeStorage, _ phone: Phone) -> WidgetDesk {
        WidgetDesk(core: core, storage: storage) { phone.seen }
    }

    private func told(_ world: World) -> Int { world.server.lines.filter { $0 == line }.count }

    func testTheWidgetsAreToldAlsoWhenTheSystemSaysNothingOfTheControls() async {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets(widgets: true, token: "aa")))
        for _ in 0..<3 { world.server.answer(line, HTTPAnswer(body: Data("{}".utf8), status: 200)) }
        let desk = desk(await world.launch(), storage, phone)
        phone.knowsControls = false
        await desk.sync()
        XCTAssertEqual(world.server.bodies(line).last, ["widgets": true, "token": "aa"])
        phone.knowsControls = true
        phone.placed = PlacedWidgets(widgets: true, token: "aa", controls: ["cc"])
        await desk.sync()
        // Those that it said before stay.
        phone.knowsControls = false
        phone.placed = PlacedWidgets(widgets: true, token: "bb")
        await desk.sync()
        XCTAssertEqual(world.server.bodies(line).last, ["widgets": true, "token": "bb", "controls": ["cc"]])
        await desk.sync()
        XCTAssertEqual(told(world), 3)
    }

    func testAnAppWithNoWidgetMakesNoCallAndKeepsNothing() async {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets()))
        let desk = desk(await world.launch(), storage, phone)
        await desk.sync()
        phone.placed = nil
        await desk.sync()
        XCTAssertEqual(told(world), 0)
        XCTAssertNil(storage.load())
    }

    func testWhatIsPlacedIsToldWhenItChangesAndOnceAWeek() async {
        let (world, storage) = (world(), FakeStorage())
        let phone = Phone(PlacedWidgets(widgets: true, token: "aa", controls: ["cc", "bb", "cc"]))
        let first = desk(await world.launch(), storage, phone)
        await first.sync()
        await first.sync()
        XCTAssertEqual(told(world), 1)
        XCTAssertEqual(world.device.widgets?["token"] as? String, "aa")
        XCTAssertEqual(world.device.widgets?["controls"] as? [String], ["bb", "cc"])

        // The next launch says nothing new.
        let second = desk(await world.launch(), storage, phone)
        await second.sync()
        XCTAssertEqual(told(world), 1)
        phone.placed = PlacedWidgets(widgets: true, token: "dd")
        await second.sync()
        XCTAssertEqual(told(world), 2)
        XCTAssertNil(world.device.widgets?["controls"])
        world.clock.advance(7 * 86_400)
        await second.sync()
        XCTAssertEqual(told(world), 3)

        // The system did not say: it is not that there are none.
        phone.placed = nil
        await second.sync()
        XCTAssertEqual(told(world), 3)
        // And that there are none is told, once.
        phone.placed = PlacedWidgets()
        await second.sync()
        world.clock.advance(7 * 86_400)
        await second.sync()
        XCTAssertEqual(told(world), 4)
        XCTAssertEqual(world.device.widgets?["widgets"] as? Bool, false)
        XCTAssertEqual(world.device.widgets?.count, 1)
    }

    func testOnlyWhatCanBeATokenGoesAndNoMoreThanTheServerTakes() {
        let many = (10..<40).map(String.init)
        let placed = PlacedWidgets(widgets: true, token: "not hexadecimal", controls: many + ["", "zz"])
        XCTAssertNil(placed.token)
        XCTAssertEqual(placed.controls, Array(many.prefix(16)))
        XCTAssertNil(PlacedWidgets(widgets: false, token: "aa").token, "a token with no widget is of nothing")
        XCTAssertTrue(PlacedWidgets(controls: ["zz"]).isEmpty)
    }

    func testWithNoConnectionItWaitsForTheNextTime() async {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets(widgets: true)))
        let core = await world.launch()
        let desk = desk(core, storage, phone)
        world.server.offline = true
        await desk.sync()
        XCTAssertNil(storage.load())
        world.server.offline = false
        await desk.sync()
        XCTAssertEqual(world.device.widgets?["widgets"] as? Bool, true)
    }

    func testAServerFromBeforeIsAskedOnceADay() async {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets(widgets: true)))
        let desk = desk(await world.launch(), storage, phone)
        world.server.answer(line, with: 404, code: "not_found")
        await desk.sync()
        await desk.sync()
        XCTAssertEqual(told(world), 1)
        XCTAssertTrue(world.logs.lines.contains { $0.1.contains("widgets") })
        world.clock.advance(86_400)
        await desk.sync()
        XCTAssertEqual(told(world), 2)
        XCTAssertNotNil(world.device.widgets)
    }

    func testADeviceThatRegistersAgainTellsItAgain() async throws {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets(widgets: true)))
        let core = await world.launch()
        let desk = desk(core, storage, phone)
        await desk.sync()
        core.deviceIsUnknown()
        await core.waitUntilIdle()
        await desk.registrationLost()
        XCTAssertEqual(told(world), 2)
    }

    func testAServerThatNeverKnowsTheDeviceIsNotAskedWithoutAPause() async throws {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets(widgets: true)))
        let core = await world.launch()
        let desk = desk(core, storage, phone)
        core.onRegistrationLost { Task { await desk.registrationLost() } }
        for _ in 0..<50 { world.server.answer(line, with: 404, code: "unknown_device") }
        await desk.sync()
        try await Task.sleep(nanoseconds: 200_000_000)
        await core.waitUntilIdle()
        XCTAssertLessThan(told(world), 4)
    }

    func testErasingForgetsIt() async throws {
        let (world, storage, phone) = (world(), FakeStorage(), Phone(PlacedWidgets(widgets: true)))
        let core = await world.launch()
        let desk = desk(core, storage, phone)
        await desk.sync()
        try await core.erase()
        await desk.forget()
        XCTAssertNil(storage.load())
        // An erased phone says nothing.
        await desk.sync()
        XCTAssertEqual(told(world), 1)
        XCTAssertNil(storage.load())
    }
}
