import Foundation
import XCTest

@testable import Pushroute

func palette(_ background: String = "#FFFFFF") -> [String: Any] {
    ["background": background, "text": "#000000", "button": "#0B57D0", "buttonText": "#FFFFFF"]
}

func campaign(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] {
    var fields: [String: Any] = [
        "id": id, "ticket": "t-\(id)", "form": "card", "title": "Hi", "body": "there",
        "buttons": [["id": "go", "text": "Go", "action": "link", "url": "shop://offer"], ["id": "no", "text": "No", "action": "close"]],
        "light": palette(), "dark": palette("#EEEEEE"), "after": 0, "priority": 5, "times": 1, "hoursApart": 0,
    ]
    fields.merge(more) { $1 }
    return fields
}

@MainActor final class FakeStage: InAppStage {
    var isReady = true
    var shown: [String] = []
    var ended: (@MainActor (PushInAppButton?) -> Void)?
    private var campaign: InAppCampaign?

    func show(_ campaign: InAppCampaign, image: InAppPicture?, ended: @escaping @MainActor (PushInAppButton?) -> Void) -> Bool {
        guard isReady else { return false }
        shown.append(campaign.id)
        (self.campaign, self.ended) = (campaign, ended)
        return true
    }

    func dismiss() { end(nil) }

    /// How many times the store was asked, and whether there is a screen to ask in.
    var reviews = 0, hasScreen = true
    /// Whether ours was still on the screen.
    var wasUnder = false
    func askForReview() -> Bool {
        guard hasScreen else { return false }
        wasUnder = wasUnder || ended != nil
        reviews += 1
        return true
    }
    func press(_ button: String) { end(campaign?.buttons.first { $0.id == button }) }

    private func end(_ button: PushInAppButton?) {
        let ended = self.ended
        self.ended = nil
        ended?(button)
    }
}

/// The part that decides, with a clock that the test moves.
@MainActor final class InAppPhone {
    let clock = Clock(), storage = FakeStorage(), stage = FakeStage()
    let store: InAppStore
    var center: InAppCenter!
    var reports: [String] = [], opened: [String] = [], asked = 0, canAsk = true
    private var waits: [(at: TimeInterval, work: @MainActor () -> Void)?] = []

    private let fetch: @Sendable (URL) async -> InAppPicture?

    init(fetch: @escaping @Sendable (URL) async -> InAppPicture? = { _ in nil }) {
        let clock = clock
        self.fetch = fetch
        store = InAppStore(storage: storage, now: { clock.now })
        store.use(appId: "demo", person: "ana")
        center = make(store)
    }

    func make(_ store: InAppStore) -> InAppCenter {
        let clock = clock
        let center = InAppCenter(store: store, environment: .init(
            now: { clock.uptime.seconds },
            wait: { [unowned self] seconds, work in
                waits.append((clock.uptime.seconds + seconds, work))
                let place = waits.count - 1
                return { self.waits[place] = nil }
            },
            fetch: fetch, canAsk: { [unowned self] in canAsk }, ask: { [unowned self] in asked += 1 },
            open: { [unowned self] in opened.append($0.absoluteString) },
            report: { [unowned self] in reports.append("\($0.campaign) \($0.event.rawValue)\($0.button.map { " " + $0 } ?? "")") }, log: { _ in }))
        center.stage = stage
        return center
    }

    func give(_ campaigns: [[String: Any]]) {
        let data = try! JSONSerialization.data(withJSONObject: ["campaigns": campaigns, "refreshAfter": 3_600])
        store.want()
        store.take(InAppAnswer(data)!, asked: store.turnToAsk()!)
        center.changed()
    }

    func pass(_ seconds: TimeInterval) {
        clock.advance(seconds)
        for place in waits.indices {
            guard let wait = waits[place], wait.at <= clock.uptime.seconds else { continue }
            waits[place] = nil
            wait.work()
        }
    }
}

