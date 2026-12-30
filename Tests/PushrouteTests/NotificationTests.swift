import Foundation
import XCTest

@testable import Pushroute

final class PayloadTests: XCTestCase {
    private let full: [String: Any] = [
        "id": "msg_1-A", "receipt": true, "url": "https://example.com/page", "data": ["k": "v", "n": "2"],
        "image": "https://example.com/a.jpg",
        "buttons": [["id": "open", "text": "Open", "url": "https://example.com/x"], ["id": "later", "text": "Later"]],
        "group": "offers", "channel": "offers-channel", "aKeyFromTheFuture": ["x": 1],
    ]

    func testEveryKey() throws {
        let message = try XCTUnwrap(PushMessage(userInfo: ["aps": ["alert": ["title": "Hi"]], "push": full]))
        XCTAssertEqual(message.id, "msg_1-A")
        XCTAssertTrue(message.receipt)
        XCTAssertEqual(message.url, URL(string: "https://example.com/page"))
        XCTAssertEqual(message.data, ["k": "v", "n": "2"])
        XCTAssertEqual(message.image, URL(string: "https://example.com/a.jpg"))
        XCTAssertEqual(message.buttons, [
            PushButton(id: "open", text: "Open", url: URL(string: "https://example.com/x")),
            PushButton(id: "later", text: "Later", url: nil),
        ])
        XCTAssertEqual(message.group, "offers")
        XCTAssertEqual(message.channel, "offers-channel")
    }

    func testTheSmallestOne() throws {
        let message = try XCTUnwrap(PushMessage(userInfo: ["push": ["id": "m"]]))
        XCTAssertFalse(message.receipt)
        XCTAssertNil(message.url)
        XCTAssertEqual(message.data, [:])
        XCTAssertNil(message.image)
        XCTAssertEqual(message.buttons, [])
        XCTAssertNil(message.group)
        XCTAssertNil(message.buttonCategory(sendTitle: "Send"))
    }

