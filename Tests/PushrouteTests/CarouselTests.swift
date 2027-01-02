import Foundation
import Intents
import UserNotifications
import XCTest

@testable import Pushroute

final class FakeChoices: PictureChoiceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var choice: PictureChoice?
    var kept: PictureChoice? { lock.guarded { choice } }
    func save(_ new: PictureChoice) { lock.guarded { choice = new } }
    func take() -> PictureChoice? { lock.guarded { defer { choice = nil }; return choice } }
}

private let pictures: [[String: Any]] = [
    ["image": "https://example.com/1.png", "title": "One", "url": "myapp://1"], ["image": "https://example.com/2.png"],
]
private let ana: [String: Any] = ["id": "u7", "name": "Ana", "image": "https://example.com/ana.png"]

final class CarouselTests: XCTestCase {
    private func carousel(_ value: Any) throws -> [PushPicture] {
        try XCTUnwrap(PushMessage(userInfo: ["push": ["id": "m1", "carousel": value]])).carousel
    }

    func testThePicturesOfAMessage() throws {
        let read = try carousel(pictures)
        XCTAssertEqual(read, [
            PushPicture(image: URL(string: "https://example.com/1.png")!, title: "One", url: URL(string: "myapp://1")),
            PushPicture(image: URL(string: "https://example.com/2.png")!),
        ])
        XCTAssertEqual(try XCTUnwrap(PushMessage(userInfo: ["push": ["id": "m1"]])).carousel, [])
    }

    func testWhatIsWrongInOneIsLeftOut() throws {
        // One picture alone is no carousel.
        for bad in [7, "x", [], [pictures[0]], [pictures[0], ["image": "http://example.com/2.png"]], [pictures[0], ["title": "x"], 7]] as [Any] {
            XCTAssertEqual(try carousel(bad), [], "\(bad)")
        }
        XCTAssertEqual(try carousel(Array(repeating: pictures[0], count: 50)).count, 5)
        let odd: [String: Any] = ["image": "https://example.com/1.png", "title": String(repeating: "x", count: 9_000), "url": "javascript:x"]
        let read = try carousel([odd, ["image": "https://example.com/1.png", "title": ""]])
        XCTAssertEqual(read[0].title?.count, 256)
        XCTAssertNil(read[0].url)
        XCTAssertNil(read[1].title)
    }

    func testATapSaysWhichPictureItWas() async throws {
        let world = World()
        let choices = FakeChoices()
        world.choices = choices
        let core = await world.launch()
        let events = Box<PushClickEvent>()
        let observing = core.onClick { events.add($0) }
        defer { observing.cancel() }
        let push: [AnyHashable: Any] = ["push": ["id": "m1", "url": "myapp://all", "carousel": pictures] as [String: Any]]
        let now = world.clock.now.timeIntervalSince1970

        choices.save(PictureChoice(message: "m1", index: 0, at: now))
        core.clicked(userInfo: push, button: nil)
        XCTAssertNil(choices.kept, "it is of one tap")
        // One without an address opens the one of the message.
        choices.save(PictureChoice(message: "m1", index: 1, at: now))
        core.clicked(userInfo: push, button: nil)
        // The notification itself, one of another message, one of long ago and one that is not there.
        core.clicked(userInfo: push, button: nil)
        for other in [PictureChoice(message: "m2", index: 0, at: now), .init(message: "m1", index: 0, at: now - 601), .init(message: "m1", index: 2, at: now)] {
            choices.save(other)
            core.clicked(userInfo: push, button: nil)
        }
        await core.waitUntilIdle()
        XCTAssertEqual(events.all.map { $0.url?.absoluteString }, ["myapp://1"] + Array(repeating: "myapp://all", count: 5))
        XCTAssertEqual(events.all.map { $0.picture?.image.lastPathComponent }, ["1.png", "2.png", nil, nil, nil, nil])
        XCTAssertEqual((events.all[0].dictionary["picture"] as? [String: Any])?["title"] as? String, "One")
        XCTAssertEqual((events.all[0].message.dictionary["carousel"] as? [[String: Any]])?.count, 2)
    }

