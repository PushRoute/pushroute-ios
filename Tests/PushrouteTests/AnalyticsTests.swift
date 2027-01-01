import Foundation
import UserNotifications
import XCTest

@testable import Pushroute

private func push(_ id: String, _ extra: [String: Any] = [:]) -> [AnyHashable: Any] { ["push": extra.merging(["id": id]) { $1 }] }
private let tap = UNNotificationDefaultActionIdentifier, swipe = UNNotificationDismissActionIdentifier

final class OutcomeTests: XCTestCase {
    private func outcomes(_ world: World) -> [NSDictionary] { world.server.bodies("POST /device/outcomes") }
    private func messages(_ world: World) -> [String?] { outcomes(world).map { $0["message"] as? String } }

    func testAnOutcomeCarriesWhatTheAppSaysAndTheMessageOpenedLast() async {
        let world = World()
        let core = await world.launch()
        core.trackOutcome("signup", value: nil, id: nil)
        core.clicked(userInfo: push("m1"), button: nil)
        core.clicked(userInfo: push("m2"), button: nil)
        core.trackOutcome("purchase", value: 12.5, id: "order-7")
        await core.waitUntilIdle()
        let sent = outcomes(world)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(Set(sent[0].allKeys as! [String]), ["name", "id"], "nothing was opened")
        XCTAssertEqual(sent[1], ["name": "purchase", "value": 12.5, "id": "order-7", "message": "m2"])
    }

    func testOfflineTheyWaitInOrderAndKeepTheirMessage() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.offline = true
        core.clicked(userInfo: push("m1"), button: "yes")
        core.trackOutcome("first", value: 1, id: "a")
        core.changeTags(set: ["plan": "pro"])
        core.clicked(userInfo: push("m2"), button: nil)
        core.trackOutcome("second", value: nil, id: "b")
        await core.waitUntilIdle()
        XCTAssertTrue(core.state.hasPendingChanges)