    func testAsItComesFromTheSystem() throws {
        // The system hands the payload over as Foundation objects made from JSON.
        let json = #"{"aps":{"alert":{"title":"Hi"},"mutable-content":1},"push":{"id":"m1","receipt":true,"data":{"k":"v"}}}"#
        let userInfo = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [AnyHashable: Any])
        let message = try XCTUnwrap(PushMessage(userInfo: userInfo))
        XCTAssertTrue(message.receipt)
        XCTAssertEqual(message.data, ["k": "v"])
    }

    func testTheObjectAsJSONText() throws {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: full), as: UTF8.self)
        let message = try XCTUnwrap(PushMessage(userInfo: ["push": text]))
        XCTAssertEqual(message.id, "msg_1-A")
        XCTAssertEqual(message.buttons.count, 2)
        XCTAssertTrue(message.receipt)
    }

    func testNotOfThisPlatform() {
        let others: [[AnyHashable: Any]] = [
            [:], ["aps": ["alert": "x"]], ["push": NSNull()], ["push": 7], ["push": ["a", "b"]], ["push": "not json"],
            ["push": "[1,2]"], ["push": [:] as [String: Any]], ["push": ["id": 7]], ["push": ["id": ""]],
            ["push": ["id": "a/b"]], ["push": ["id": "../device"]], ["push": ["id": String(repeating: "x", count: 65)]],
            ["push": ["id": "ñ"]], [7: "x"],
        ]
        for userInfo in others { XCTAssertNil(PushMessage(userInfo: userInfo), "\(userInfo)") }
    }

    func testValuesOfTheWrongKindCountAsMissing() throws {
        let odd: [String: Any] = [
            "id": "m", "receipt": "true", "url": 7, "data": ["k": "v", "n": 2, "o": ["x": 1], "z": NSNull()],
            "image": ["a"], "buttons": "none", "group": 3, "channel": NSNull(),
        ]
        let message = try XCTUnwrap(PushMessage(userInfo: ["push": odd]))
        XCTAssertFalse(message.receipt)
        XCTAssertNil(message.url)
        XCTAssertEqual(message.data, ["k": "v"])
        XCTAssertNil(message.image)
        XCTAssertEqual(message.buttons, [])
        XCTAssertNil(message.group)
        XCTAssertNil(message.channel)

        XCTAssertEqual(PushMessage(userInfo: ["push": ["id": "m", "data": "text"]])?.data, [:])
        XCTAssertNil(PushMessage(userInfo: ["push": ["id": "m", "url": "no scheme"]])?.url)
        XCTAssertNil(PushMessage(userInfo: ["push": ["id": "m", "url": ""]])?.url)
        XCTAssertEqual(PushMessage(userInfo: ["push": ["id": "m", "url": "myapp://orders/7"]])?.url?.scheme, "myapp")
        // An image is fetched by the extension: only over https.
        XCTAssertNil(PushMessage(userInfo: ["push": ["id": "m", "image": "http://example.com/a.jpg"]])?.image)
        XCTAssertNil(PushMessage(userInfo: ["push": ["id": "m", "image": "file:///etc/hosts"]])?.image)
    }

    func testOnlyTheJSONTrueAsksForAReceipt() {
        for value in [1, 0, "true", "1", 1.0, NSNull(), ["true"], false] as [Any] {
            XCTAssertEqual(PushMessage(userInfo: ["push": ["id": "m", "receipt": value]])?.receipt, false, "\(value)")
        }
        XCTAssertEqual(PushMessage(userInfo: ["push": ["id": "m", "receipt": true]])?.receipt, true)
        XCTAssertEqual(PushMessage(userInfo: ["push": ["id": "m", "receipt": NSNumber(value: true)]])?.receipt, true)
    }

    func testBadButtonsAreLeftOutAndThreeAreKept() throws {
        let buttons: [Any] = [
            "text", ["id": "a b", "text": "Bad id"], ["id": "ok", "text": ""], ["id": "ok"], ["text": "No id"],
            ["id": "one", "text": "One", "url": 9], ["id": "one", "text": "Again"], ["id": "two", "text": "Two"],
            ["id": "three", "text": "Three", "url": "myapp://x"], ["id": "four", "text": "Four"],
        ]
        let message = try XCTUnwrap(PushMessage(userInfo: ["push": ["id": "m", "buttons": buttons]]))
        XCTAssertEqual(message.buttons.map(\.id), ["one", "two", "three"])
        XCTAssertNil(message.buttons[0].url)
        XCTAssertEqual(message.buttons[2].url, URL(string: "myapp://x"))
    }

    func testTheSameButtonsGiveTheSameCategory() throws {
        func category(_ buttons: [[String: String]]) -> String? {
            PushMessage(userInfo: ["push": ["id": UUID().uuidString, "buttons": buttons]])?.buttonCategory(sendTitle: "Send")
        }
        let one = try XCTUnwrap(category([["id": "open", "text": "Open"]]))
        XCTAssertTrue(one.hasPrefix("push.buttons."))
        XCTAssertNotEqual(one, category([["id": "open", "text": "Open", "url": "https://example.com"]]), "that one opens the app")
        XCTAssertEqual(
            category([["id": "open", "text": "Open", "url": "https://example.com/1"]]),
            category([["id": "open", "text": "Open", "url": "myapp://2"]]), "where it leads changes nothing of how it shows")
        XCTAssertNotEqual(one, category([["id": "open", "text": "Abrir"]]))
        XCTAssertNotEqual(one, category([["id": "open", "text": "Open"], ["id": "no", "text": "No"]]))
    }
}

final class HandlerTests: XCTestCase {
    private let userInfo: [AnyHashable: Any] = [
        "aps": ["alert": ["title": "Hi"]],
        "push": [
            "id": "m1", "url": "https://example.com/page", "data": ["k": "v"],
            "buttons": [["id": "open", "text": "Open", "url": "https://example.com/x"], ["id": "later", "text": "Later"]],
        ] as [String: Any],
    ]

