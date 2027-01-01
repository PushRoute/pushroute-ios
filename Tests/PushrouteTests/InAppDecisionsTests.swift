import Foundation
import XCTest

@testable import Pushroute

/// Brings no picture until it is told to.
private final class HeldPictures: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<InAppPicture?, Never>] = []
    private var count = 0
    var asked: Int { lock.guarded { count } }

    func fetch(_: URL) async -> InAppPicture? {
        await withCheckedContinuation { one in lock.guarded { count += 1; waiting.append(one) } }
    }

    /// Of the first that waits.
    func come() { lock.guarded { waiting.isEmpty ? nil : waiting.removeFirst() }?.resume(returning: nil) }
}

/// What may change between something that happens and the message on the screen. `InAppDecisionsTest` of Android has the same.
@MainActor final class InAppDecisionsTests: XCTestCase {
    private let pictures = HeldPictures()
    private lazy var phone = InAppPhone(fetch: { [pictures] in await pictures.fetch($0) })
    private let withPicture: [String: Any] = ["image": "https://media.test/a.png"]

    private func until(_ what: String, line: UInt = #line, _ check: () -> Bool) async {
        for _ in 0..<500 where !check() { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(check(), what, line: line)
    }

    /// Whatever was let go has had time to do what it should not.
    private func settle() async { for _ in 0..<20 { try? await Task.sleep(nanoseconds: 1_000_000) } }

    func testItWaitsForItsPictureAndShowsOnce() async {
        phone.give([campaign("a", withPicture)])
        phone.center.appIsActive()
        await until("it is asked for") { pictures.asked == 1 }
        // The app says that it is there again, and the server says the same.
        phone.center.appIsActive()
        phone.center.changed()
        XCTAssertEqual(phone.stage.shown, [])
        XCTAssertEqual(phone.reports, [], "not shown until it is")
        pictures.come()
        await until("it shows") { phone.stage.shown == ["a"] }
        XCTAssertEqual(pictures.asked, 1)
        XCTAssertEqual(phone.reports, ["a shown"])
    }

    func testHeldBackWhileItsPictureComesItWaitsForTheApp() async {
        phone.give([campaign("a", withPicture)])
        phone.center.appIsActive()
        await until("it is asked for") { pictures.asked == 1 }
        phone.center.pause()
        XCTAssertTrue(phone.center.isPaused)
        pictures.come()
        await settle()
        XCTAssertEqual(phone.stage.shown, [], "not in the middle of a payment")
        XCTAssertEqual(phone.reports, [])
        phone.center.resume()
        await until("it is asked for again") { pictures.asked == 2 }
        pictures.come()
        await until("it shows") { phone.stage.shown == ["a"] }
        XCTAssertEqual(phone.reports, ["a shown"])
    }

    func testAnAppThatLeftWhileItsPictureCameFindsItWhenItComesBack() async {
        phone.give([campaign("a", withPicture)])
        phone.center.appIsActive()
        await until("it is asked for") { pictures.asked == 1 }
        phone.center.appIsAway()
        pictures.come()
        await settle()
        XCTAssertEqual(phone.stage.shown, [], "nobody is there to see it")
        phone.pass(60)
        phone.center.appIsActive()
        await until("it is asked for again") { pictures.asked == 2 }
        pictures.come()
        await until("it shows") { phone.stage.shown == ["a"] }
    }

    func testTakenBackByTheServerWhileItsPictureCameItDoesNotShow() async {
        phone.give([campaign("a", withPicture), campaign("b", ["event": "x"])])
        phone.center.appIsActive()
        await until("it is asked for") { pictures.asked == 1 }
        phone.give([campaign("b", ["event": "x"])])
        pictures.come()
        await settle()
        XCTAssertEqual(phone.stage.shown, [])
        XCTAssertNil(phone.center.current, "nothing is stuck behind it")
        phone.center.trigger("x")
        XCTAssertEqual(phone.stage.shown, ["b"])
    }

    func testAPictureOfWhoLeftBringsNothingToWhoCame() async {
        phone.give([campaign("ana", withPicture)])
        phone.center.appIsActive()
        await until("it is asked for") { pictures.asked == 1 }
        phone.store.use(person: "bea")
        phone.center.anotherPerson()
        phone.give([campaign("bea", withPicture.merging(["event": "x"]) { $1 })])
        phone.center.trigger("x")
        await until("the one of the other is asked for") { pictures.asked == 2 }
        pictures.come()
        await settle()
        XCTAssertEqual(phone.stage.shown, [], "the first to come is of who left")
        pictures.come()
        await until("it shows") { phone.stage.shown == ["bea"] }
        XCTAssertEqual(phone.reports, ["bea shown"])
    }

    func testWhatHappenedWaitsHalfAMinuteForTheMessagesAndNoMore() {
        phone.center.appIsActive()
        phone.pass(40)
        phone.center.trigger("x")
        phone.pass(29)
        phone.give([campaign("opens"), campaign("x", ["event": "x"])])
        XCTAssertEqual(phone.stage.shown, ["x"], "the app opened too long ago")
        phone.stage.dismiss()

        let late = InAppPhone()
        late.center.appIsActive()
        late.center.trigger("x")
        late.pass(31)
        late.give([campaign("opens"), campaign("x", ["event": "x"])])
        XCTAssertEqual(late.stage.shown, [], "a message out of place is worse than none")
    }

    func testOfTwoAsImportantTheFirstOfTheServer() {
        phone.give([campaign("one", ["event": "x"]), campaign("two", ["event": "x"]), campaign("less", ["event": "x", "priority": 4])])
        phone.center.appIsActive()
        for expected in [["one"], ["one", "two"], ["one", "two", "less"], ["one", "two", "less"]] {
            phone.center.trigger("x")
            phone.stage.dismiss()
            XCTAssertEqual(phone.stage.shown, expected)
        }
    }

    func testATestThatTheAppHoldsBackIsNotOfferedForEver() {
        var asked: [String] = []
        phone.center.shouldShow = { message in
            asked.append("\(message.id) \(message.isTest)")
            return false
        }
        phone.give([campaign("a", ["test": 1_800_000_000])])
        phone.center.appIsActive()
        for _ in 0..<3 { phone.pass(60); phone.center.changed() }
        XCTAssertEqual(asked, ["a true"])
        XCTAssertEqual(phone.stage.shown, [])
    }

    func testEveryHandlerHearsInOrderAndOneTakenAwayDoesNot() async {
        phone.give([campaign("a", ["event": "x", "times": 9])])
        phone.center.appIsActive()
        var heard: [String] = []
        let first = phone.center.onButton { _ in heard.append("first") }
        let second = phone.center.onButton { event in
            heard.append("second \(event.button.text)")
            event.preventDefault()
        }
        phone.center.trigger("x")
        phone.stage.press("go")
        XCTAssertEqual(heard, ["first", "second Go"])
        XCTAssertEqual(phone.opened, [], "one that prevents it is enough")
        second.cancel()
        await settle()
        phone.center.trigger("x")
        phone.stage.press("go")
        XCTAssertEqual(heard, ["first", "second Go", "first"])
        XCTAssertEqual(phone.opened, ["shop://offer"])
        first.cancel()
    }

    func testTakingAwayWhatIsNotThereDoesNothing() {
        phone.center.dismiss()
        phone.center.appIsAway()
        phone.center.resume()
        phone.give([campaign("a")])
        XCTAssertEqual(phone.stage.shown, [], "with the app away")
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, ["a"])
        phone.center.dismiss()
        phone.center.dismiss()
        XCTAssertEqual(phone.reports, ["a shown", "a closed"])
    }

