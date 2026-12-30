import Foundation
import XCTest

@testable import Pushroute

/// What Objective-C and the bridges of other languages read: dictionaries that JSON takes, stable errors and logs.
final class BridgeTests: XCTestCase {
    private func assertJSON(_ object: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(JSONSerialization.isValidJSONObject(object), "not JSON: \(object)", file: file, line: line)
    }

    func testTagValuesFromWhatABridgeGives() {
        XCTAssertEqual(PushTagValue(any: "pro"), .string("pro"))
        XCTAssertEqual(PushTagValue(any: 3), .number(3))
        XCTAssertEqual(PushTagValue(any: 4.5), .number(4.5))
        XCTAssertEqual(PushTagValue(any: NSNumber(value: 7)), .number(7))
        // A boolean of JSON or Objective-C is an NSNumber: it stays a boolean, and 1 stays a number.
        XCTAssertEqual(PushTagValue(any: kCFBooleanTrue as Any), .bool(true))
        XCTAssertEqual(PushTagValue(any: true), .bool(true))
        let json = try? JSONSerialization.jsonObject(with: Data(#"{"a":false,"b":1}"#.utf8)) as? [String: Any]
        XCTAssertEqual(json.flatMap { PushTagValue(any: $0["a"]!) }, .bool(false))
        XCTAssertEqual(json.flatMap { PushTagValue(any: $0["b"]!) }, .number(1))
        XCTAssertEqual(PushTagValue(any: ["a", "b"]), .list(["a", "b"]))
        XCTAssertEqual(PushTagValue(any: ["a", "b"] as NSArray), .list(["a", "b"]))
        XCTAssertEqual(PushTagValue(any: Date(timeIntervalSince1970: 100.4)), .number(100))
        XCTAssertNil(PushTagValue(any: ["a", 1] as [Any]))
        XCTAssertNil(PushTagValue(any: ["k": "v"]))
        XCTAssertNil(PushTagValue(any: NSNull()))

        for value: PushTagValue in ["x", 2.5, true, ["a"]] {
            XCTAssertEqual(PushTagValue(any: value.anyValue), value)
        }
    }

    func testTagsFromADictionaryKeepWhatIsATagAndSayWhatIsNot() async {
        let world = World()
        let core = await world.launch()
        core.changeTags(dictionary: ["plan": "pro", "level": 3, "beta": true, "topics": ["a"], "bad": ["k": "v"]])
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.tags, ["plan": "pro", "level": 3, "beta": true, "topics": ["a"]])
        XCTAssertTrue(world.logs.lines.contains { $0.0 == .warning && $0.1.contains("tag ignored") })
    }

    func testTheStateAsADictionary() async throws {
        let world = World()
        let core = await world.launch()
        core.changeTags(set: ["plan": "pro", "n": 2])
        core.setGroup("b", joined: true)
        core.setGroup("a", joined: true)
        await core.waitUntilIdle()
        let fields = core.state.dictionary
        assertJSON(fields)
        XCTAssertEqual(fields["deviceId"] as? String, world.deviceId)
        XCTAssertNil(fields["userId"], "nil is left out")
        XCTAssertEqual(fields["loginStatus"] as? String, "loggedOut")
        XCTAssertEqual(fields["groups"] as? [String], ["a", "b"])
        XCTAssertEqual(fields["tags"] as? NSDictionary, ["plan": "pro", "n": 2.0] as NSDictionary)
        XCTAssertEqual(fields["permission"] as? String, "notAsked")
        XCTAssertEqual(fields["isOptedIn"] as? Bool, true)
        XCTAssertEqual(fields["isRegistered"] as? Bool, true)
        XCTAssertEqual(fields["hasPendingChanges"] as? Bool, false)
        XCTAssertEqual(fields["isSubscribed"] as? Bool, false)
        XCTAssertEqual(Set(fields.keys), [
            "deviceId", "loginStatus", "tags", "groups", "language", "permission", "isOptedIn", "isRegistered", "isTokenRegistered",
            "hasPendingChanges", "isSubscribed",
        ])
    }

    func testAMessageATapAndAForegroundEventAsDictionaries() throws {
        let userInfo: [AnyHashable: Any] = ["push": [
            "id": "m1", "receipt": true, "url": "https://example.com/a", "data": ["k": "v"], "image": "https://example.com/i.jpg",
            "buttons": [["id": "see", "text": "See", "url": "myapp://x", "icon": "eye"], ["id": "answer", "text": "Answer", "reply": true]],
            "group": "g",
        ] as [String: Any]]
        let message = try XCTUnwrap(PushMessage(userInfo: userInfo))
        assertJSON(message.dictionary)
        XCTAssertEqual(message.dictionary["url"] as? String, "https://example.com/a")
        XCTAssertNil(message.dictionary["video"])
        let buttons = try XCTUnwrap(message.dictionary["buttons"] as? [[String: Any]])
        XCTAssertEqual(buttons.map { $0["id"] as? String }, ["see", "answer"])
        XCTAssertEqual(buttons[0]["icon"] as? String, "eye")
        XCTAssertEqual(buttons[1]["isReply"] as? Bool, true)

        let click = PushClickEvent(message: message, buttonId: "answer", replyText: "hi")
        assertJSON(click.dictionary)
        XCTAssertEqual(click.dictionary["messageId"] as? String, "m1")
        XCTAssertEqual(click.dictionary["buttonId"] as? String, "answer")
        XCTAssertEqual(click.dictionary["replyText"] as? String, "hi")
        XCTAssertNil(click.dictionary["url"], "a button without its own address leads nowhere")
        XCTAssertEqual((click.dictionary["button"] as? [String: Any])?["text"] as? String, "Answer")
        XCTAssertEqual(PushClickEvent(message: message, buttonId: nil).dictionary["url"] as? String, "https://example.com/a")

        let foreground = PushForegroundEvent(message: message)
        assertJSON(foreground.dictionary)
        XCTAssertEqual(foreground.dictionary["data"] as? [String: String], ["k": "v"])
    }

    func testEveryRefusalAsADictionary() {
        let changes: [(PushRefusal.Change, [String: Any])] = [
            (.tags(set: ["a": 1], removed: ["b"]), ["type": "tags", "set": ["a": 1.0], "removed": ["b"]]),
            (.joinGroup("g"), ["type": "joinGroup", "group": "g"]),
            (.leaveGroup("g"), ["type": "leaveGroup", "group": "g"]),
            (.login(userId: "u"), ["type": "login", "userId": "u"]),
            (.logout, ["type": "logout"]),
            (.opened(messageId: "m"), ["type": "opened", "messageId": "m"]),
            (.received(messageId: "m"), ["type": "received", "messageId": "m"]),
            (.registration, ["type": "registration"]),
        ]
        for (change, expected) in changes {
            let refusal = PushRefusal(change: change, status: 400, code: "invalid", message: nil)
            assertJSON(refusal.dictionary)
            XCTAssertEqual(refusal.dictionary["change"] as? NSDictionary, expected as NSDictionary)
            XCTAssertEqual(refusal.dictionary["status"] as? Int, 400)
            XCTAssertEqual(refusal.dictionary["code"] as? String, "invalid")
            XCTAssertNil(refusal.dictionary["message"])
        }
    }

    func testAMessageInsideTheAppAsADictionary() {
        let message = PushInAppMessage(
            id: "c1", form: .card, title: "Hi", body: "There",
            buttons: [PushInAppButton(id: "ok", text: "OK", action: .link, url: URL(string: "myapp://offer"))], event: nil, isTest: false)
        assertJSON(message.dictionary)
        XCTAssertEqual(message.dictionary["form"] as? String, "card")
        XCTAssertNil(message.dictionary["event"])
        XCTAssertEqual((message.dictionary["buttons"] as? [[String: Any]])?.first?["action"] as? String, "link")
        XCTAssertEqual((message.dictionary["buttons"] as? [[String: Any]])?.first?["url"] as? String, "myapp://offer")
    }

    func testErrorsSayWhatHappenedAndKeepTheirCodes() {
        let all: [PushError] = [.notInitialized, .offline, .refused(status: 429), .keychainUnavailable]
        XCTAssertEqual(all.map { ($0 as NSError).code }, [1, 2, 3, 4])
        for error in all {
            XCTAssertEqual((error as NSError).domain, "Pushroute.PushError")
            XCTAssertFalse(error.localizedDescription.contains("operation couldn"), error.localizedDescription)
        }
        XCTAssertTrue(PushError.refused(status: 429).localizedDescription.contains("429"))
        XCTAssertEqual((PushError.refused(status: 429) as NSError).userInfo["status"] as? Int, 429)
    }

    func testTheAppMayHaveTheLinesOfTheLog() {
        let system = LogLines(), mine = LogLines()
        let logger = PushLogger { system.add($0, $1) }
        logger.setHandler { mine.add($0, $1) }
        logger.log(.warning, "one")
        logger.log(.debug, "below the level")
        logger.level = .debug
        logger.log(.debug, "two")
        logger.setHandler(nil)
        logger.log(.error, "three")
        logger.drain()
        XCTAssertEqual(mine.lines.map(\.1), ["one", "two"])
        XCTAssertEqual(mine.lines.map(\.0), [.warning, .debug])
        XCTAssertEqual(system.lines.map(\.1), ["one", "two", "three"], "the system's log still has them")
    }

    func testWhatTheHandlerOfTheLogHoldsMayCallTheSDKAsItGoes() async {
        final class Console: @unchecked Sendable {
            let core: PushCore
            init(_ core: PushCore) { self.core = core }
            // It writes a line, as most calls do.
            deinit { core.changeTags(set: ["": "not a key"]) }
        }
        let core = World().process()
        core.environment.logger.setHandler { [console = Console(core)] _, _ in _ = console }
        let done = expectation(description: "the handler went")
        DispatchQueue.global().async {
            core.environment.logger.setHandler(nil)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
    }

    func testAHandlerOfTheLogMayCallTheSDK() async {
        let core = World().process()
        core.environment.logger.setHandler { _, _ in _ = core.state }
        let done = expectation(description: "every call returned")
        DispatchQueue.global().async {
            // One more than what is kept: the oldest is dropped, and the log says so.
            for number in 0...500 { core.trackOutcome("sale", value: nil, id: "\(number)") }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 30)
    }

    func testAnAppThatAnswersNoNotificationsIsToldOnce() async {
        let world = World()
        world.system.hasDelegate = false
        let core = await world.launch()
        await core.refresh()
        let told = world.logs.lines.filter { $0.0 == .error && $0.1.contains("UNUserNotificationCenter") }
        XCTAssertEqual(told.count, 1)

        let fine = World()
        _ = await fine.launch()
        XCTAssertFalse(fine.logs.lines.contains { $0.1.contains("UNUserNotificationCenter") })

        // Launched in the background, the app may not have set it yet: it is looked at once somebody is there.
        let early = World()
        early.system.hasDelegate = false
        early.system.open = false
        let quiet = await early.launch()
        XCTAssertFalse(early.logs.lines.contains { $0.1.contains("UNUserNotificationCenter") })
        early.system.open = true
        await quiet.refresh()
        XCTAssertTrue(early.logs.lines.contains { $0.1.contains("UNUserNotificationCenter") })
    }

    func testOnceIsOnceFromEveryThread() async {
        let once = Once()
        let firsts = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<50 { group.addTask { once.isFirst() } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(firsts, 1)
    }

    #if canImport(ObjectiveC)
    func testTheOptionsOfObjectiveC() {
        XCTAssertEqual(PushObjC.Options([:]), PushObjC.Options(keychainAccessGroup: nil, tokenRequest: .always, opensLinks: false))
        XCTAssertEqual(
            PushObjC.Options(["keychainAccessGroup": "T.group", "tokenRequest": "onceAllowed", "opensLinks": true]),
            PushObjC.Options(keychainAccessGroup: "T.group", tokenRequest: .onceAllowed, opensLinks: true))
        // A value of another type is ignored.
        XCTAssertEqual(
            PushObjC.Options(["keychainAccessGroup": 7, "tokenRequest": "sometimes", "opensLinks": "yes"]),
            PushObjC.Options(keychainAccessGroup: nil, tokenRequest: .always, opensLinks: false))
    }
    #endif
}
