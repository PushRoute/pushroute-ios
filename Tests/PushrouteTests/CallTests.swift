import Foundation
import XCTest

@testable @_spi(PushrouteCalls) import Pushroute
@testable import PushrouteCalls

/// Incoming calls, without PushKit nor CallKit, which exist only on an iPhone.
final class CallTests: XCTestCase {
    @MainActor private final class Screen: CallScreen {
        var lines: [String] = []
        var shows = true
        /// Nil: it answers at once.
        var waiting: [@MainActor (Bool) -> Void]?

        func ring(_ call: PushCall, done: @escaping @MainActor (Bool) -> Void) {
            lines.append("ring \(call.callerName)")
            if waiting != nil { waiting?.append(done) } else { done(shows) }
        }

        func end(_ uuid: UUID, _ reason: PushCallEnd) { lines.append("end \(reason)") }
    }

    /// A clock that goes on only when it is told, one wait at a time.
    private final class Waits: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [CheckedContinuation<Void, Never>] = []
        private(set) var seconds: [Double] = []

        func wait(_ time: Double) async {
            await withCheckedContinuation { next in lock.guarded { seconds.append(time); held.append(next) } }
        }

        func goOn() async {
            for _ in 0..<500 {
                if let next = lock.guarded({ held.isEmpty ? nil : held.removeFirst() }) { return next.resume() }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            XCTFail("nobody waits")
        }

        func letAllGo() { lock.guarded { held.forEach { $0.resume() }; held = [] } }
    }

    private func payload(_ id: String = "c1", seconds: Any = 8) -> [AnyHashable: Any] {
        ["aps": [String: Any](), "call": [
            "id": id, "event": "ring", "video": true, "ringSeconds": seconds, "data": ["room": "7", "odd": 1],
            "caller": ["name": "Luis", "handle": "+598 1234", "image": "https://shop.example/luis.png"],
        ] as [String: Any]]
    }