    func testATapReportsTheOpeningAndReachesTheHandler() async {
        let world = World()
        let core = await world.launch()
        let clicks = Box<PushClickEvent>()
        core.onClick { clicks.add($0) }

        XCTAssertTrue(core.clicked(userInfo: userInfo, button: nil))
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.events, ["m1 opened"])
        XCTAssertEqual(clicks.all.count, 1)
        XCTAssertEqual(clicks.all[0].messageId, "m1")
        XCTAssertNil(clicks.all[0].buttonId)
        XCTAssertEqual(clicks.all[0].url, URL(string: "https://example.com/page"))
        XCTAssertEqual(clicks.all[0].data, ["k": "v"])
    }

    func testAButtonGivesItsIdAndItsOwnAddress() async {
        let world = World()
        let core = await world.launch()
        let clicks = Box<PushClickEvent>()
        core.onClick { clicks.add($0) }
        core.clicked(userInfo: userInfo, button: "open")
        core.clicked(userInfo: userInfo, button: "later")
        await core.waitUntilIdle()
        XCTAssertEqual(clicks.all.map(\.buttonId), ["open", "later"])
        XCTAssertEqual(clicks.all[0].url, URL(string: "https://example.com/x"))
        XCTAssertNil(clicks.all[1].url, "a button without one leads nowhere: it does not open the app")
        XCTAssertEqual(clicks.all[1].message.url, URL(string: "https://example.com/page"))
        XCTAssertEqual(clicks.all.map { $0.button?.text }, ["Open", "Later"])
        XCTAssertEqual(world.server.events, ["m1 opened", "m1 opened"])
    }

    func testTheTapThatLaunchedTheAppWaitsForTheHandler() async {
        let world = World()
        let core = world.process()
        // The system reports the tap before the app has set anything up.
        core.clicked(userInfo: userInfo, button: "open")
        let clicks = Box<PushClickEvent>()
        let observation = core.onClick { clicks.add($0) }
        XCTAssertEqual(clicks.all.map(\.buttonId), ["open"])
        let second = Box<PushClickEvent>()
        core.onClick { second.add($0) }
        XCTAssertTrue(second.all.isEmpty, "it is delivered once")

        await world.start(core)
        XCTAssertEqual(world.server.events, ["m1 opened"], "the opening is counted once the SDK is set up")

        observation.cancel()
        core.clicked(userInfo: userInfo, button: nil)
        XCTAssertEqual(clicks.all.count, 1)
        XCTAssertEqual(second.all.count, 1)
    }

    func testAnOpeningMadeOfflineIsCountedLater() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.clicked(userInfo: userInfo, button: nil)
        await core.waitUntilIdle()
        XCTAssertTrue(world.server.events.isEmpty)
        world.server.offline = false
        let next = await world.launch()
        await sync(next)
        XCTAssertEqual(world.server.events, ["m1 opened"])
    }

    func testANotificationOfSomeoneElseIsLeftAlone() async {
        let world = World()
        let core = await world.launch()
        let clicks = Box<PushClickEvent>()
        core.onClick { clicks.add($0) }
        core.onForeground { $0.suppress() }
        XCTAssertFalse(core.clicked(userInfo: ["aps": ["alert": "x"], "other": ["id": "1"]], button: nil))
        XCTAssertNil(core.willPresent(userInfo: ["aps": ["alert": "x"]]))
        XCTAssertFalse(core.arrivedInBackground(userInfo: ["push": "garbage"]))
        await core.waitUntilIdle()
        XCTAssertTrue(clicks.all.isEmpty)
        XCTAssertTrue(world.server.events.isEmpty)
    }

    func testInTheForegroundItShowsUnlessTheHandlerSuppressesIt() async {
        let world = World()
        let core = await world.launch()
        XCTAssertEqual(core.willPresent(userInfo: userInfo), true, "with no handler it shows")

        let seen = Box<String>()
        let quiet = core.onForeground { event in
            seen.add(event.messageId)
            if event.data["k"] == "v" { event.suppress() }
        }
        XCTAssertEqual(core.willPresent(userInfo: userInfo), false)
        XCTAssertEqual(core.willPresent(userInfo: ["push": ["id": "m2"]]), true)
        XCTAssertEqual(seen.all, ["m1", "m2"])

        quiet.cancel()
        core.onForeground { event in
            event.suppress()
            event.display()
        }
        XCTAssertEqual(core.willPresent(userInfo: userInfo), true)
        XCTAssertTrue(world.server.events.isEmpty, "showing is not an opening")
    }

    func testASilentOneConfirmsItsArrivalFromTheApp() async {
        let world = World()
        let core = await world.launch()
        // No alert: it never passes through the service extension.
        XCTAssertTrue(core.arrivedInBackground(userInfo: ["aps": ["content-available": 1], "push": ["id": "s1", "receipt": true]]))
        core.arrivedInBackground(userInfo: ["aps": ["content-available": 1], "push": ["id": "s2", "receipt": false]])
        core.arrivedInBackground(userInfo: ["aps": ["alert": ["title": "x"]], "push": ["id": "s3", "receipt": true]])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.events, ["s1 received"])
    }

    func testASilentOneIsConfirmedBeforeTheAppIsSuspended() async throws {
        let world = World()
        let core = world.process()
        // The system launched the app for it: the SDK does not know the permission yet.
        core.arrivedInBackground(userInfo: ["aps": ["content-available": 1], "push": ["id": "s1", "receipt": true]])
        XCTAssertEqual(world.system.awake.count, 1, "the app asks not to be suspended while the arrival goes up")
        let hold = try XCTUnwrap(world.system.awake.first)
        let held = Task { await hold() }
        await world.start(core)
        await held.value
        XCTAssertEqual(world.server.events, ["s1 received"])

        // With nothing to say, it asks for no time.
        core.arrivedInBackground(userInfo: ["aps": ["content-available": 1], "push": ["id": "s2", "receipt": false]])
        core.arrivedInBackground(userInfo: ["aps": ["alert": ["title": "x"]], "push": ["id": "s3", "receipt": true]])
        XCTAssertEqual(world.system.awake.count, 1)
    }
}

