import Foundation
import UserNotifications
import XCTest

@testable import Pushroute

/// What the system draws by itself is not the SDK's to change: the extension only adds to it.
final class SystemFieldsTests: MediaTestCase {
    private func show(_ push: [String: Any], _ dress: (UNMutableNotificationContent) -> Void) async throws -> UNNotificationContent {
        let (world, loader) = (World(), downloader)
        let service = TestedExtension()
        service.parts = .init(
            worker: ServiceExtensionWorker(secrets: world.secrets, transport: world.server, download: { await loader.fetch($0, $1) }, mediaTime: 5),
            categories: FakeCategories(["OFFER"]), sweep: {}, stayAwake: { stayingAwake(while: $0) })
        let content = UNMutableNotificationContent()
        dress(content)
        content.userInfo = ["push": push]
        let (done, box) = (expectation(description: "delivered"), Box<UNNotificationContent>())
        service.didReceive(UNNotificationRequest(identifier: "r", content: content, trigger: nil)) {
            box.add($0)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
        return try XCTUnwrap(box.all.first)
    }

    private func dress(_ content: UNMutableNotificationContent) {
        (content.title, content.subtitle, content.body) = ("Hello", "You", "there")
        (content.badge, content.threadIdentifier, content.categoryIdentifier) = (3, "offers", "OFFER")
        content.sound = UNNotificationSound(named: UNNotificationSoundName("chime.caf"))
        (content.interruptionLevel, content.relevanceScore) = (.timeSensitive, 0.5)
    }

    private func assertDressed(_ content: UNNotificationContent, line: UInt = #line) {
        XCTAssertEqual([content.title, content.subtitle, content.body], ["Hello", "You", "there"], line: line)
        XCTAssertEqual(content.badge, 3, line: line)
        XCTAssertEqual(content.threadIdentifier, "offers", line: line)
        XCTAssertEqual(content.sound, UNNotificationSound(named: UNNotificationSoundName("chime.caf")), line: line)
        XCTAssertEqual(content.interruptionLevel, .timeSensitive, line: line)
        XCTAssertEqual(content.relevanceScore, 0.5, line: line)
    }

    func testWhatTheMessageSaysToTheSystemReachesItWhole() async throws {
        StubWeb.serve([url("a.png").absoluteString: .init()])
        let shown = try await show(["id": "m1", "image": url("a.png").absoluteString], dress)
        assertDressed(shown)
        XCTAssertEqual(shown.categoryIdentifier, "OFFER", "the app's own, when the message has no buttons")
        XCTAssertEqual(shown.attachments.map(\.identifier), ["image"])
    }

    func testButtonsTakeThePlaceOfTheCategoryAndOfNothingElse() async throws {
        let shown = try await show(["id": "m1", "category": "OFFER", "buttons": [["id": "a", "text": "A"]]], dress)
        assertDressed(shown)
        XCTAssertTrue(shown.categoryIdentifier.hasPrefix(PushMessage.categoryPrefix))
    }

    func testAMessageWithNoSoundStaysSo() async throws {
        let shown = try await show(["id": "m1"]) { $0.title = "Hi"; $0.interruptionLevel = .passive }
        XCTAssertNil(shown.sound)
        XCTAssertNil(shown.badge)
        XCTAssertEqual(shown.interruptionLevel, .passive)
    }
}

/// Every field of a message, as the platform's server writes it for Apple. See `RealServerTests` for how to run it.
final class RealServerRichTests: XCTestCase {
    private var backend: Backend!
    private var phone: Phone!
    private var core: PushCore!

    override func setUp() async throws {
        guard let address = ProcessInfo.processInfo.environment["PUSH_TEST_SERVER"], let url = URL(string: address) else {
            throw XCTSkip("PUSH_TEST_SERVER names no server")
        }
        backend = try await Backend.shared(url)
        phone = Phone(backend)
        phone.system.current = .granted
        core = await phone.launch()
        core.received(deviceToken: phone.token)
        let synced = await core.synced(timeout: 10)
        XCTAssertTrue(synced)
    }