@MainActor final class InAppTests: XCTestCase {
    func testOneShowsWhenTheAppOpensAndEachThingIsToldOnce() {
        let phone = InAppPhone()
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, [])
        // The first time they come from the server a moment later.
        phone.pass(2)
        phone.give([campaign("low", ["priority": 1]), campaign("high", ["priority": 9, "times": 2])])
        XCTAssertEqual(phone.stage.shown, ["high"])
        phone.stage.press("go")
        XCTAssertEqual(phone.opened, ["shop://offer"])
        XCTAssertEqual(phone.reports, ["high shown", "high pressed go"])
        // One for each time that it opens, and a short absence is not opening it again.
        phone.center.appIsAway()
        phone.pass(60)
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, ["high"])
        phone.center.appIsAway()
        phone.pass(31 * 60)
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, ["high", "high"])
        phone.stage.dismiss()
        XCTAssertEqual(phone.reports, ["high shown", "high pressed go", "high closed"], "shown is told once")
        phone.center.appIsAway()
        phone.pass(31 * 60)
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, ["high", "high", "low"], "it showed twice, which is all")
    }

    func testWhatWasShownIsRememberedInTheNextLaunch() {
        let phone = InAppPhone()
        phone.give([campaign("a", ["times": 3, "hoursApart": 24])])
        phone.center.appIsActive()
        phone.stage.press("no")
        for (hours, count) in [(1.0, 1), (24.0, 2), (12.0, 2), (12.0, 3), (100.0, 3)] {
            phone.pass(hours * 3_600)
            // Without a connection it goes by what was kept.
            let store = InAppStore(storage: phone.storage, now: { [clock = phone.clock] in clock.now })
            let next = phone.make(store)
            next.appIsActive()
            phone.stage.dismiss()
            XCTAssertEqual(phone.stage.shown.count, count, "\(hours)")
        }
    }

    func testAnEventAndSomeSecondsLater() {
        let phone = InAppPhone()
        phone.give([campaign("cart", ["event": "cart", "after": 10, "times": 5]), campaign("now", ["event": "cart", "priority": 1])])
        phone.center.appIsActive()
        phone.center.trigger("other")
        phone.center.trigger("not a name")
        phone.pass(20)
        XCTAssertEqual(phone.stage.shown, [])
        phone.center.trigger("cart")
        phone.pass(5)
        XCTAssertEqual(phone.stage.shown, [])
        phone.pass(5)
        XCTAssertEqual(phone.stage.shown, ["cart"])
        // It happens again with one on the screen: the other waits for it to go.
        phone.center.trigger("cart")
        XCTAssertEqual(phone.stage.shown, ["cart"])
        phone.stage.dismiss()
        XCTAssertEqual(phone.stage.shown, ["cart", "now"])
    }

    func testTheAppHoldsThemBack() {
        let phone = InAppPhone()
        phone.give([campaign("a", ["event": "x"])])
        phone.center.appIsActive()
        phone.center.pause()
        phone.center.trigger("x")
        phone.pass(100)
        XCTAssertEqual(phone.stage.shown, [])
        phone.center.shouldShow = { message in message.title != "Hi" }
        phone.center.resume()
        XCTAssertEqual(phone.stage.shown, [], "asked, and it said no")
        XCTAssertEqual(phone.reports, [])
        phone.center.shouldShow = nil
        phone.center.trigger("x")
        XCTAssertEqual(phone.stage.shown, ["a"])
        var pressed: [String] = []
        let observation = phone.center.onButton { event in
            pressed.append("\(event.message.id) \(event.button.id)")
            event.preventDefault()
        }
        phone.stage.press("go")
        XCTAssertEqual(pressed, ["a go"])
        XCTAssertEqual(phone.opened, [], "the app opens it in its own way")
        XCTAssertEqual(phone.reports, ["a shown", "a pressed go"])
        observation.cancel()
    }

    func testTheGentleQuestionShowsOnlyWhileTheSystemWouldAsk() {
        let phone = InAppPhone()
        let ask: [String: Any] = ["buttons": [["id": "yes", "text": "Yes", "action": "permission"]], "event": "x", "times": 9]
        phone.canAsk = false
        phone.give([campaign("ask", ask)])
        phone.center.appIsActive()
        phone.center.trigger("x")
        XCTAssertEqual(phone.stage.shown, [])
        phone.canAsk = true
        phone.center.trigger("x")
        phone.stage.press("yes")
        XCTAssertEqual(phone.asked, 1)
    }

    func testDatesAndWhoTheMessagesAreFor() {
        let phone = InAppPhone()
        let now = phone.clock.now.timeIntervalSince1970
        phone.give([campaign("later", ["event": "x", "startsAt": now + 100, "endsAt": now + 200, "times": 9])])
        phone.center.appIsActive()
        for (seconds, count) in [(0.0, 0), (110.0, 1), (100.0, 1)] {
            phone.pass(seconds)
            phone.center.trigger("x")
            phone.stage.dismiss()
            XCTAssertEqual(phone.stage.shown.count, count)
        }
        // One waits, and somebody else takes the phone.
        phone.give([campaign("mine", ["event": "x", "after": 10])])
        phone.center.trigger("x")
        phone.store.use(person: "bea")
        phone.center.anotherPerson()
        phone.pass(20)
        XCTAssertEqual(phone.stage.shown.count, 1)
        XCTAssertNotNil(phone.store.turnToAsk(), "it asks again")
    }

    func testATestShowsAtOnceOnceAndCountsNothing() {
        let phone = InAppPhone()
        phone.center.appIsActive()
        phone.pass(500)
        let test = campaign("a", ["test": 1_800_000_500, "event": "never", "after": 0])
        phone.give([campaign("b"), test])
        XCTAssertEqual(phone.stage.shown, ["a"])
        phone.stage.press("no")
        phone.give([test])
        XCTAssertEqual(phone.stage.shown, ["a"])
        phone.give([campaign("a", ["test": 1_800_000_900])])
        XCTAssertEqual(phone.stage.shown, ["a", "a"], "tried again from the console")
        XCTAssertEqual(phone.reports, [])
    }

    func testItWaitsForSomewhereToBeDrawn() {
        let phone = InAppPhone()
        phone.stage.isReady = false
        phone.give([campaign("a")])
        phone.center.appIsActive()
        phone.stage.isReady = true
        phone.pass(1)
        XCTAssertEqual(phone.stage.shown, ["a"])
    }

    func testWhatThisVersionDoesNotKnowIsLeftOutAndNothingElse() {
        func reads(_ more: [String: Any]) -> Bool { InAppCampaign(campaign("a", more)) != nil }
        XCTAssertTrue(reads([:]))
        XCTAssertTrue(reads(["somethingNew": [1, 2], "position": "bottom", "buttons": [] as [Any], "image": "http://not-safe.example/a.png"]))
        for bad: [String: Any] in [
            ["form": "carousel"], ["form": 3], ["id": "a b"], ["ticket": ""], ["title": ""], ["body": 4], ["position": "left"],
            ["light": ["background": "#FFFFFF"]], ["dark": palette("white")], ["dark": palette("#+12345")], ["event": "a b"], ["event": 5],
            ["title": String(repeating: "x", count: 20_000)],
            ["buttons": [["id": "a", "text": "A", "action": "script"]]], ["buttons": [["id": "a", "text": "A", "action": "link"]]],
            ["buttons": [["id": "a", "text": "A", "action": "link", "url": "javascript:alert(1)"]]],
            ["buttons": [["id": "a", "text": "A", "action": "close"], ["id": "a", "text": "B", "action": "close"]]],
            ["buttons": (0..<3).map { ["id": "b\($0)", "text": "B", "action": "close"] }],
        ] { XCTAssertFalse(reads(bad), "\(bad)") }
        let answer = InAppAnswer(try! JSONSerialization.data(withJSONObject: ["campaigns": [campaign("a"), campaign("b", ["form": "new"]), 7, campaign("c")]]))
        XCTAssertEqual(answer?.campaigns.map(\.id), ["a", "c"])
        XCTAssertNil(answer?.refreshAfter)
        for not in ["", "[]", "<html>", "{}", "{\"campaigns\": 3}"] { XCTAssertNil(InAppAnswer(Data(not.utf8)), not) }
        // Numbers out of any sense do not stop the app.
        let odd = InAppCampaign(campaign("a", ["after": -5, "times": 1e300, "hoursApart": -1, "priority": 1e300]))
        XCTAssertEqual([odd?.after, odd.map { Double($0.times) }, odd?.hoursApart, odd.map { Double($0.priority) }], [0, 1_000, 0, 100])
    }

    // MARK: With the server

    func testAnAppWithoutMessagesIsAskedNothingMore() async {
        let world = World()
        let core = await world.launch()
        await sync(core)
        XCTAssertEqual(world.server.lines, ["PUT /device"])
    }

    /// The person changes the time of the phone, forward or back: what waits comes when it had to.
    func testTheTimeOfThePhoneDoesNotMoveTheWaits() {
        for change in [-90_000.0, 90_000] {
            let phone = InAppPhone()
            phone.center.appIsActive()
            phone.give([campaign("cart", ["event": "cart", "after": 10])])
            phone.center.trigger("cart")
            phone.clock.setTime(by: change)
            phone.pass(9)
            XCTAssertEqual(phone.stage.shown, [], "\(change)")
            phone.pass(1)
            XCTAssertEqual(phone.stage.shown, ["cart"], "\(change)")
        }
        // Nor does it make a short absence a long one.
        let phone = InAppPhone()
        phone.center.appIsActive()
        phone.pass(60)
        phone.center.appIsAway()
        phone.clock.setTime(by: 90_000)
        phone.pass(60)
        phone.center.appIsActive()
        phone.give([campaign("open")])
        XCTAssertEqual(phone.stage.shown, [])
    }

    func testTheSDKWaitsByTheClockThatOnlyGoesForward() async {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("b", ["event": "x", "after": 60])], "refreshAfter": 3_600]
        let core = await world.launch()
        let stage = FakeStage()
        core.inApp.stage = stage
        core.inApp.appIsActive()
        core.inApp.trigger("x")
        world.clock.setTime(by: 61)
        core.inApp.changed()
        XCTAssertEqual(stage.shown, [])
        world.clock.advance(61)
        core.inApp.changed()
        XCTAssertEqual(stage.shown, ["b"])
    }

    func testTheyAreAskedForOnceInAnHour() async {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a")], "refreshAfter": 3_600]
        let core = await world.launch()
        XCTAssertEqual(world.server.lines, ["PUT /device", "GET /in-app"])
        XCTAssertEqual(core.inAppStore.campaigns.map(\.id), ["a"])
        await sync(core)
        world.clock.advance(3_000)
        let again = await world.launch()
        XCTAssertEqual(world.server.lines.count, 2)
        XCTAssertEqual(again.inAppStore.campaigns.map(\.id), ["a"], "kept for the next launch")
        world.clock.advance(700)
        await sync(again)
        XCTAssertEqual(world.server.lines, ["PUT /device", "GET /in-app", "GET /in-app"])
        // The app has none any more: it stops asking.
        world.server.inApp = ["campaigns": [] as [Any]]
        world.clock.advance(3_700)
        await sync(again)
        world.clock.advance(3_700)
        await sync(again)
        XCTAssertEqual(world.server.lines.count, 4)
        XCTAssertEqual(again.inAppStore.campaigns, [])
    }

    func testAnotherPersonAsksAgainAndATagAfterAWhile() async {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a")], "refreshAfter": 3_600]
        let core = await world.launch()
        core.changeTags(set: ["plan": "pro"])
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines.last, "PATCH /device/tags", "not at each tag")
        world.clock.advance(61)
        await sync(core)
        XCTAssertEqual(world.server.lines.last, "GET /in-app")
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        world.server.offline = true
        core.login(user: "ana", proof: good)
        XCTAssertEqual(core.inAppStore.campaigns, [], "what was for the other does not show")
        await core.waitUntilIdle()
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(world.server.lines.suffix(2), ["PUT /device/user", "GET /in-app"])
        XCTAssertEqual(core.inAppStore.campaigns.map(\.id), ["a"])
        core.logout()
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines.suffix(2), ["DELETE /device/user", "GET /in-app"])
    }

    func testWhatHappenedWaitsForAConnection() async {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a")], "refreshAfter": 3_600]
        let core = await world.launch()
        let stage = FakeStage()
        core.inApp.stage = stage
        world.server.offline = true
        core.inApp.appIsActive()
        XCTAssertEqual(stage.shown, ["a"])
        stage.press("go")
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.events, [])
        world.server.offline = false
        let next = await world.launch()
        await next.waitUntilIdle()
        XCTAssertEqual(world.server.events, ["a shown - t-a", "a pressed go t-a"])
        XCTAssertEqual(world.system.opened.map(\.absoluteString), ["shop://offer"])
    }

    func testAServerFromBeforeThemAndOneInTrouble() async {
        let world = World()
        let core = await world.launch()
        core.refreshInApp()
        await core.waitUntilIdle()
        await sync(core)
        XCTAssertEqual(world.server.lines, ["PUT /device", "GET /in-app"], "it is not asked again")
        world.server.inApp = ["campaigns": [campaign("a")], "refreshAfter": 3_600]
        world.server.answer("GET /in-app", with: 500)
        core.refreshInApp()
        await core.waitUntilIdle()
        let synced = await core.synced(timeout: 1)
        XCTAssertTrue(synced, "the rest is confirmed all the same")
        await sync(core)
        XCTAssertEqual(core.inAppStore.campaigns.map(\.id), ["a"])
    }

    func testASilentPushBringsTheTest() async {
        let world = World()
        let core = await world.launch()
        world.server.inApp = ["campaigns": [campaign("a", ["test": 1])], "refreshAfter": 3_600]
        core.arrivedInBackground(userInfo: ["push": ["id": "m1", "receipt": false, "data": ["pushroute.inApp": "refresh"]] as [String: Any]])
        await core.waitUntilIdle()
        XCTAssertEqual(core.inAppStore.campaigns.map(\.id), ["a"])
    }

    /// On a phone of several people: the texts may have the name of who left.
    func testWhoLeavesTakesTheirMessagesAlsoFromTheDiskAndTheScreen() async throws {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a", ["title": "Hi Ana"]), campaign("b", ["title": "Ana, more", "event": "x", "after": 60])], "refreshAfter": 3_600]
        let good = proof(expiring: world.clock.now + 600)
        world.server.accept(proof: good)
        let core = world.process()
        core.login(user: "ana", proof: good)
        await world.start(core)
        let stage = FakeStage()
        core.inApp.stage = stage
        core.inApp.appIsActive()
        core.inApp.trigger("x")
        XCTAssertEqual(stage.shown, ["a"])
        let persons = Box<String?>()
        core.onPersonChange { [weak core] in persons.add(core?.state.userId) }
        world.server.offline = true
        core.logout()
        // Before anything else runs, and without the server.
        XCTAssertEqual(core.inAppStore.campaigns, [])
        XCTAssertFalse(String(decoding: world.inAppStorage.load()!, as: UTF8.self).contains("Ana"))
        XCTAssertEqual(persons.all, [nil], "the Live Activities hear of it in the same place")
        await core.waitUntilIdle()
        for _ in 0..<50 where stage.ended != nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(stage.ended, "the one on the screen goes")
        XCTAssertNil(core.inApp.current)
        world.clock.advance(61)
        core.inApp.changed()
        XCTAssertEqual(stage.shown, ["a"], "nor does the one that waited show")
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(world.server.events, ["a shown - t-a"], "nobody closed it")
        // A tag, or a login that says the same, is not somebody else.
        core.logout()
        core.changeTags(set: ["a": 1])
        await core.waitUntilIdle()
        XCTAssertEqual(persons.all.count, 1)
    }

    func testTheServerMayAlsoSayThatThePersonIsAnother() async {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a")], "refreshAfter": 3_600]
        let core = await world.launch()
        XCTAssertEqual(core.inAppStore.campaigns.count, 1)
        world.server.change(world.deviceId) { $0.user = "bea" }
        world.server.answer("GET /in-app", with: 500)
        core.changeTags(set: ["a": 1])
        await core.waitUntilIdle()
        XCTAssertEqual(core.state.userId, "bea")
        XCTAssertEqual(core.inAppStore.campaigns, [])
    }

    func testAnAppClosedHalfwayFindsOutWhenItStarts() {
        let storage = FakeStorage()
        let first = InAppStore(storage: storage, now: { Date() })
        first.use(appId: "demo", person: "ana")
        first.want()
        first.take(InAppAnswer(try! JSONSerialization.data(withJSONObject: ["campaigns": [campaign("a")]]))!, asked: first.turnToAsk()!)
        let next = InAppStore(storage: storage, now: { Date() })
        next.use(appId: "demo", person: nil)
        XCTAssertEqual(next.campaigns, [])
    }

    func testAPictureThatIsSlowIsNotWaitedForAndIsThereTheNextTime() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings: @Sendable () -> URLSessionConfiguration = {
            let settings = URLSessionConfiguration.ephemeral
            settings.protocolClasses = [SlowPicture.self]
            return settings
        }
        var pictures = InAppPictures(downloader: MediaDownloader(configuration: settings, directory: folder))
        pictures.patience = 0.1
        let address = URL(string: "https://slow.example/a.png")!
        let start = Date()
        let none = await pictures.fetch(address)
        XCTAssertNil(none)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.4)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let kept = await pictures.fetch(address)
        XCTAssertNotNil(kept)
    }

    func testErasingForgetsThem() async throws {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a")], "refreshAfter": 3_600]
        let core = await world.launch()
        try await core.erase()
        await core.waitUntilIdle()
        XCTAssertEqual(core.inAppStore.campaigns, [])
        XCTAssertEqual(world.server.lines.last, "DELETE /device")
    }
}

/// Answers after half a second.
final class SlowPicture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [self] in
            let answer = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