final class ServiceExtensionTests: XCTestCase {
    private func worker(_ world: World) -> ServiceExtensionWorker {
        ServiceExtensionWorker(secrets: world.secrets, transport: world.server, download: { _, _ in nil })
    }

    private func message(_ fields: [String: Any]) -> PushMessage { PushMessage(userInfo: ["push": fields])! }

    func testItConfirmsTheArrivalOnlyWhenTheReceiptIsTrue() async throws {
        let world = World()
        _ = await world.launch()
        world.server.clearCalls()

        let asked = await worker(world).confirm(message(["id": "m1", "receipt": true]))
        XCTAssertTrue(asked)
        XCTAssertEqual(world.server.lines, ["POST /messages/m1/received"])
        // With the installation the app left in the keychain.
        let call = try XCTUnwrap(world.server.calls.first)
        XCTAssertEqual(call.headers["X-App-Key"], "pk_demo")
        XCTAssertEqual(call.headers["X-Device-Id"], world.deviceId)
        XCTAssertEqual(call.headers["X-Device-Secret"], world.secrets.item?.secret)
        XCTAssertEqual(call.body, "")

        for payload in [["id": "m2", "receipt": false], ["id": "m3"], ["id": "m4", "receipt": 1], ["id": "m5", "receipt": "true"]] as [[String: Any]] {
            let confirmed = await worker(world).confirm(message(payload))
            XCTAssertFalse(confirmed)
        }
        XCTAssertEqual(world.server.events, ["m1 received"])
    }

    func testWithoutAnInstallationOrAConnectionNothingIsConfirmed() async {
        let world = World()
        let asks = message(["id": "m1", "receipt": true])
        // The app was never opened, or the person erased their data.
        var confirmed = await worker(world).confirm(asks)
        XCTAssertFalse(confirmed)
        XCTAssertTrue(world.server.calls.isEmpty)

        _ = await world.launch()
        world.secrets.isLocked = true
        confirmed = await worker(world).confirm(asks)
        XCTAssertFalse(confirmed)

        world.secrets.isLocked = false
        world.server.offline = true
        confirmed = await worker(world).confirm(asks)
        XCTAssertFalse(confirmed)
    }

    func testAnExtensionThatFindsNothingOfTheAppSaysWhy() async {
        let world = World()
        let lines = LogLines()
        var worker = worker(world)
        worker.log = PushLogger { lines.add($0, $1) }
        // Another keychain group than the app's, or the app never opened.
        _ = await worker.confirm(message(["id": "m1", "receipt": true]))
        XCTAssertEqual(lines.lines.map(\.0), [.error])
        XCTAssertTrue(lines.lines.first?.1.contains("Keychain Sharing") == true)

        world.secrets.isLocked = true
        _ = await worker.confirm(message(["id": "m1", "receipt": true]))
        XCTAssertEqual(lines.lines.map(\.0), [.error, .warning])

        // Not asked to confirm: nothing to say.
        _ = await worker.confirm(message(["id": "m2"]))
        XCTAssertEqual(lines.lines.count, 2)
    }
}