        // Two days later, in another launch.
        world.clock.advance(2 * 86_400)
        world.server.offline = false
        let next = await world.launch()
        XCTAssertEqual(world.server.lines.filter { $0 != "PUT /device" }, [
            "POST /messages/m1/opened", "POST /device/outcomes", "PATCH /device/tags", "POST /messages/m2/opened",
            "POST /device/outcomes",
        ])
        XCTAssertEqual(messages(world), ["m1", "m2"], "as it was when each happened")
        XCTAssertFalse(next.state.hasPendingChanges)
    }

    func testOneWhoseAnswerIsLostGoesAgainWithTheSameId() async {
        let world = World()
        let core = await world.launch()
        world.server.answer("POST /device/outcomes", with: 503)
        core.trackOutcome("purchase", value: 3, id: nil)
        await core.waitUntilIdle()
        await sync(core)
        let sent = outcomes(world)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0], sent[1])
        XCTAssertEqual((sent[0]["id"] as? String)?.count, 36)
        core.trackOutcome("purchase", value: 3, id: nil)
        await core.waitUntilIdle()
        XCTAssertNotEqual(outcomes(world)[2]["id"] as? String, sent[0]["id"] as? String, "another one is another one")
    }

    func testItIsCreditedForADay() async {
        let world = World()
        let first = await world.launch()
        first.clicked(userInfo: push("m1"), button: nil)
        await first.waitUntilIdle()
        world.clock.advance(86_399)
        let core = await world.launch()
        core.trackOutcome("a", value: nil, id: nil)
        world.clock.advance(1)
        core.trackOutcome("b", value: nil, id: nil)
        // A clock set back says nothing of when it was.
        world.clock.advance(-3 * 86_400)
        core.trackOutcome("c", value: nil, id: nil)
        await core.waitUntilIdle()
        XCTAssertEqual(messages(world), ["m1", nil, nil])
    }

    func testWhatEndsTheCredit() async throws {
        let world = World()
        let core = await world.launch()
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        func track() { core.trackOutcome("x", value: nil, id: nil) }

        core.clicked(userInfo: push("m1"), button: nil)
        core.logout() // nobody was logged in, as at every launch of some apps
        track()
        core.login(user: "one", proof: good) // who opened it is who signs up
        track()
        core.login(user: "two", proof: good)
        track()
        core.clicked(userInfo: push("m2"), button: nil)
        core.login(user: "two", proof: good)
        track()
        core.logout()
        track()
        await core.waitUntilIdle()
        XCTAssertEqual(messages(world), ["m1", "m1", nil, "m2", nil])

        core.clicked(userInfo: push("m3"), button: nil)
        await core.waitUntilIdle()
        try await core.erase()
        world.server.clearCalls()
        track()
        core.clicked(userInfo: push("m4"), button: nil)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.calls.count, 0, "erased: counting does not bring the device back")
        core.setGroup("offers", joined: true)
        track()
        await core.waitUntilIdle()
        XCTAssertEqual(messages(world), [nil])
    }

    func testWhatTheServerWouldRefuseIsNotQueued() async {
        let world = World()
        let core = await world.launch()
        for name in ["", "two words", "ñ", "a.b", String(repeating: "x", count: 65)] { core.trackOutcome(name, value: nil, id: nil) }
        for value in [Double.nan, .infinity, -1.1e9] { core.trackOutcome("x", value: value, id: nil) }
        for id in ["", String(repeating: "x", count: 65)] { core.trackOutcome("x", value: nil, id: id) }
        await core.waitUntilIdle()
        XCTAssertEqual(outcomes(world), [])
        XCTAssertEqual(world.logs.lines.filter { $0.0 == .warning }.count, 10)
    }

    func testARefusedOneIsDroppedAndTheRestGoesOn() async {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        let seen = Refusals()
        core.onRefusal { seen.add($0) }
        world.server.answer("POST /device/outcomes", with: 400, code: "invalid")
        core.trackOutcome("one-name-too-many", value: nil, id: nil)
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(core.state.groups, ["offers"])
        XCTAssertEqual(seen.all, [])
        XCTAssertTrue(world.logs.lines.contains { $0.0 == .warning && $0.1.contains("an outcome") && $0.1.contains("400 invalid") })
    }

    func testAServerFromBeforeTheOutcomesDoesNotStopTheRest() async {
        for sendsCodes in [true, false] {
            let world = World()
            (world.server.sendsCodes, world.server.knowsOutcomes) = (sendsCodes, false)
            let core = await world.launch()
            world.server.clearCalls()
            core.trackOutcome("purchase", value: nil, id: nil)
            core.setGroup("offers", joined: true)
            await core.waitUntilIdle()
            XCTAssertEqual(world.server.lines, ["POST /device/outcomes", "PUT /device/groups/offers"])
            XCTAssertFalse(core.state.hasPendingChanges)
        }
    }

    /// `X-Ago` on what waited: how many seconds ago, so that the platform counts it on the day it happened.
    private func ago(_ world: World) -> [String] {
        world.server.calls.filter { ["POST /messages/m1/opened", "POST /device/outcomes"].contains($0.line) }
            .map { "\($0.line) \($0.headers["X-Ago"] ?? "-")" }
    }

    func testWhatWaitedSaysHowLongAgoItHappened() async {
        let world = World()
        let core = await world.launch()
        // Sent at once: nothing to say.
        core.trackOutcome("now", value: nil, id: "o0")
        await core.waitUntilIdle()
        XCTAssertEqual(ago(world), ["POST /device/outcomes -"])
        world.server.clearCalls()

        world.server.offline = true
        core.clicked(userInfo: push("m1"), button: nil)
        core.trackOutcome("bought", value: 5, id: "o1")
        await core.waitUntilIdle()
        // A try three hours later that does not get through, and one an hour after it: worked out again at each try.
        world.clock.advance(3 * 3_600)
        await sync(core)
        world.clock.advance(3_600)
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(ago(world), ["POST /messages/m1/opened 14400", "POST /device/outcomes 14400"])
        XCTAssertEqual(outcomes(world).compactMap { $0["id"] as? String }, ["o1"], "the id as always: a repeat counts once")
    }

    func testWhatHappenedWithAMessageInsideTheAppSaysItToo() async throws {
        let world = World()
        let core = await world.launch()
        func said() -> [String] {
            world.server.calls.filter { $0.line == "POST /in-app/c1/events" }.map { "\($0.json["event"] ?? "") \($0.headers["X-Ago"] ?? "-")" }
        }
        func happens(_ event: InAppReport.Event) { core.report(.inApp(InAppReport(campaign: "c1", ticket: "t", event: event))) }
        happens(.shown)
        await core.waitUntilIdle()
        XCTAssertEqual(said(), ["shown -"])

        world.server.offline = true
        happens(.shown)
        await core.waitUntilIdle()
        world.clock.advance(600)
        happens(.pressed)
        await core.waitUntilIdle()
        world.clock.advance(60.9)
        happens(.closed)
        await core.waitUntilIdle()
        world.clock.advance(0.5)
        world.server.offline = false
        world.server.clearCalls()
        await sync(core)
        XCTAssertEqual(said(), ["shown 661", "pressed 61", "closed -"])

        // Over ninety days, and one kept by a version that did not note when.
        world.server.offline = true
        happens(.shown)
        await core.waitUntilIdle()
        world.clock.advance(7_776_001)
        world.server.offline = false
        world.server.clearCalls()
        await sync(core)
        XCTAssertEqual(said(), ["shown -"])
        let old = try JSONDecoder().decode(QueuedChange.self, from: JSONEncoder().encode(
            QueuedChange(id: 1, change: .inApp(InAppReport(campaign: "c1", ticket: "t", event: .shown)))))
        XCTAssertNil(core.ago(old))
    }

    func testTheTimeOfThePhoneIsNotTrusted() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.clicked(userInfo: push("m1"), button: nil)
        await core.waitUntilIdle()
        world.clock.advance(600)
        // Somebody puts the phone a day ahead: the clock that only goes forward does not move.
        world.clock.setTime(by: 86_400)
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(ago(world), ["POST /messages/m1/opened 600"])
    }

    func testAfterTheStartOfThePhoneItGoesByItsTimeAndNeverPastNinetyDays() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.clicked(userInfo: push("m1"), button: nil)
        core.trackOutcome("bought", value: nil, id: "o1")
        await core.waitUntilIdle()
        world.clock.advance(7_200)
        world.clock.restart()
        world.server.offline = false
        world.server.clearCalls()
        let next = await world.launch()
        XCTAssertEqual(ago(world), ["POST /messages/m1/opened 7200", "POST /device/outcomes 7200"])

        world.server.offline = true
        next.clicked(userInfo: push("m1"), button: nil)
        await next.waitUntilIdle()
        world.clock.advance(91 * 86_400)
        world.server.offline = false
        world.server.clearCalls()
        await sync(next)
        XCTAssertEqual(ago(world), ["POST /messages/m1/opened -"], "it cannot be right: the platform counts it now")

        // And the phone's time put back before it happened.
        world.server.offline = true
        next.clicked(userInfo: push("m1"), button: nil)
        await next.waitUntilIdle()
        world.clock.restart()
        world.clock.setTime(by: -3_600)
        world.server.offline = false
        world.server.clearCalls()
        await sync(next)
        XCTAssertEqual(ago(world), ["POST /messages/m1/opened -"])
    }

    func testTheyDoNotPileUpForEver() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        for index in 0..<510 { core.trackOutcome("x", value: Double(index), id: "\(index)") }
        await core.waitUntilIdle()
        world.server.offline = false
        await sync(core)
        // The oldest go, but for one that was on its way.
        let kept = outcomes(world).compactMap { $0["id"] as? String }
        XCTAssertTrue((500...501).contains(kept.count), "\(kept.count)")
        XCTAssertEqual(Array(kept.suffix(490)), (20..<510).map { "\($0)" })
    }
}