    @MainActor private func until(_ what: () -> Bool) async {
        for _ in 0..<500 where !what() { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(what())
    }

    private func world(_ answer: String = #"{"state": "ringing"}"#, status: Int = 200) async -> (World, PushCallsDoor) {
        let world = World()
        world.server.sendsCodes = true
        let core = await world.launch()
        for _ in 0..<9 { world.server.answer("GET /device/calls", HTTPAnswer(body: Data(answer.utf8), status: status)) }
        return (world, PushCallsDoor(core: core, storage: FakeStorage()))
    }

    func testAPayloadIsReadWithCare() throws {
        let call = try XCTUnwrap(PushCall(payload()))
        XCTAssertEqual([call.callerName, call.callerHandle, call.callerImage?.absoluteString], ["Luis", "+598 1234", "https://shop.example/luis.png"])
        XCTAssertEqual(call.data, ["room": "7"])
        XCTAssertTrue(call.isVideo)
        XCTAssertEqual(call.ringSeconds, 8)
        XCTAssertEqual(PushCall(payload(seconds: 100_000))?.ringSeconds, 60)
        XCTAssertEqual(PushCall(payload(seconds: "x"))?.ringSeconds, 45)
        XCTAssertNil(PushCall(["aps": [String: Any]()]))
        XCTAssertNil(PushCall(["call": ["id": ""]]))
        // CallKit wants a UUID: the one of the backend, or always the same for the same id.
        let own = "0C5F2A3E-9A6B-4C0D-8E1F-2A3B4C5D6E7F"
        XCTAssertEqual(PushCall(payload(own))?.uuid.uuidString, own)
        XCTAssertEqual(PushCall.uuid(for: "c1"), PushCall.uuid(for: "c1"))
        XCTAssertNotEqual(PushCall.uuid(for: "c1"), PushCall.uuid(for: "c2"))
    }

    /// Apple ends an app that gets a VoIP push and shows no call.
    @MainActor func testEveryPushShowsACallBeforeItIsDone() async {
        let (_, door) = await world()
        let (screen, waits) = (Screen(), Waits())
        let book = CallBook(door: door, screen: screen) { await waits.wait($0) }
        var done = 0
        screen.waiting = []
        book.arrived(PushCall(payload())) { done += 1 }
        XCTAssertEqual(screen.lines, ["ring Luis"])
        XCTAssertEqual(done, 0, "the system has not the call yet")
        screen.waiting?.first?(true)
        XCTAssertEqual(done, 1)
        screen.waiting = nil

        // The same one again, one that is no call, and one that is over.
        book.arrived(PushCall(payload())) { done += 1 }
        book.arrived(nil) { done += 1 }
        XCTAssertEqual(screen.lines.filter { $0.hasPrefix("ring") }.count, 3)
        XCTAssertEqual(screen.lines.last, "end failed")
        book.ended(PushCall.uuid(for: "c1"), .ended)
        book.arrived(PushCall(payload())) { done += 1 }
        XCTAssertEqual(screen.lines.suffix(3), ["end ended", "ring Luis", "end ended"])
        XCTAssertEqual(done, 4)
        waits.letAllGo()
    }

    @MainActor func testItAsksWhileItRingsAndStopsWhenItIsOver() async {
        let (world, door) = await world()
        let (screen, waits) = (Screen(), Waits())
        let book = CallBook(door: door, screen: screen) { await waits.wait($0) }
        var ends: [PushCallEnd] = []
        book.onEnd = { ends.append($1) }
        let asked = { world.server.lines.filter { $0 == "GET /device/calls/c1" }.count }
        book.arrived(PushCall(payload())) {}
        await until { asked() == 1 }
        await waits.goOn()
        await until { asked() == 2 }
        XCTAssertEqual(ends, [])
        await waits.goOn()
        await until { !ends.isEmpty }
        XCTAssertEqual(ends, [.unanswered])
        XCTAssertEqual(screen.lines, ["ring Luis", "end unanswered"])
        XCTAssertEqual(waits.seconds, [4, 4])
        waits.letAllGo()
    }

    @MainActor func testTheAnswerOfTheServerEndsIt() async {
        for (answer, status, reason) in [
            (#"{"state": "ended", "reason": "answered"}"#, 200, PushCallEnd.answered), (#"{"state": "expired"}"#, 200, .unanswered),
            (#"{"state": "ended", "reason": "of tomorrow"}"#, 200, .ended), ("{}", 404, .ended),
        ] {
            let (_, door) = await world(answer, status: status)
            let (screen, waits) = (Screen(), Waits())
            let book = CallBook(door: door, screen: screen) { await waits.wait($0) }
            var ends: [PushCallEnd] = []
            book.onEnd = { ends.append($1) }
            book.arrived(PushCall(payload())) {}
            await until { !ends.isEmpty }
            XCTAssertEqual(ends, [reason])
            XCTAssertEqual(screen.lines.last, "end \(reason)")
            waits.letAllGo()
        }
    }

    @MainActor func testOneThatWasAnsweredHereGoesOnWhateverTheServerSays() async {
        let (world, door) = await world(#"{"state": "ended", "reason": "answered"}"#)
        world.server.offline = true
        let (screen, waits) = (Screen(), Waits())
        let book = CallBook(door: door, screen: screen) { await waits.wait($0) }
        var ends: [PushCallEnd] = []
        book.onEnd = { ends.append($1) }
        let uuid = PushCall.uuid(for: "c1")
        book.arrived(PushCall(payload())) {}
        await until { waits.seconds.count == 1 }
        let action = Action()
        var connected: [String] = []
        book.answer(uuid, action) { connected.append($0.id); return true }
        await until { action.said == ["fulfill"] }
        XCTAssertEqual(connected, ["c1"])
        world.server.offline = false
        await waits.goOn()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ends, [])
        book.hungUp(uuid)
        XCTAssertEqual(ends, [.ended])
        // The screen did it: it is not told.
        XCTAssertEqual(screen.lines, ["ring Luis"])
        book.arrived(PushCall(payload("c2"))) {}
        book.hungUp(PushCall.uuid(for: "c2"))
        XCTAssertEqual(ends, [.ended, .declined])
        waits.letAllGo()
    }

    @MainActor private final class Action: CallAction {
        let id = UUID()
        var said: [String] = []
        var isComplete: Bool { !said.isEmpty }
        func fulfill() { said.append("fulfill") }
        func fail() { said.append("fail") }
    }

    /// A book with a call that rings, and what the app hears.
    @MainActor private func ringing() async -> (book: CallBook, screen: Screen, ends: Box<PushCallEnd>, uuid: UUID) {
        let (_, door) = await world()
        let (screen, ends) = (Screen(), Box<PushCallEnd>())
        let book = CallBook(door: door, screen: screen) { _ in try? await Task.sleep(nanoseconds: 60_000_000_000) }
        book.onEnd = { ends.add($1) }
        book.arrived(PushCall(payload())) {}
        return (book, screen, ends, PushCall.uuid(for: "c1"))
    }

    @MainActor func testOneThatTheAppCannotConnectEnds() async {
        let (book, screen, ends, uuid) = await ringing()
        let action = Action()
        // The same when the delegate is gone.
        book.answer(uuid, action) { _ in false }
        await until { action.isComplete }
        XCTAssertEqual(action.said, ["fail"])
        XCTAssertEqual(screen.lines, ["ring Luis", "end failed"])
        XCTAssertNil(book.call(uuid))
        XCTAssertEqual(ends.all, [], "the app said it")
        let none = Action()
        book.answer(uuid, none) { _ in true }
        XCTAssertEqual(none.said, ["fail"])
    }

    @MainActor func testAnAnswerThatTakesTooLongEndsTheCallAndIsNotSaidAfterwards() async {
        for connects in [true, false] {
            let (book, screen, ends, uuid) = await ringing()
            let action = Action()
            var isConnecting = false
            var goOn: CheckedContinuation<Bool, Never>?
            var isOver = false
            book.answer(uuid, action) { _ in
                isConnecting = true
                defer { isOver = true }
                return await withCheckedContinuation { goOn = $0 }
            }
            await until { isConnecting && goOn != nil }
            book.answerIsLate(uuid, action)
            XCTAssertEqual(ends.all, [.failed])
            XCTAssertEqual(screen.lines.last, "end failed")
            goOn?.resume(returning: connects)
            await until { isOver }
            try? await Task.sleep(nanoseconds: 20_000_000)
            XCTAssertEqual(action.said, [])
            XCTAssertEqual(ends.all, [.failed])
        }
    }

    @MainActor func testHangingUpWhileTheAppConnects() async {
        let (book, _, ends, uuid) = await ringing()
        let (answer, end) = (Action(), Action())
        var goOn: CheckedContinuation<Bool, Never>?
        book.answer(uuid, answer) { _ in await withCheckedContinuation { goOn = $0 } }
        await until { goOn != nil }
        book.end(uuid, end)
        XCTAssertEqual(end.said, ["fulfill"])
        goOn?.resume(returning: true)
        await until { answer.isComplete }
        XCTAssertEqual(answer.said, ["fail"])
        XCTAssertEqual(ends.all, [.ended])
    }

    /// The system shows as done what is fulfilled.
    @MainActor func testMuteAndHoldAreDoneByTheAppOrRefused() async {
        let (book, _, _, uuid) = await ringing()
        let (done, nobody, unknown) = (Action(), Action(), Action())
        var told: [String] = []
        book.change(uuid, done) { told.append($0.id); return true }
        book.change(uuid, nobody) { _ in false }
        book.change(UUID(), unknown) { told.append($0.id); return true }
        XCTAssertEqual([done.said, nobody.said, unknown.said], [["fulfill"], ["fail"], ["fail"]])
        XCTAssertEqual(told, ["c1"])
    }

    /// Somebody blocked, or a Focus: the system shows nothing, and the app is told.
    @MainActor func testACallThatTheSystemDoesNotShowFails() async {
        let (_, door) = await world()
        let screen = Screen()
        screen.shows = false
        let book = CallBook(door: door, screen: screen) { _ in }
        var ends: [PushCallEnd] = []
        book.onEnd = { ends.append($1) }
        book.arrived(PushCall(payload())) {}
        XCTAssertEqual(ends, [.failed])
        XCTAssertEqual(screen.lines, ["ring Luis"])
    }

    func testTheTokenIsToldOnceADayAndToAnotherInstallation() async {
        let (world, door) = await world()
        let clock = Clock()
        let said = { world.server.bodies("PUT /device/calls") }
        func desk() -> CallsDesk { CallsDesk(door: door, retries: []) { clock.now.timeIntervalSince1970 } }
        for _ in 0..<9 { world.server.answer("PUT /device/calls", HTTPAnswer(body: Data("{}".utf8), status: 200)) }
        await desk().has("aa")
        await desk().has("aa")
        XCTAssertEqual(said(), [["token": "aa"]])
        await desk().has("bb")
        XCTAssertEqual(said().count, 2)
        clock.advance(86_401)
        await desk().has("bb")
        XCTAssertEqual(said().count, 3)
        // The server forgot the device: it registers again, and hears the token again.
        door.core.deviceIsUnknown()
        await sync(door.core)
        await desk().has("bb")
        XCTAssertEqual(said().count, 4)
        await desk().lost()
        XCTAssertEqual(world.server.lines.last, "DELETE /device/calls")
        XCTAssertNil(door.notes)
    }

    func testAServerThatDoesNotKnowTheCallsIsAskedOnceADay() async {
        let (world, door) = await world()
        let clock = Clock()
        func desk() -> CallsDesk { CallsDesk(door: door, retries: [0.001, 0.001]) { clock.now.timeIntervalSince1970 } }
        let said = { world.server.lines.filter { $0 == "PUT /device/calls" }.count }
        for _ in 0..<9 { world.server.answer("PUT /device/calls", with: 404, code: "not_found") }
        await desk().has("aa")
        await desk().has("aa")
        XCTAssertEqual(said(), 1)
        clock.advance(86_401)
        await desk().has("aa")
        XCTAssertEqual(said(), 2)
        await desk().has("bb")
        XCTAssertEqual(said(), 3)
    }

    func testWithoutAConnectionItIsSaidLater() async {
        let (world, door) = await world()
        let desk = CallsDesk(door: door, retries: [])
        world.server.offline = true
        await desk.has("aa")
        XCTAssertNil(door.notes)
        world.server.offline = false
        world.server.answer("PUT /device/calls", HTTPAnswer(body: Data("{}".utf8), status: 200))
        await desk.sync()
        XCTAssertNotNil(door.notes)
    }

    /// An app without calls links neither of them, and has nothing to explain in the review of the store.
    func testOnlyTheProductOfTheCallsNamesPushKitAndCallKit() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let core = root.appendingPathComponent("Sources/Pushroute")
        let files = try FileManager.default.contentsOfDirectory(atPath: core.path).filter { $0.hasSuffix(".swift") }.map(core.appendingPathComponent)
        XCTAssertGreaterThan(files.count, 20)
        for file in files + [root.appendingPathComponent("Pushroute.podspec")] {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in ["PushKit", "CallKit", "import PushrouteCalls"] { XCTAssertFalse(text.contains(name), "\(file.lastPathComponent): \(name)") }
        }
    }

    /// Both pods go out with the same number.
    func testThePodOfTheCallsHasTheVersionOfTheSDK() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let podspec = try String(contentsOf: root.appendingPathComponent("PushrouteCalls.podspec"), encoding: .utf8)
        XCTAssertTrue(podspec.contains("s.version = '\(URLSessionTransport.version)'"))
    }
}