    func testTheExtensionThatDrawsItIsLookedForInTheApp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func add(_ name: String, _ point: String, _ category: Any) throws {
            let bundle = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let info: [String: Any] = ["NSExtension": [
                "NSExtensionPointIdentifier": point, "NSExtensionAttributes": ["UNNotificationExtensionCategory": category],
            ] as [String: Any]]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: bundle.appendingPathComponent("Info.plist"))
        }
        let content = "com.apple.usernotifications.content-extension"
        XCTAssertFalse(CarouselExtension.isInstalled(in: folder))
        try add("Service.appex", "com.apple.usernotifications.service", "push.carousel")
        try add("Other.appex", content, "mine")
        XCTAssertFalse(CarouselExtension.isInstalled(in: folder))
        try add("Carousel.appex", content, ["mine", "push.carousel"])
        XCTAssertTrue(CarouselExtension.isInstalled(in: folder))
        try add("Carousel.appex", content, "push.carousel")
        XCTAssertTrue(CarouselExtension.isInstalled(in: folder))
    }
}

final class ConversationTests: XCTestCase {
    private func conversation(_ value: Any) throws -> PushConversation? {
        try XCTUnwrap(PushMessage(userInfo: ["push": ["id": "m1", "conversation": value]])).conversation
    }

    func testWhoWrites() throws {
        let read = try XCTUnwrap(try conversation(["id": "c1", "title": "Trip", "isGroup": true, "sender": ana]))
        XCTAssertEqual([read.id, read.title, read.sender.id, read.sender.name], ["c1", "Trip", "u7", "Ana"])
        XCTAssertTrue(read.isGroup)
        XCTAssertEqual(read.sender.image, URL(string: "https://example.com/ana.png"))
        XCTAssertEqual(read.dictionary["title"] as? String, "Trip")
        XCTAssertEqual((read.dictionary["sender"] as? [String: Any])?["name"] as? String, "Ana")
        for bad in [7, ["id": "c1"], ["sender": ana], ["id": "", "sender": ana], ["id": "c1", "sender": ["id": "u7"]], ["id": "c1", "sender": ["id": 7, "name": "Ana"]]] as [Any] {
            XCTAssertNil(try conversation(bad), "\(bad)")
        }
        let odd = try XCTUnwrap(try conversation(["id": "c1", "isGroup": 1, "sender": ["id": "u7", "name": String(repeating: "x", count: 9_000), "image": "http://example.com/a.png"]]))
        XCTAssertFalse(odd.isGroup)
        XCTAssertEqual(odd.sender.name.count, 256)
        XCTAssertNil(odd.sender.image)
    }

    func testWhatTheSystemIsTold() throws {
        let two = try XCTUnwrap(try conversation(["id": "c1", "title": "Trip", "sender": ana])).intent(text: "Hi", face: nil)
        XCTAssertEqual(two.conversationIdentifier, "c1")
        XCTAssertEqual(two.content, "Hi")
        XCTAssertEqual(two.sender?.displayName, "Ana")
        XCTAssertEqual(two.sender?.customIdentifier, "u7")
        XCTAssertNil(two.sender?.image)
        XCTAssertNil(two.speakableGroupName, "only a group has a name")
        let group = try XCTUnwrap(try conversation(["id": "c1", "title": "Trip", "isGroup": true, "sender": ana])).intent(text: "Hi", face: Data([1]))
        XCTAssertEqual(group.speakableGroupName?.spokenPhrase, "Trip")
        XCTAssertNotNil(group.sender?.image)
    }

    func testTheSystemForgetsThemWithThePerson() async throws {
        let world = World()
        let core = await world.launch()
        core.logout()
        XCTAssertEqual(world.system.forgotten, 0, "nobody was logged in")
        core.login(user: "user-1", proof: "p")
        core.logout()
        XCTAssertEqual(world.system.forgotten, 1)
        await core.waitUntilIdle()
        try await core.erase()
        XCTAssertEqual(world.system.forgotten, 2)
    }