final class EventTests: XCTestCase {
    private func events(_ world: World) -> [NSDictionary] { world.server.bodies("POST /device/events") }

    func testAnEventCarriesItsPropertiesAndAnIdOfItsOwn() async {
        let world = World()
        let core = await world.launch()
        core.clicked(userInfo: push("m1"), button: nil)
        core.track("signup", properties: [:])
        core.track("cart_updated", properties: ["items": 2, "gift": true, "plan": "pro/año", "total": 9.5])
        await core.waitUntilIdle()
        let sent = events(world)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(Set(sent[0].allKeys as! [String]), ["name", "id"])
        XCTAssertEqual(sent[0]["name"] as? String, "signup")
        XCTAssertEqual(Set(sent[1].allKeys as! [String]), ["name", "id", "properties"])
        XCTAssertEqual(sent[1]["properties"] as? NSDictionary, ["items": 2, "gift": true, "plan": "pro/año", "total": 9.5])
        XCTAssertNotEqual(sent[0]["id"] as? String, sent[1]["id"] as? String)
        XCTAssertTrue(world.server.calls.filter { $0.line == "POST /device/events" }.allSatisfy { $0.headers["X-Ago"] == nil }, "just now")
    }

    func testOfflineItWaitsOverALaunchAndSaysHowLongAgoItHappened() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.track("first", properties: ["n": 1])
        core.setGroup("offers", joined: true)
        core.track("second", properties: [:])
        await core.waitUntilIdle()
        world.clock.advance(2 * 86_400)
        world.server.offline = false
        world.server.clearCalls()
        let next = await world.launch()
        XCTAssertEqual(world.server.lines.filter { $0 != "PUT /device" }, [
            "POST /device/events", "PUT /device/groups/offers", "POST /device/events",
        ], "in the order they were made")
        XCTAssertEqual(events(world).compactMap { $0["name"] as? String }, ["first", "second"])
        XCTAssertEqual(events(world)[0]["properties"] as? NSDictionary, ["n": 1])
        XCTAssertEqual(world.server.calls.filter { $0.line == "POST /device/events" }.map { $0.headers["X-Ago"] }, ["172800", "172800"])
        XCTAssertFalse(next.state.hasPendingChanges)
    }

    func testOneWhoseAnswerIsLostGoesAgainWithTheSameId() async {
        let world = World()
        let core = await world.launch()
        world.server.answer("POST /device/events", with: 503)
        core.track("cart_updated", properties: ["items": 2])
        await core.waitUntilIdle()
        await sync(core)
        let sent = events(world)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0], sent[1])
        XCTAssertEqual((sent[0]["id"] as? String)?.count, 36)
    }

    /// The device said all the events of its day, and is refused until it ends.
    func testOneTooManyIsLeftOutAndTheNextOutcomeStillLeaves() async {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        let seen = Refusals()
        core.onRefusal { seen.add($0) }
        world.server.clearCalls()
        world.server.answer("POST /device/events", .init(
            body: Data(#"{"code": "slow_down", "detail": "this device said all the events of its day"}"#.utf8), status: 429, retryAfter: "300"))
        core.track("one_too_many", properties: [:])
        core.trackOutcome("purchase", value: 3, id: nil)
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["POST /device/events", "POST /device/outcomes", "PATCH /device/tags"], "once, and nothing waits for it")
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(seen.all, [])
        XCTAssertTrue(world.logs.lines.contains { $0.0 == .warning && $0.1.contains("an event") && $0.1.contains("429 slow_down") })

        // The same number from a machine in between, or to another call, is to wait as always.
        world.server.clearCalls()
        world.server.answer("POST /device/events", .init(body: Data("<html>".utf8), status: 429, retryAfter: "60"))
        core.track("kept", properties: [:])
        core.trackOutcome("purchase", value: 3, id: nil)
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["POST /device/events"])
        XCTAssertTrue(core.state.hasPendingChanges)
    }

    func testARefusedOneIsDroppedAndTheRestGoesOn() async {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        world.server.answer("POST /device/events", with: 400, code: "unknown_event")
        core.track("not_declared", properties: [:])
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertFalse(core.state.hasPendingChanges)
        XCTAssertEqual(core.state.groups, ["offers"])
        XCTAssertTrue(world.logs.lines.contains { $0.0 == .warning && $0.1.contains("an event") && $0.1.contains("400 unknown_event") })
    }

    /// From before the events, or with them off: `404 not_found`, or 404 alone from one with no codes.
    func testAServerWithoutEventsLosesThemAndNothingElse() async {
        for sendsCodes in [true, false] {
            let world = World()
            (world.server.sendsCodes, world.server.knowsEvents) = (sendsCodes, false)
            let core = await world.launch()
            world.server.clearCalls()
            core.track("cart_updated", properties: [:])
            core.setGroup("offers", joined: true)
            await core.waitUntilIdle()
            XCTAssertEqual(world.server.lines, ["POST /device/events", "PUT /device/groups/offers"])
            XCTAssertFalse(core.state.hasPendingChanges)
        }
    }

    func testADeviceTheServerLostKeepsItsEvents() async {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        world.server.forgetEverything()
        world.server.clearCalls()
        core.track("cart_updated", properties: [:])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["POST /device/events", "PUT /device", "POST /device/events"])
        XCTAssertEqual(events(world)[0], events(world)[1])
    }

    func testWhatTheServerWouldRefuseIsNotQueued() async {
        let world = World()
        let core = await world.launch()
        for name in ["", "two words", "ñ", "push.opened", String(repeating: "x", count: 65)] { core.track(name, properties: [:]) }
        let many = Dictionary(uniqueKeysWithValues: (0...20).map { ("p\($0)", PushTagValue.number(Double($0))) })
        let heavy = Dictionary(uniqueKeysWithValues: (0..<9).map { ("p\($0)", PushTagValue.string(String(repeating: "x", count: 256))) })
        for properties in [many, heavy, ["a b": 1], ["a": ["list"]], ["a": .number(.nan)], ["a": .string(String(repeating: "x", count: 257))]] {
            core.track("x", properties: properties)
        }
        core.track("x", dictionary: ["a": ["deep": 1]])
        await core.waitUntilIdle()
        XCTAssertEqual(events(world), [])
        XCTAssertEqual(world.logs.lines.filter { $0.0 == .warning && $0.1.hasPrefix("event ignored") }.count, 12)

        core.track("x", dictionary: ["a": NSNumber(value: true), "b": 2, "c": NSNull(), "d": "text"])
        await core.waitUntilIdle()
        XCTAssertEqual(events(world).map { $0["properties"] as? NSDictionary }, [["a": true, "b": 2, "d": "text"]])
    }

    /// An app may say events all day long with no connection: openings and outcomes keep their place.
    func testTheyDoNotPileUpForEverNorTakeThePlaceOfAnOutcome() async {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        core.trackOutcome("purchase", value: 3, id: "o1")
        for index in 0..<510 { core.track("x", properties: ["n": .number(Double(index))]) }
        await core.waitUntilIdle()
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(world.server.bodies("POST /device/outcomes").compactMap { $0["id"] as? String }.last, "o1")
        let kept = events(world).compactMap { ($0["properties"] as? [String: Any])?["n"] as? Int }
        XCTAssertEqual(kept, Array(10..<510))
    }

    func testAnErasedInstallationStaysSilent() async throws {
        let world = World()
        let core = await world.launch()
        core.track("before", properties: [:])
        await core.waitUntilIdle()
        try await core.erase()
        world.server.clearCalls()
        core.track("after", properties: [:])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.calls.count, 0)
    }
}

