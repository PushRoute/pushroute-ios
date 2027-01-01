import XCTest
@testable import Pushroute

/// An app that had 0.6.0 and takes this version: what it kept on the phone. The texts were written by 0.6.0 itself.
final class From060Tests: XCTestCase {
    private let installation = #"{"appKey":"pk_demo","secret":"RfV3zppsrb726SPrs7SjzVqMy48yGNl7KBcWVvWGfUY","appId":"demo","deviceId":"155D68F0-D835-42B4-A034-C23A0E9D7639","baseURL":"https:\/\/push.example.test"}"#
    private let notes = #"""
    {"groups":["offers","news"],"installationMark":"9cb4502e25426699","rekeyedAt":0,"user":"user-1","removedAt":{"tag:level":1800000000,"group:offers":1800000000},"tags":{"vip":true,"plan":"pro","level":7},"appId":"demo","optedIn":true,"nextId":12,"erased":false,"registration":0,
    "lastReport":{"language":"en-US","allowed":false,"timezone":"America\/Sao_Paulo","platform":"ios","appVersion":"1.2.3","sandbox":true},"reportedAt":1800000000,"lastOpened":{"message":"m1","at":1800000000},"queue":[
    {"id":5,"change":{"opened":{"_0":"m1"}},"at":1800000000,"uptime":1000,"boot":"boot-1"},
    {"id":6,"change":{"outcome":{"_0":{"name":"purchase","message":"m1","id":"order-1","value":9.99}}},"at":1800000000,"uptime":1000,"boot":"boot-1"},
    {"id":7,"change":{"track":{"_0":{"name":"cart_updated","id":"AA3BE924-9665-4A42-9916-49374B010A14","properties":{"items":2,"plan":"pro\/año","total":9.5,"gift":true}}}},"at":1800000000,"uptime":1000,"boot":"boot-1"},
    {"id":8,"change":{"track":{"_0":{"name":"signup","id":"D6921E49-5CB0-4329-A4C5-ADE429B46351"}}},"at":1800000000,"uptime":1000,"boot":"boot-1"},
    {"id":9,"change":{"tags":{"remove":["level"],"set":{"plan":"max"}}}},
    {"id":10,"change":{"join":{"_0":"vip"}}},
    {"id":11,"change":{"leave":{"_0":"offers"}}}]}
    """#

    /// The phone, a minute after 0.6.0 wrote it.
    private func updated() throws -> World {
        let world = World()
        world.secrets.item = try JSONDecoder().decode(Installation.self, from: Data(installation.utf8))
        world.storage.save(Data(notes.utf8))
        world.clock.advance(60)
        return world
    }

    func testItIsTheSameDeviceWithTheSamePersonAndWhatWasChosen() async throws {
        let world = try updated()
        world.server.offline = true
        let core = await world.launch()
        XCTAssertEqual(world.deviceId, "155D68F0-D835-42B4-A034-C23A0E9D7639")
        XCTAssertEqual(core.state.userId, "user-1")
        XCTAssertEqual(core.state.tags, ["plan": "max", "vip": true])
        XCTAssertEqual(core.state.groups, ["news", "vip"])
        XCTAssertTrue(core.state.isRegistered)
        XCTAssertTrue(core.state.hasPendingChanges)
    }

    func testWhatWaitedGoesUpInItsOrderWithItsIdsAndHowLongAgoItWas() async throws {
        let world = try updated()
        let server = world.server
        server.adopt(try XCTUnwrap(world.secrets.item), user: "user-1")
        let core = await world.launch()
        let sent = server.calls.filter { !["PUT /device", "GET /in-app"].contains($0.line) }
        XCTAssertEqual(sent.map(\.line), [
            "POST /messages/m1/opened", "POST /device/outcomes", "POST /device/events", "POST /device/events",
            "PATCH /device/tags", "PUT /device/groups/vip", "DELETE /device/groups/offers",
        ])
        XCTAssertEqual(sent.map { $0.headers["X-Ago"] }, ["60", "60", "60", "60", nil, nil, nil])
        XCTAssertEqual(sent[1].json["id"] as? String, "order-1")
        XCTAssertEqual(sent[2].json as NSDictionary, [
            "name": "cart_updated", "id": "AA3BE924-9665-4A42-9916-49374B010A14",
            "properties": ["items": 2, "gift": true, "plan": "pro/año", "total": 9.5] as NSDictionary,
        ])
        XCTAssertEqual(sent[3].json["id"] as? String, "D6921E49-5CB0-4329-A4C5-ADE429B46351")
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(server.devices.count, 1)
    }
}