final class SmallPartsTests: XCTestCase {
    func testTagValuesAsJSON() throws {
        let tags: [String: PushTagValue] = ["text": "pro", "whole": 3, "part": 2.5, "yes": true, "no": false, "list": ["a", "b"]]
        let data = try JSONEncoder().encode(tags)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        XCTAssertEqual(object, ["text": "pro", "whole": 3, "part": 2.5, "yes": true, "no": false, "list": ["a", "b"]])
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"yes\":true"))
        XCTAssertEqual(try JSONDecoder().decode([String: PushTagValue].self, from: data), tags)
        XCTAssertEqual(try JSONDecoder().decode([PushTagValue].self, from: Data("[1, true, \"1\", [\"1\"], 0]".utf8)),
                       [.number(1), .bool(true), .string("1"), .list(["1"]), .number(0)])
        XCTAssertThrowsError(try JSONDecoder().decode([PushTagValue].self, from: Data("[{\"a\":1}]".utf8)))
    }

    func testEveryKindOfTagThroughThePublicCalls() {
        // These must stay unambiguous for the compiler.
        let text = "pro", whole = 3, part = 2.5, flag = true, list = ["a"]
        _ = { Push.User.addTag("a", text); Push.User.addTag("b", whole); Push.User.addTag("c", part) }
        _ = { Push.User.addTag("d", flag); Push.User.addTag("e", list); Push.User.addTag("f", Date()) }
        _ = { Push.User.addTag("g", "x"); Push.User.addTag("h", 1); Push.User.addTag("i", 1.5); Push.User.addTag("j", true) }
        _ = { Push.User.addTags(["a": "x", "b": 1, "c": true, "d": ["x"], "e": .number(2)]) }
    }

    func testTheExpiryOfAProof() {
        let at = Date(timeIntervalSince1970: 1_800_000_600)
        XCTAssertEqual(proofExpiry(proof(expiring: at)), 1_800_000_600)
        for odd in ["", "a.b", "a.b.c", "a.!!!.c", "..", "a.bm90IGpzb24.c"] { XCTAssertNil(proofExpiry(odd), odd) }
    }

    func testWhichProfilesAreForTheSandbox() {
        let development = "junk<key>aps-environment</key>\n\t<string>development</string><key>other</key><string>x</string>"
        XCTAssertTrue(isDevelopmentProfile(development))
        XCTAssertFalse(isDevelopmentProfile(development.replacingOccurrences(of: "development", with: "production")))
        XCTAssertFalse(isDevelopmentProfile("<key>other</key><string>development</string>"))
        XCTAssertFalse(isDevelopmentProfile("<key>aps-environment</key>"))
        XCTAssertFalse(isDevelopmentProfile(""))
    }

    func testTheAddressOfACall() throws {
        let installation = Installation(deviceId: "d", secret: "s", appId: "demo", appKey: "k", baseURL: "https://push.example.test/root/")
        let server = PushServer(installation: installation, transport: FakeServer())
        let request = try XCTUnwrap(server.request("PUT", ["device", "groups", "a/b ?#%ñ"]))
        XCTAssertEqual(request.url?.absoluteString, "https://push.example.test/root/v1/apps/demo/device/groups/a%2Fb%20%3F%23%25%C3%B1")
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
    }

    func testNotesFromAnotherVersionAreRead() throws {
        let old = try JSONDecoder().decode(Persisted.self, from: Data(#"{"tags":{"a":1},"somethingElse":true}"#.utf8))
        XCTAssertEqual(old.tags, ["a": 1])
        XCTAssertTrue(old.optedIn)
        XCTAssertEqual(old.nextId, 1)
    }

    func testANewInstallationFitsTheContract() {
        let one = Installation.new(appId: "a", appKey: "k", baseURL: "u"), two = Installation.new(appId: "a", appKey: "k", baseURL: "u")
        XCTAssertNotEqual(one.deviceId, two.deviceId)
        XCTAssertNotEqual(one.secret, two.secret)
        XCTAssertTrue(PushLimits.isId(one.deviceId) && (16...64).contains(one.deviceId.count))
        XCTAssertTrue(PushLimits.isId(one.secret, max: 100) && one.secret.count >= 32)
        XCTAssertFalse(one.mark.contains(one.deviceId))
    }
}