final class OpeningTests: XCTestCase {
    private let buttons: [String: Any] = ["url": "myapp://page", "buttons": [
        ["id": "see", "text": "See", "url": "myapp://see"], ["id": "later", "text": "Later"],
        ["id": "answer", "text": "Answer", "reply": true],
    ] as [[String: Any]]]

    func testTheOpeningSaysWhichButton() async {
        let world = World()
        let core = await world.launch()
        for action in [tap, "see", "com.example.app's own"] {
            XCTAssertTrue(core.responded(userInfo: push("m1", buttons), action: action, text: nil))
        }
        await core.waitUntilIdle()
        let calls = world.server.calls.filter { $0.path == "/messages/m1/opened" }
        XCTAssertEqual(calls.map(\.body), ["", #"{"button":"see"}"#, ""], "a name the server would refuse is left out")
        XCTAssertNil(calls[0].headers["Content-Type"])
    }

    func testWhatIsNotAnOpening() async {
        let world = World()
        let core = await world.launch()
        let clicks = Box<PushClickEvent>()
        core.onClick { clicks.add($0) }
        // Swiped away.
        XCTAssertTrue(core.responded(userInfo: push("m1"), action: swipe, text: nil))
        // Opened from its icon, with the notification there.
        _ = core.willPresent(userInfo: push("m1"))
        core.arrivedInBackground(userInfo: push("m1"))
        await core.refresh()
        let next = await world.launch()
        next.trackOutcome("x", value: nil, id: nil)
        await next.waitUntilIdle()
        XCTAssertEqual(world.server.events, [])
        XCTAssertEqual(clicks.all, [])
        XCTAssertNil(world.server.bodies("POST /device/outcomes")[0]["message"])
        XCTAssertFalse(core.responded(userInfo: ["aps": [:] as [String: Any]], action: swipe, text: nil))
    }

    func testTheTextOfAReplyGoesOnlyToTheApp() async throws {
        let world = World()
        let core = await world.launch()
        world.server.offline = true
        XCTAssertTrue(core.responded(userInfo: push("m1", buttons), action: "answer", text: "my private words"))
        await core.waitUntilIdle()
        // It waits for the handler in memory, and nowhere else.
        XCTAssertFalse(String(decoding: try XCTUnwrap(world.storage.load()), as: UTF8.self).contains("private"))
        let clicks = Box<PushClickEvent>()
        core.onClick { clicks.add($0) }
        XCTAssertEqual(clicks.all.map(\.replyText), ["my private words"])
        XCTAssertEqual(clicks.all.map(\.buttonId), ["answer"])
        XCTAssertEqual(clicks.all[0].button?.isReply, true)
        XCTAssertNil(clicks.all[0].url)
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(world.server.calls.last?.body, #"{"button":"answer"}"#)
        XCTAssertFalse(world.server.calls.contains { $0.body.contains("private") })
        XCTAssertFalse(world.logs.lines.contains { $0.1.contains("private") })
    }

    func testAPressInTheBackgroundIsSentBeforeTheAppIsSuspended() async throws {
        let world = World()
        let core = world.process()
        // The button launched the app: the tap comes before the SDK knows the permission.
        _ = core.responded(userInfo: push("m1", buttons), action: "later", text: nil)
        let hold = try XCTUnwrap(world.system.awake.first)
        let held = Task { await hold() }
        await world.start(core)
        await held.value
        XCTAssertEqual(world.server.events, ["m1 opened"])
    }

    func testLinksOpenOnlyWhenTheAppSaysSo() async {
        for opens in [false, true] {
            let world = World()
            let core = world.process()
            // Before `initialize`, as a tap that launched the app may be.
            _ = core.responded(userInfo: push("m0", ["url": "https://example.com/first"]), action: tap, text: nil)
            core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: world.baseURL, opensLinks: opens))
            let clicks = Box<Int>()
            core.onClick { _ in clicks.add(world.system.opened.count) }
            _ = core.responded(userInfo: push("m1", buttons), action: tap, text: nil)
            _ = core.responded(userInfo: push("m1", buttons), action: "see", text: nil)
            // None of these brings the app to the front, or leads anywhere.
            _ = core.responded(userInfo: push("m1", buttons), action: "later", text: nil)
            _ = core.responded(userInfo: push("m1", buttons), action: "answer", text: "x")
            _ = core.responded(userInfo: push("m1", buttons), action: "OWN_ACTION", text: nil)
            _ = core.responded(userInfo: push("m1", buttons), action: swipe, text: nil)
            _ = core.responded(userInfo: push("m1", ["url": "javascript:alert(1)"]), action: tap, text: nil)
            XCTAssertEqual(
                world.system.opened.map(\.absoluteString), opens ? ["https://example.com/first", "myapp://page", "myapp://see"] : [])
            XCTAssertEqual(clicks.all.count, 7, "the app hears of it all the same")
            if opens { XCTAssertEqual(clicks.all[1], 1, "and before the link opens") }
            await core.waitUntilIdle()
        }
        XCTAssertFalse(PushConfiguration(appId: "a", appKey: "k", baseURL: URL(string: "https://x.test")!).opensLinks, "as in 0.1")
    }
}

final class OddPayloadTests: XCTestCase {
    func testDangerousAddressesAreRefused() {
        for address in [
            "http://example.com", "HTTP://example.com", "javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,x", "file:///etc/hosts",
            "content://x", "intent://x#Intent;end", "blob:https://x", "about:blank", " https://example.com", "https://example.com/a b",
            "https://example.com/\n", "java\tscript:x", "myapp://a\u{0}b", "example.com", "//example.com", "",
            "https://example.com/" + String(repeating: "x", count: 5000),
        ] {
            let message = PushMessage(userInfo: push("m", ["url": address, "buttons": [["id": "b", "text": "B", "url": address]]]))
            XCTAssertNotNil(message, "the notification still counts")
            XCTAssertNil(message?.url, address)
            XCTAssertNil(message?.buttons.first?.url, address)
        }
        for address in ["https://example.com/a?b=c#d", "myapp://orders/7", "MyApp:orders", "mailto:a@example.com", "tel:123"] {
            XCTAssertEqual(PushMessage(userInfo: push("m", ["url": address]))?.url?.absoluteString, address)
        }
        for key in ["image", "video", "audio"] {
            for address in ["http://example.com/a", "myapp://a", "https:", "https:///a", "file:///a"] {
                XCTAssertEqual(PushMessage(userInfo: push("m", [key: address]))?.media.count, 0, "\(key) \(address)")
            }
            XCTAssertEqual(PushMessage(userInfo: push("m", [key: "https://example.com/a"]))?.media.count, 1)
        }
    }