    override func tearDown() async throws {
        for id in phone?.ids ?? [] { _ = try await backend.api("DELETE", "/devices/\(id)") }
    }

    /// The headers and the body of what leaves for Apple.
    private func sent(_ fields: [String: Any], content: Bool = true) async throws -> (id: String, headers: [String: Any], body: [String: Any]) {
        let id = try await backend.send(to: ["devices": [phone.id]], fields, content: content)
        let pushes = try await backend.pushes(id)
        let payload = try XCTUnwrap(pushes.first?["payload"] as? [String: Any])
        return (id, try XCTUnwrap(payload["headers"] as? [String: Any]), try XCTUnwrap(payload["body"] as? [String: Any]))
    }

    func testEveryFieldThatTheSystemReads() async throws {
        let (id, headers, body) = try await sent([
            "content": ["en": ["title": "Hello", "subtitle": "You", "body": "there"]], "defaultLanguage": "en",
            "sound": "chime.caf", "badge": 3, "collapseId": "inbox", "group": "offers", "category": "OFFER", "androidChannel": "offers",
            "iosInterruptionLevel": "timeSensitive", "iosRelevanceScore": 0.5, "priority": "normal", "ttlSeconds": 600,
            "largeIcon": "https://example.com/i.png", "color": "#112233",
        ], content: false)
        XCTAssertEqual(body["aps"] as? NSDictionary, [
            "alert": ["title": "Hello", "subtitle": "You", "body": "there"], "sound": "chime.caf", "badge": 3, "thread-id": "offers",
            "category": "OFFER", "interruption-level": "time-sensitive", "relevance-score": 0.5, "mutable-content": 1,
        ])
        XCTAssertEqual(headers["apns-collapse-id"] as? String, "inbox")
        XCTAssertEqual(headers["apns-push-type"] as? String, "alert")
        XCTAssertEqual("\(headers["apns-priority"] ?? "")", "5")
        let expires = try XCTUnwrap(Double("\(headers["apns-expiration"] ?? "")"))
        XCTAssertEqual(expires - Date().timeIntervalSince1970, 600, accuracy: 60)
        // Of the other system: they do not take room here.
        let push = try XCTUnwrap(body["push"] as? [String: Any])
        XCTAssertNil(push["largeIcon"])
        XCTAssertNil(push["color"])
        let message = try XCTUnwrap(PushMessage(userInfo: body))
        XCTAssertEqual([message.id, message.group], [id, "offers"])
    }

    func testTheLeastMessageHasWhatTheSystemTakesForGranted() async throws {
        let (id, headers, body) = try await sent([:])
        XCTAssertEqual(body["aps"] as? NSDictionary, [
            "alert": ["title": "Hello", "body": "there"], "sound": "default", "interruption-level": "active", "mutable-content": 1,
        ])
        XCTAssertEqual("\(headers["apns-priority"] ?? "")", "10")
        XCTAssertEqual(headers["apns-collapse-id"] as? String, id)

        let (_, _, quiet) = try await sent(["sound": "none", "iosInterruptionLevel": "passive", "badge": 0])
        let aps = try XCTUnwrap(quiet["aps"] as? [String: Any])
        XCTAssertNil(aps["sound"])
        XCTAssertEqual(aps["interruption-level"] as? String, "passive")
        XCTAssertEqual(aps["badge"] as? Int, 0, "takes the number off the icon")
    }

    func testASilentOneWakesTheAppAndShowsNothing() async throws {
        let (_, headers, body) = try await sent(["silent": true, "data": ["k": "v"], "priority": "high"], content: false)
        XCTAssertEqual(body["aps"] as? NSDictionary, ["content-available": 1])
        XCTAssertEqual(headers["apns-push-type"] as? String, "background")
        XCTAssertEqual("\(headers["apns-priority"] ?? "")", "5", "Apple takes no other for these")
        let heard = Box<PushMessage>()
        core.onSilent { heard.add($0); return true }
        XCTAssertTrue(core.arrivedInBackground(userInfo: body) { _ in })
        for _ in 0..<200 where heard.all.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(heard.all.map(\.data), [["k": "v"]])
    }
}