    func testAPhoneWhoseClockWasSetBackStillShowsIt() {
        phone.give([campaign("a", ["event": "x", "times": 2, "hoursApart": 24])])
        phone.center.appIsActive()
        phone.center.trigger("x")
        phone.stage.dismiss()
        phone.clock.setTime(by: -90 * 86_400)
        phone.center.trigger("x")
        XCTAssertEqual(phone.stage.shown, ["a", "a"])
    }

    // MARK: Reviews

    /// As the platform sends it: the texts are there, with nothing in them.
    private func review(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] {
        campaign(id, ["form": "review", "title": "", "body": "", "buttons": [Any](), "times": 3, "hoursApart": 2_880, "event": "x"].merging(more) { $1 })
    }

    func testAReviewIsAskedOfTheStoreAndNothingGoesOverItsWindow() {
        let phone = InAppPhone()
        phone.give([review("r"), campaign("a", ["event": "y"])])
        phone.center.appIsActive()
        phone.center.trigger("x")
        phone.center.trigger("y")
        XCTAssertEqual(phone.stage.reviews, 1)
        XCTAssertEqual(phone.stage.shown, [], "the window of the store may be there")
        XCTAssertEqual(phone.reports, ["r shown"])
        phone.pass(30)
        XCTAssertEqual(phone.stage.shown, ["a"])
    }

