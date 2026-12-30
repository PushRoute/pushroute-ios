import Foundation
import XCTest

@testable import Pushroute

final class TimezoneTests: XCTestCase {
    private func zones(_ world: World) -> [String?] {
        world.server.calls.filter { $0.line == "PUT /device" }.map { $0.json["timezone"] as? String }
    }

    func testItGoesWithTheRegistrationAndAgainWhenItChanges() async {
        let world = World()
        let core = await world.launch()
        await core.refresh()
        await core.waitUntilIdle()
        XCTAssertEqual(zones(world), ["America/Sao_Paulo"], "the same one is not news")
        world.system.timezone = "Europe/Madrid"
        // What the system's notice does, as a return to the app.
        await core.refresh()
        await core.waitUntilIdle()
        XCTAssertEqual(zones(world), ["America/Sao_Paulo", "Europe/Madrid"])
        XCTAssertEqual(world.device.fields["timezone"] as? String, "Europe/Madrid")
        XCTAssertFalse(core.state.hasPendingChanges, "it is no change of its own")

        world.system.timezone = "Asia/Tokyo"
        _ = await world.launch()
        XCTAssertEqual(zones(world).last, "Asia/Tokyo")
    }

    func testAServerThatRefusesItStillGetsTheDeviceAndIsNotAskedForADay() async {
        for sendsCodes in [true, false] {
            let world = World()
            (world.server.knowsTimezones, world.server.sendsCodes) = (false, sendsCodes)
            let core = await world.launch()
            let seen = Refusals()
            core.onRefusal { seen.add($0) }
            XCTAssertEqual(zones(world), ["America/Sao_Paulo", nil])
            XCTAssertTrue(core.state.isRegistered)
            XCTAssertEqual(seen.all, [])

            // Not in this launch nor the next, whatever else changes.
            world.clock.advance(3600)
            core.setLanguage("fr")
            await core.waitUntilIdle()
            world.system.timezone = "Europe/Madrid"
            let next = await world.launch()
            XCTAssertEqual(zones(world), ["America/Sao_Paulo", nil, nil])
            let synced = await next.synced(timeout: 5)
            XCTAssertTrue(synced)

            // The server learns it: the next day it gets it.
            world.server.knowsTimezones = true
            world.clock.advance(86_400)
            await sync(next)
            XCTAssertEqual(zones(world), ["America/Sao_Paulo", nil, nil, "Europe/Madrid"])
        }
    }

    func testARefusalForAnotherReasonIsStillOne() async {
        let world = World()
        world.server.sendsCodes = true
        for _ in 0..<2 { world.server.answer("PUT /device", with: 400, code: "invalid") }
        let core = await world.launch()
        let seen = Refusals()
        core.onRefusal { seen.add($0) }
        XCTAssertEqual(seen.all.map(\.change), [.registration])
        XCTAssertEqual(zones(world), ["America/Sao_Paulo", nil])
        // It was not the zone: the next launch says it.
        _ = await world.launch()
        XCTAssertEqual(zones(world).last, "America/Sao_Paulo")
    }

    func testOneThePlatformWouldNotTakeIsNotSent() async {
        let world = World()
        world.system.timezone = "GMT+3"
        let core = await world.launch()
        XCTAssertEqual(zones(world), [nil])
        XCTAssertTrue(core.state.isRegistered)

        for name in ["America/Sao_Paulo", "America/Argentina/Buenos_Aires", "Etc/GMT+3", "America/Port-au-Prince", "UTC", "GMT", "EST5EDT", "NZ-CHAT"] {
            XCTAssertTrue(PushLimits.isTimezone(name), name)
        }
        for name in ["", "GMT+3", "GMT+0300", "GMT-03:00", "UTC+3", "-03", "/", "America/", "/x", "a b/c", "América/X", "UTC\n", "A/" + String(repeating: "x", count: 63)] {
            XCTAssertFalse(PushLimits.isTimezone(name), name)
        }
        for name in TimeZone.knownTimeZoneIdentifiers { XCTAssertTrue(PushLimits.isTimezone(name), name) }
        XCTAssertFalse(PushLimits.isTimezone(TimeZone(secondsFromGMT: 3 * 3600)!.identifier))
        XCTAssertTrue(PushLimits.isTimezone(ApplePushSystem().timezone))
    }

    func testTheNotesOf02AreReadAndTheZoneIsNews() async throws {
        let world = World()
        _ = await world.launch()
        var notes = try XCTUnwrap(JSONSerialization.jsonObject(with: world.storage.load()!) as? [String: Any])
        for key in ["timezoneRefusedAt", "waitUntil", "removedAt"] { notes[key] = nil }
        var report = try XCTUnwrap(notes["lastReport"] as? [String: Any])
        report["timezone"] = nil
        notes["lastReport"] = report
        world.storage.save(try JSONSerialization.data(withJSONObject: notes))
        world.server.clearCalls()
        _ = await world.launch()
        XCTAssertEqual(zones(world), ["America/Sao_Paulo"])
    }
}