    func testNewFieldsOfTheWrongKindCountAsMissing() throws {
        let odd: [String: Any] = ["video": 7, "audio": ["x"], "largeIcon": 3, "color": NSNull(), "carousel": [["x": 1]], "buttons": [
            ["id": "a", "text": "A", "reply": "true", "placeholder": 3, "destructive": 1, "icon": ["x"]],
            ["id": "b", "text": "B", "icon": "../etc", "reply": true, "shape": "round"],
            ["id": "c", "text": "C", "icon": "star.circle.fill", "destructive": true, "reply": false],
        ] as [[String: Any]]]
        let message = try XCTUnwrap(PushMessage(userInfo: push("m", odd)))
        XCTAssertEqual(message.media.count, 0)
        XCTAssertEqual(message.buttons, [
            PushButton(id: "a", text: "A"), PushButton(id: "b", text: "B", isReply: true),
            PushButton(id: "c", text: "C", isDestructive: true, icon: "star.circle.fill"),
        ])
    }

    func testHugeAndDeepOnesDoNotCrash() async throws {
        let world = World()
        let core = await world.launch()
        let long = String(repeating: "ñ🎉", count: 200_000)
        let many: [[String: Any]] = (0..<20_000).map { ["id": "b\($0)", "text": long.prefix(50).description, "url": long] }
        let huge = push("m", ["data": ["k": long], "url": long, "image": long, "video": long, "group": long, "buttons": many])
        let message = try XCTUnwrap(PushMessage(userInfo: huge))
        XCTAssertEqual(message.buttons.count, 3)
        XCTAssertEqual(message.media.count, 0)
        XCTAssertNotNil(message.notificationCategory(sendTitle: "Send"))
        XCTAssertTrue(core.responded(userInfo: huge, action: long, text: long))
        let wide = push("m", ["buttons": [["id": "a", "text": long, "reply": true, "placeholder": long]] as [[String: Any]]])
        XCTAssertNotNil(PushMessage(userInfo: wide)?.notificationCategory(sendTitle: long))

        let deep = String(repeating: "[", count: 100_000)
        for text in [deep, deep + String(repeating: "]", count: 100_000), "{\"id\":\"m\",\"x\":\(deep)", "\u{0}", "{\"id\":\"m\"", "null"] {
            XCTAssertNil(PushMessage(userInfo: ["push": text]))
        }
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.events, ["m opened"])
    }

