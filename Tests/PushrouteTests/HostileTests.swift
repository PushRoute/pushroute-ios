import Foundation
import UserNotifications
import XCTest

@testable import Pushroute

/// Whatever a notification carries, the app goes on, nothing odd is opened or counted, and nothing is written in the log.
final class HostileTests: XCTestCase {
    private static let long = String(repeating: "secret words ñ🎉", count: 30_000)
    /// One character, for a reader.
    private static let stacked = "a" + String(repeating: "\u{301}", count: 300_000)

    private static func deep(_ levels: Int) -> Any {
        var value: Any = ["secret words"]
        for _ in 0..<levels { value = ["x": value] }
        return value
    }

    private static let values: [Any] = [
        NSNull(), 0, -1, 1.5, Double.infinity, Double.nan, UInt64.max, true, false, "", " ", "\u{0}", "\u{202E}secret words", "../../etc", "%00", "{}",
        long, stacked, [Any](), [NSNull()], [[[]]], [String: Any](), ["a": NSNull()], deep(400), [String](repeating: "secret words", count: 10_000),
        Data([0xFF, 0xFE]), Date(), URL(string: "file:///etc/passwd")!, "javascript:secret", "https://", "https:///x", "http://secret words",
    ]

    func testEveryFieldWithEveryKindOfValue() async {
        let world = World()
        let core = await world.launch()
        let events = Box<PushClickEvent>()
        core.onClick { events.add($0) }
        core.onForeground { _ in }
        let fields = ["receipt", "url", "data", "image", "video", "audio", "buttons", "group", "channel", "largeIcon", "color", "unknown"]
        let parts = ["id", "text", "url", "reply", "placeholder", "destructive", "icon"]
        let start = Date()
        for value in Self.values {
            for field in fields {
                check(core, ["id": "m1", field: value])
            }
            for part in parts {
                check(core, ["id": "m1", "buttons": [(["id": "b", "text": "B"] as [String: Any]).merging([part: value]) { $1 }] as [Any]])
            }
            // The id itself, and the whole: not of this platform, unless it is a good id.
            XCTAssertNil(PushMessage(userInfo: ["push": ["id": value]]))
            XCTAssertNil(PushMessage(userInfo: ["push": value]))
            _ = core.willPresent(userInfo: ["aps": value, "push": value])
            _ = core.arrivedInBackground(userInfo: ["aps": value, "push": ["id": "m1", "receipt": value]])
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        await core.waitUntilIdle()
        for event in events.all { XCTAssertNotEqual(event.url?.scheme, "javascript") }
        // `true` is the only value that asks for a confirmation: it came once for the silent one.
        XCTAssertLessThanOrEqual(world.server.events.filter { $0.hasSuffix("received") }.count, 1)
        XCTAssertFalse(world.logs.lines.contains { $0.1.contains("secret words") || $0.1.contains("etc/passwd") })
        XCTAssertEqual(world.server.devices.count, 1)
    }

    private func check(_ core: PushCore, _ fields: [String: Any], line: UInt = #line) {
        guard let message = PushMessage(userInfo: ["push": fields]) else { return XCTFail("not read", line: line) }
        XCTAssertLessThanOrEqual(message.buttons.count, 3, line: line)
        XCTAssertTrue(message.media.allSatisfy { $0.url.scheme == "https" }, line: line)
        XCTAssertTrue(message.buttons.allSatisfy { $0.text.unicodeScalars.count <= 256 && ($0.placeholder ?? "").unicodeScalars.count <= 256 }, line: line)
        _ = message.notificationCategory(sendTitle: "Send")
        XCTAssertNotNil(core.willPresent(userInfo: ["push": fields]), line: line)
    }

    func testTextThatIsNotAMessage() {
        let nested = String(repeating: "[", count: 30_000) + String(repeating: "]", count: 30_000)
        let texts = [
            "", "null", "5", "\"id\"", "[]", "{", "{\"id\":\"m\"", "{\"id\":5}", "{\"id\":\"a/b\"}", "{\"id\":\"m\",\"x\":\(nested)}", "{\"id\":\"m\",\"x\":1e999999}",
            "{\"id\":\"m\",\"x\":\"\\ud800\"}", "{'id':'m'}", "\u{FEFF}{}", "{\"id\":\"m\",\"x\":\"" + String(repeating: "x", count: 70_000) + "\"}",
            String(repeating: "{\"a\":", count: 1_000_000),
        ]
        for text in texts { _ = PushMessage(userInfo: ["push": text]) }
        for text in texts.prefix(9) + texts.suffix(2) { XCTAssertNil(PushMessage(userInfo: ["push": text]), String(text.prefix(40))) }
    }

    func testEveryFieldByChance() {
        // The same numbers each time: a failure can be seen again.
        var state: UInt64 = 42
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        let whole = Array(#"{"id":"m1","receipt":true,"url":"https://e.com/a","data":{"k":"v"},"image":"https://e.com/a.jpg","buttons":[{"id":"a","text":"A","reply":true,"placeholder":"ñ"}],"group":"g"}"#.utf8)
        for _ in 0..<20_000 {
            var bytes = whole
            for _ in 0...next(4) {
                let at = next(bytes.count)
                switch next(4) {
                case 0: bytes[at] = UInt8(next(256))
                case 1: bytes.remove(at: at)
                case 2: bytes.insert(contentsOf: bytes[at..<min(at + next(30), bytes.count)], at: at)
                default: bytes.removeSubrange(at..<min(at + next(20) + 1, bytes.count))
                }
                if bytes.isEmpty { bytes = [123] }
            }
            guard let message = PushMessage(userInfo: ["push": String(decoding: bytes, as: UTF8.self)]) else { continue }
            XCTAssertTrue(PushLimits.isId(message.id))
            _ = message.notificationCategory(sendTitle: "Send")
        }
    }

    func testTheExtensionDeliversWhateverComes() {
        for value in Self.values {
            let content = UNMutableNotificationContent()
            content.title = "Hi"
            content.userInfo = ["push": ["id": "m1", "receipt": value is Bool ? 1 : value, "image": value, "buttons": value]]
            let message = PushMessage(userInfo: content.userInfo)
            XCTAssertEqual(message?.receipt, false, "only the JSON true asks for a confirmation")
        }
    }

    func testWhatTheServerAnswersDoesNotBreakItEither() async {
        for body in ["", "null", "[]", "{\"tags\":5}", "{\"tags\":{\"a\":{\"b\":1}},\"groups\":[1]}", "{\"groups\":\"x\",\"user\":7,\"token\":[]}"] {
            let world = World()
            world.server.answer("PUT /device", HTTPAnswer(body: Data(body.utf8), status: 200))
            let core = await world.launch()
            XCTAssertTrue(core.state.isRegistered)
            core.setGroup("g", joined: true)
            await core.waitUntilIdle()
            XCTAssertEqual(core.state.groups, ["g"])
        }
    }

    func testAPageThatIsNotThePlatformsIsNotTakenAsDone() async {
        for body in ["<html>", "{\"tags\":\(String(repeating: "[", count: 5000))"] {
            let world = World()
            world.server.answer("PUT /device", HTTPAnswer(body: Data(body.utf8), status: 200))
            let core = await world.launch()
            XCTAssertFalse(core.state.isRegistered, body)
            // The next time, the platform itself answers.
            await sync(core)
            XCTAssertTrue(core.state.isRegistered, body)
            XCTAssertEqual(world.server.lines.filter { $0 == "PUT /device" }.count, 2)
        }
    }

    func testATagAnsweredWithAPageIsSentAgain() async {
        let world = World()
        let core = await world.launch()
        world.server.answer("PATCH /device/tags", HTTPAnswer(body: Data("<html><body>Sign in</body></html>".utf8), status: 200))
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        XCTAssertTrue(core.state.hasPendingChanges)
        XCTAssertNil(world.device.tags["plan"])
        await sync(core)
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(world.server.lines.filter { $0 == "PATCH /device/tags" }.count, 2)
    }

    func testNotesThatAreNotNotes() async {
        for text in ["", "null", "[]", "{\"queue\":5}", "{\"tags\":[],\"groups\":7}", "{\"waitUntil\":\"x\",\"removedAt\":[1],\"timezoneRefusedAt\":{}}", "\u{0}"] {
            let world = World()
            world.storage.save(Data(text.utf8))
            let core = await world.launch()
            XCTAssertTrue(core.state.isRegistered, text)
        }
    }
}