    func testItIsAskedOnceIn120DaysWhicheverMessageAsks() {
        let phone = InAppPhone()
        phone.give([review("r"), review("other", ["event": "y"])])
        phone.center.appIsActive()
        for (day, event, times) in [(0.0, "x", 1), (1, "y", 1), (118, "x", 1), (1, "x", 2), (1, "y", 2)] {
            phone.pass(day * 86_400)
            phone.center.trigger(event)
            XCTAssertEqual(phone.stage.reviews, times, "\(day) \(event)")
        }
        XCTAssertEqual(phone.reports, ["r shown", "r shown"], "the server has to know when the last one was")
        // It is kept for the next start.
        let next = phone.make(InAppStore(storage: phone.storage, now: { [clock = phone.clock] in clock.now }))
        next.appIsActive()
        next.trigger("x")
        XCTAssertEqual(phone.stage.reviews, 2)
    }

    func testAButtonAsksOnceOursIsGoneAndCountsAsAsking() {
        let phone = InAppPhone()
        let ask: [String: Any] = ["id": "go", "text": "Rate the app", "action": "review"]
        phone.give([campaign("m", ["buttons": [ask], "times": 2]), review("r")])
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, ["m"])
        phone.stage.press("go")
        XCTAssertEqual(phone.stage.reviews, 1)
        XCTAssertFalse(phone.stage.wasUnder)
        XCTAssertEqual(phone.opened, [])
        XCTAssertEqual(phone.reports, ["m shown", "m pressed go"])
        phone.pass(60)
        phone.center.trigger("x")
        XCTAssertEqual(phone.stage.reviews, 1, "the store was asked a minute ago")
    }

    func testAnAppMayTakeTheButtonAndSeesAButtonThatCloses() {
        let phone = InAppPhone()
        phone.give([campaign("m", ["buttons": [["id": "go", "text": "Rate the app", "action": "review"]]])])
        var heard: [PushInAppButton] = []
        let observation = phone.center.onButton { heard.append($0.button); $0.preventDefault() }
        phone.center.appIsActive()
        phone.stage.press("go")
        XCTAssertEqual(heard.map(\.action), [.close])
        XCTAssertEqual(heard.first?.asksForReview, true)
        XCTAssertEqual(heard.first?.dictionary["asksForReview"] as? Bool, true)
        XCTAssertEqual(phone.stage.reviews, 0)
        withExtendedLifetime(observation) {}
    }

    func testAReviewWaitsForAScreenAndOneThatIsTriedCountsNothing() {
        let phone = InAppPhone()
        phone.stage.hasScreen = false
        phone.give([review("r", ["test": 1_800_000_000])])
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.reviews, 0)
        phone.stage.hasScreen = true
        phone.pass(1)
        phone.pass(1)
        XCTAssertEqual(phone.stage.reviews, 1)
        XCTAssertEqual(phone.reports, [])
    }

    /// The fields of this version are not in what an earlier one wrote.
    func testWhatWasKeptWithNoWordOfReviewsIsRead() throws {
        let button = Data(#"{"id":"go","text":"Go","action":"close"}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(PushInAppButton.self, from: button).asksForReview)
    }

    func testAFormOfALaterPlatformIsLeftOutAndTheOthersShow() {
        let phone = InAppPhone()
        let later = campaign("button", ["buttons": [["id": "go", "text": "Go", "action": "dance"]]])
        phone.give([campaign("new", ["form": "sheet"]), later, campaign("a")])
        phone.center.appIsActive()
        XCTAssertEqual(phone.stage.shown, ["a"])
    }
}