    /// Until somebody else comes the phone still gets messages, as those for everybody.
    func testWhoWroteAfterALogoutIsNotForTheNextPerson() async throws {
        let world = World()
        let core = await world.launch()
        core.login(user: "user-1", proof: "p")
        core.logout()
        await core.waitUntilIdle()
        XCTAssertEqual(world.system.forgotten, 1)
        // In another launch too.
        let next = await world.launch()
        XCTAssertEqual(world.system.forgotten, 1)
        next.login(user: "user-2", proof: "p")
        XCTAssertEqual(world.system.forgotten, 2)
        next.login(user: "user-2", proof: "p2")
        XCTAssertEqual(world.system.forgotten, 2)
        // And after an erase.
        await next.waitUntilIdle()
        try await next.erase()
        let before = world.system.forgotten
        next.login(user: "user-3", proof: "p")
        XCTAssertEqual(world.system.forgotten, before + 1)
        await next.waitUntilIdle()
    }

    /// The messages for the last one come until the server hears who is there now.
    func testWhoWroteUntilTheServerHeardIsForgottenToo() async {
        let world = World()
        let core = await world.launch()
        let (one, two) = (proof(expiring: world.clock.now + 600), proof(expiring: world.clock.now + 600, "y"))
        world.server.accept(proof: one)
        world.server.accept(proof: two)
        core.login(user: "user-1", proof: one)
        await core.waitUntilIdle()
        world.server.offline = true
        core.login(user: "user-2", proof: two)
        await core.waitUntilIdle()
        XCTAssertEqual(world.system.forgotten, 1)
        world.server.offline = false
        await sync(core)
        XCTAssertEqual(world.device.user, "user-2")
        XCTAssertEqual(world.system.forgotten, 2)
        // A server that lost the device does not make another person of the same one.
        world.server.forgetEverything()
        core.setGroup("offers", joined: true)
        await core.waitUntilIdle()
        XCTAssertEqual(world.device.user, "user-2")
        XCTAssertEqual(world.system.forgotten, 2)
    }

    func testTheSystemForgetsThemWhenAnotherPersonComesOrTheLoginEnds() async {
        let world = World()
        let core = await world.launch()
        core.login(user: "user-1", proof: "p")
        XCTAssertEqual(world.system.forgotten, 0, "the same person, who was not logged in yet")
        core.login(user: "user-1", proof: "p2")
        XCTAssertEqual(world.system.forgotten, 0)
        core.login(user: "user-2", proof: "p")
        XCTAssertEqual(world.system.forgotten, 1)
        await core.waitUntilIdle()
        // Another app of the phone has nobody either.
        core.configure(PushConfiguration(appId: "other", appKey: world.appKey, baseURL: world.baseURL))
        XCTAssertEqual(world.system.forgotten, 2)
    }
}