    func testNotesOfOtherVersionsKeepWhatWaits() throws {
        // As 0.1 wrote them, with an opening and a group on the way.
        let old = #"{"appId":"demo","nextId":4,"queue":[{"id":1,"change":{"opened":{"_0":"m1"}}},{"id":2,"change":{"join":{"_0":"offers"}}}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Persisted.self, from: Data(old.utf8)).queue.map(\.change), [.opened("m1"), .join("offers")])
        // And a later version, with a change this one does not know.
        let new = #"{"tags":{"a":1},"lastOpened":"odd","queue":[{"id":1,"change":{"poke":{"_0":"x"}}},{"id":2,"change":{"leave":{"_0":"news"}}}]}"#
        let read = try JSONDecoder().decode(Persisted.self, from: Data(new.utf8))
        XCTAssertEqual(read.queue.map(\.change), [.leave("news")])
        XCTAssertEqual(read.tags, ["a": 1])
        XCTAssertEqual(read.nextId, 3)

        var mine = Persisted()
        mine.queue = [.init(id: 1, change: .opened("m", button: "b")), .init(id: 2, change: .outcome(.init(name: "n", value: 1, message: "m", id: "i"))),
                      .init(id: 3, change: .track(.init(name: "n", properties: ["a": 1, "b": true], id: "i")))]
        mine.lastOpened = .init(message: "m", at: 5)
        XCTAssertEqual(try JSONDecoder().decode(Persisted.self, from: JSONEncoder().encode(mine)), mine)
    }
}

final class PrivacyTests: XCTestCase {
    func testTheManifestIsInThePackage() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Pushroute")
        let data = try Data(contentsOf: sources.appendingPathComponent("PrivacyInfo.xcprivacy"))
        let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        let reasons = (manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])?.map { $0["NSPrivacyAccessedAPIType"] as? String }
        XCTAssertEqual(reasons, ["NSPrivacyAccessedAPICategoryUserDefaults"])
        let collected = manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []
        XCTAssertEqual(collected.compactMap { $0["NSPrivacyCollectedDataType"] as? String }, ["DeviceID", "UserID", "ProductInteraction", "OtherDataTypes"].map { "NSPrivacyCollectedDataType" + $0 })
        XCTAssertTrue(collected.allSatisfy { $0["NSPrivacyCollectedDataTypeTracking"] as? Bool == false })
    }
}