final class CarouselAndConversationExtensionTests: MediaTestCase {
    /// The first attachment and the first intent of a process wait for services of the system. In a simulator that has just started on a
    /// slow machine that alone passes the 10 seconds given to the extension, so it is done before they count.
    override class func setUp() {
        super.setUp()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("push-first-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try? Data("picture".utf8).write(to: file)
        _ = try? UNNotificationAttachment(identifier: "first", url: file, options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"])
        if let one = PushMessage(userInfo: ["push": ["id": "first", "conversation": ["id": "first", "sender": ana]]])?.conversation?.intent(text: "Hi", face: Data([1])) {
            _ = PushConversation.put(one, on: UNMutableNotificationContent())
        }
    }

    private let world = World()
    private let categories = FakeCategories(["APP"])

    private func show(_ push: [String: Any], draws: Bool = true, mediaTime: TimeInterval = 5, thread: String = "") async throws -> (UNNotificationContent, [INSendMessageIntent]) {
        let service = TestedExtension()
        let (loader, donated, delivered) = (downloader, Box<INSendMessageIntent>(), Box<UNNotificationContent>())
        service.parts = .init(
            worker: ServiceExtensionWorker(
                secrets: world.secrets, transport: world.server, download: { await loader.fetch($0, $1) }, mediaTime: mediaTime),
            categories: categories, sweep: {}, stayAwake: { stayingAwake(while: $0) }, drawsCarousel: { draws }, donate: { donated.add($0) })
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.threadIdentifier, content.userInfo) = ("Hi", "there", thread, ["push": push])
        let done = expectation(description: "delivered")
        service.didReceive(UNNotificationRequest(identifier: "r", content: content, trigger: nil)) {
            delivered.add($0)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
        // As the system does: it keeps the extension until it has answered.
        withExtendedLifetime(service) {}
        return (try XCTUnwrap(delivered.all.last), donated.all)
    }

    func testACarouselHasItsCategoryOnlyWhereItIsDrawn() async throws {
        let button = ["id": "see", "text": "See"]
        let push: [String: Any] = ["id": "m1", "image": url("i.png").absoluteString, "carousel": pictures, "buttons": [button]]
        StubWeb.serve([url("i.png").absoluteString: .init()])
        var (content, _) = try await show(push)
        XCTAssertEqual(content.categoryIdentifier, "push.carousel")
        XCTAssertEqual(content.attachments.map(\.identifier), ["image"], "the small one, before it is opened")
        XCTAssertEqual(categories.names, ["APP", "push.carousel"])
        (content, _) = try await show(push, draws: false)
        XCTAssertTrue(content.categoryIdentifier.hasPrefix(PushMessage.categoryPrefix))
        (content, _) = try await show(["id": "m1", "buttons": [button]])
        XCTAssertTrue(content.categoryIdentifier.hasPrefix(PushMessage.categoryPrefix))
    }

    /// The photo never comes.
    private func slow(mediaTime: TimeInterval) -> TestedExtension {
        let service = TestedExtension()
        service.parts = .init(
            worker: ServiceExtensionWorker(secrets: world.secrets, transport: world.server, download: { _, _ in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                return nil
            }, mediaTime: mediaTime),
            categories: categories, sweep: {}, stayAwake: { stayingAwake(while: $0) }, drawsCarousel: { false }, donate: { _ in })
        return service
    }

    func testTheButtonsOfAChatDoNotWaitForThePhoto() async throws {
        let sender = ["id": "u7", "name": "Ana", "image": "https://example.com/ana.png"]
        let content = UNMutableNotificationContent()
        content.userInfo = ["push": [
            "id": "m1", "conversation": ["id": "c1", "sender": sender] as [String: Any], "buttons": [["id": "a", "text": "Answer", "reply": true]],
        ] as [String: Any]]
        let request = UNNotificationRequest(identifier: "r", content: content, trigger: nil)

        // The time of the system runs out.
        var service = slow(mediaTime: 60)
        let delivered = Box<UNNotificationContent>()
        service.didReceive(request) { delivered.add($0) }
        for _ in 0..<500 where categories.names.count < 2 { try await Task.sleep(nanoseconds: 2_000_000) }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(delivered.all.isEmpty)
        service.serviceExtensionTimeWillExpire()
        XCTAssertEqual(delivered.all.count, 1)
        XCTAssertTrue(try XCTUnwrap(delivered.all.first).categoryIdentifier.hasPrefix(PushMessage.categoryPrefix))

        // The time of the photo runs out before.
        service = slow(mediaTime: 0.1)
        let done = expectation(description: "delivered")
        service.didReceive(request) {
            delivered.add($0)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertTrue(try XCTUnwrap(delivered.all.last).categoryIdentifier.hasPrefix(PushMessage.categoryPrefix))
    }

    func testAMessageOfAChatSaysWhoWrites() async throws {
        let photo = url("ana.png").absoluteString
        let push: [String: Any] = ["id": "m1", "conversation": ["id": "c1", "sender": ["id": "u7", "name": "Ana", "image": photo]] as [String: Any]]
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        StubWeb.serve([photo: .init(chunks: [png])])
        var (content, donated) = try await show(push)
        XCTAssertEqual(content.threadIdentifier, "c1")
        XCTAssertEqual(donated.map(\.content), ["there"])
        XCTAssertEqual(donated.first?.sender?.displayName, "Ana")
        XCTAssertNotNil(donated.first?.sender?.image)
        XCTAssertTrue(files.isEmpty, "\(files)")

        // A photo that is none, and a message with a group of its own.
        StubWeb.serve([photo: .init()])
        (content, donated) = try await show(push, thread: "mine")
        XCTAssertEqual(content.threadIdentifier, "mine")
        XCTAssertEqual(donated.count, 1)
        XCTAssertNil(donated.first?.sender?.image)
        XCTAssertTrue(files.isEmpty, "\(files)")
        (_, donated) = try await show(["id": "m1"])
        XCTAssertTrue(donated.isEmpty)
    }
}
