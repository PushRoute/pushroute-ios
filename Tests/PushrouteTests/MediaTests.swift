import Foundation
import UserNotifications
import XCTest

@testable import Pushroute

/// Pages of the web made for the tests, behind the real URLSession.
final class StubWeb: URLProtocol, @unchecked Sendable {
    struct Page {
        var status = 200
        var type: String? = "image/png"
        /// What is announced. Nil: nothing is.
        var length: Int?
        var chunks: [Data] = [Data("picture".utf8)]
        /// Before each chunk.
        var pause: TimeInterval = 0
        /// Never ends by itself.
        var hangs = false
        var redirect: String?
        var breaks = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var pages: [String: Page] = [:]
    nonisolated(unsafe) private static var asked: [String] = []
    nonisolated(unsafe) private static var sent: [String: Int] = [:]

    static func serve(_ new: [String: Page]) { lock.guarded { (pages, asked, sent) = (new, [], [:]) } }
    static var requests: [String] { lock.guarded { asked } }
    static func bytesSent(_ address: String) -> Int { lock.guarded { sent[address] ?? 0 } }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubWeb.self]
        return configuration
    }

    private let stopLock = NSLock()
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { stopLock.guarded { isStopped = true } }

    override func startLoading() {
        let address = request.url!.absoluteString
        let page = Self.lock.guarded { () -> Page? in
            Self.asked.append(address)
            return Self.pages[address]
        }
        guard let page else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        Thread.detachNewThread { [self] in
            var headers: [String: String] = [:]
            if let type = page.type { headers["Content-Type"] = type }
            if let length = page.length { headers["Content-Length"] = "\(length)" }
            let target = page.redirect.map { URL(string: $0)! }
            if let target { headers["Location"] = target.absoluteString }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: target == nil ? page.status : 302, httpVersion: "HTTP/1.1", headerFields: headers)!
            if let target {
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in page.chunks {
                if page.pause > 0 { Thread.sleep(forTimeInterval: page.pause) }
                if stopLock.guarded({ isStopped }) { return }
                Self.lock.guarded { Self.sent[address, default: 0] += chunk.count }
                client?.urlProtocol(self, didLoad: chunk)
            }
            if page.hangs { return }
            if page.breaks {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            } else {
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }
}

class MediaTestCase: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("push-media-tests-\(UUID().uuidString)", isDirectory: true)
    lazy var downloader = MediaDownloader(configuration: { StubWeb.configuration }, directory: directory)
    var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted() }

    override func tearDown() {
        StubWeb.serve([:])
        try? FileManager.default.removeItem(at: directory)
    }

    func url(_ name: String) -> URL { URL(string: "https://media.test/\(name)")! }

    /// Deleting follows the answer, on another queue.
    func assertNoFiles(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<100 where !files.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(files, [], file: file, line: line)
    }
}

final class DownloadTests: MediaTestCase {
    func testTheFileHasWhatCameAndTheExtensionOfItsContentType() async throws {
        let cases: [(String, MediaKind, String?, String)] = [
            ("a", .image, "image/jpeg", "jpg"), ("a.jpg", .image, "image/png", "png"), ("a", .image, "IMAGE/GIF; x=y", "gif"),
            ("v", .video, "video/mp4", "mp4"), ("s", .audio, "audio/mpeg", "mp3"), ("s", .audio, "audio/mp4", "m4a"),
            ("s", .audio, "audio/wav", "wav"), ("s", .audio, "audio/x-wav", "wav"),
            // A server that does not know: the address tells.
            ("b.JPEG", .image, "application/octet-stream", "jpg"), ("b.mp4?x=1", .video, "binary/octet-stream", "mp4"),
            ("c.png", .image, nil, "png"),
        ]
        for (name, kind, type, expected) in cases {
            StubWeb.serve([url(name).absoluteString: .init(type: type, length: 7, chunks: [Data("pic".utf8), Data("ture".utf8)])])
            let fetched = await downloader.fetch(url(name), kind)
            let file = try XCTUnwrap(fetched, "\(name) \(type ?? "none")")
            XCTAssertEqual(file.url.pathExtension, expected)
            XCTAssertEqual(try Data(contentsOf: file.url), Data("picture".utf8))
            XCTAssertNotNil(file.attachment(), "the system takes it")
            try FileManager.default.removeItem(at: file.url)
        }
        XCTAssertEqual(files, [])
    }

    func testWhatTheSystemWouldNotShowIsRefusedBeforeItIsFetched() async {
        let cases: [(String, MediaKind, String)] = [
            ("a.png", .image, "text/html"), ("a.png", .image, "image/svg+xml"), ("a.webp", .image, "image/webp"),
            ("a.mp4", .video, "image/png"), ("a.png", .image, "video/mp4"), ("a.mp3", .audio, "video/mp4"),
            ("a.webm", .video, "video/webm"), ("a.ogg", .audio, "audio/ogg"), ("a", .image, "application/octet-stream"),
            ("a.html", .image, "application/octet-stream"),
        ]
        for (name, kind, type) in cases {
            StubWeb.serve([url(name).absoluteString: .init(type: type)])
            let file = await downloader.fetch(url(name), kind)
            XCTAssertNil(file, "\(type) as \(kind)")
        }
        await assertNoFiles()
    }

    func testAnAnswerThatIsNotTheFile() async {
        for page in [
            StubWeb.Page(status: 404), .init(status: 500), .init(status: 206), .init(chunks: []), .init(length: 100, breaks: true),
        ] {
            StubWeb.serve([url("a.png").absoluteString: page])
            let file = await downloader.fetch(url("a.png"), .image)
            XCTAssertNil(file, "\(page)")
        }
        let nowhere = await downloader.fetch(url("nowhere.png"), .image)
        XCTAssertNil(nowhere)
        await assertNoFiles()
    }

    func testTooLargeByWhatItAnnounces() async {
        for kind in [MediaKind.image, .video, .audio] {
            let type = ["image": "image/png", "video": "video/mp4", "audio": "audio/wav"][kind.rawValue]
            StubWeb.serve([url("big").absoluteString: .init(
                type: type, length: Int(kind.maxBytes) + 1, chunks: Array(repeating: Data(count: 1000), count: 20), pause: 0.05)])
            let file = await downloader.fetch(url("big"), kind)
            XCTAssertNil(file)
            // The session may wait for the first bytes before it hands the answer over.
            XCTAssertLessThan(StubWeb.bytesSent(url("big").absoluteString), 5000, "the rest is not fetched")
        }
        await assertNoFiles()
    }

    func testTooLargeWithoutSayingSoStopsOnTheWay() async {
        let chunk = Data(count: 1024 * 1024)
        StubWeb.serve([url("a").absoluteString: .init(type: "audio/mpeg", chunks: Array(repeating: chunk, count: 60), pause: 0.02)])
        let file = await downloader.fetch(url("a"), .audio)
        XCTAssertNil(file)
        XCTAssertLessThan(StubWeb.bytesSent(url("a").absoluteString), 60 * chunk.count)
        await assertNoFiles()

        // The limit itself is taken, by the SDK and by the system.
        StubWeb.serve([url("a").absoluteString: .init(type: "audio/mpeg", chunks: Array(repeating: chunk, count: 5))])
        let whole = await downloader.fetch(url("a"), .audio)
        XCTAssertNotNil(whole?.attachment())
    }

    func testOnlyHttpsAlsoAfterARedirection() async {
        for address in ["http://media.test/a.png", "ftp://media.test/a.png", "file:///etc/hosts", "data:image/png;base64,AA"] {
            StubWeb.serve([address: .init()])
            let file = await downloader.fetch(URL(string: address)!, .image)
            XCTAssertNil(file)
            XCTAssertEqual(StubWeb.requests, [], address)
        }
        StubWeb.serve([
            url("a.png").absoluteString: .init(redirect: "http://media.test/plain.png"), "http://media.test/plain.png": .init(),
        ])
        let plain = await downloader.fetch(url("a.png"), .image)
        XCTAssertNil(plain)
        XCTAssertEqual(StubWeb.requests, [url("a.png").absoluteString], "it was not followed")

        StubWeb.serve([
            url("a.png").absoluteString: .init(redirect: url("b.png").absoluteString), url("b.png").absoluteString: .init(),
        ])
        let secure = await downloader.fetch(url("a.png"), .image)
        XCTAssertNotNil(secure)
    }

    func testACanceledDownloadLeavesNothing() async {
        StubWeb.serve([url("a.png").absoluteString: .init(hangs: true)])
        let (loader, address) = (downloader, url("a.png"))
        for wait in [UInt64(0), 100_000_000] {
            let task = Task { await loader.fetch(address, .image) }
            try? await Task.sleep(nanoseconds: wait)
            task.cancel()
            let file = await task.value
            XCTAssertNil(file)
        }
        await assertNoFiles()
    }

    func testOldFilesAreSweptAndTheRestStays() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Int(Date().timeIntervalSince1970)
        for name in ["\(now - 5000)-a.png", "\(now - 10)-b.png", "odd"] { try Data([1]).write(to: directory.appendingPathComponent(name)) }
        downloader.sweep()
        XCTAssertEqual(files, ["\(now - 10)-b.png"])
    }
}

/// The app's categories, in memory.
final class FakeCategories: CategoryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var categories: Set<UNNotificationCategory> = []
    private var shown: [String] = []
    private var _isStuck = false

    init(_ names: [String] = [], shown: [String] = []) {
        categories = Set(names.map { UNNotificationCategory(identifier: $0, actions: [], intentIdentifiers: [], options: []) })
        self.shown = shown
    }

    var names: Set<String> { lock.guarded { Set(categories.map(\.identifier)) } }
    func category(_ name: String) -> UNNotificationCategory? { lock.guarded { categories.first { $0.identifier == name } } }
    func all() async -> Set<UNNotificationCategory> {
        // Long enough for two at once to step on each other.
        try? await Task.sleep(nanoseconds: 1_000_000)
        return lock.guarded { categories }
    }
    func set(_ new: Set<UNNotificationCategory>) { lock.guarded { categories = new } }
    func inUse() async -> [String] { lock.guarded { shown } }
}

/// The extension itself, with the web, the server and the categories of the tests.
final class TestedExtension: PushNotificationServiceExtension {
    var parts: Parts!
    var changed = 0
    var title: String?
    override func makeParts() -> Parts { parts }
    override var replySendTitle: String { title ?? super.replySendTitle }
    override func willDeliver(_ content: UNMutableNotificationContent, message: PushMessage?) { changed += 1 }
}

final class ExtensionTests: MediaTestCase {
    private let world = World()
    private let categories = FakeCategories(["APP"])
    private let delivered = Box<UNNotificationContent>()

    private func make(mediaTime: TimeInterval = 5, transport: (any PushTransport)? = nil) -> TestedExtension {
        let service = TestedExtension()
        let loader = downloader
        service.parts = .init(
            worker: ServiceExtensionWorker(
                secrets: world.secrets, transport: transport ?? world.server, download: { await loader.fetch($0, $1) },
                mediaTime: mediaTime),
            categories: categories, sweep: { loader.sweep() }, stayAwake: { stayingAwake(while: $0) })
        return service
    }

    private func start(_ service: TestedExtension, _ push: [String: Any]?) -> XCTestExpectation {
        let content = UNMutableNotificationContent()
        content.title = "Hi"
        if let push { content.userInfo = ["push": push] }
        let done = expectation(description: "delivered")
        let box = delivered
        service.didReceive(UNNotificationRequest(identifier: "r", content: content, trigger: nil)) {
            box.add($0)
            done.fulfill()
        }
        return done
    }

    @discardableResult
    private func show(_ push: [String: Any], mediaTime: TimeInterval = 5) async throws -> UNNotificationContent {
        let service = make(mediaTime: mediaTime)
        await fulfillment(of: [start(service, push)], timeout: 10)
        XCTAssertEqual(service.changed, 1)
        return try XCTUnwrap(delivered.all.last)
    }

    private var both: [String: Any] { ["id": "m1", "video": url("v.mp4").absoluteString, "image": url("i.png").absoluteString] }

    func testTheVideoIsShownAndTheImageIsThrownAway() async throws {
        StubWeb.serve([
            url("v.mp4").absoluteString: .init(type: "video/mp4", pause: 0.2), url("i.png").absoluteString: .init(),
        ])
        let content = try await show(both)
        XCTAssertEqual(content.attachments.map(\.identifier), ["video"])
        XCTAssertEqual(content.title, "Hi")
        XCTAssertEqual(Set(StubWeb.requests).count, 2, "the image started alongside")
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].hasSuffix(".mp4"))
    }

    func testTheTextOfTheMessageShowsWhenTheAppLacksTheOneThatItNames() async throws {
        let service = make()
        let content = UNMutableNotificationContent()
        content.title = "order_title"
        content.userInfo = [
            "aps": ["alert": ["title-loc-key": "order_title", "body": "there"]], "push": ["id": "m1", "texts": ["title": "Hi"]],
        ]
        let done = expectation(description: "delivered")
        let box = delivered
        service.didReceive(UNNotificationRequest(identifier: "r", content: content, trigger: nil)) {
            box.add($0)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
        XCTAssertEqual(delivered.all.last?.title, "Hi")
    }

    func testASoundGoesBeforeTheImageAndAfterAVideo() async throws {
        let sound: [String: Any] = ["id": "m1", "audio": url("s.mp3").absoluteString, "image": url("i.png").absoluteString]
        StubWeb.serve([
            url("v.mp4").absoluteString: .init(type: "video/mp4"), url("s.mp3").absoluteString: .init(type: "audio/mpeg"),
            url("i.png").absoluteString: .init(),
        ])
        var content = try await show(sound)
        XCTAssertEqual(content.attachments.map(\.identifier), ["audio"])
        content = try await show(sound.merging(both) { $1 })
        XCTAssertEqual(content.attachments.map(\.identifier), ["video"])
    }

    func testAVideoThatCannotBeFallsBackToTheImage() async throws {
        for video in [
            StubWeb.Page(status: 404), .init(type: "text/html"), .init(type: "video/mp4", length: 60 * 1024 * 1024),
            .init(type: "video/mp4", redirect: "http://media.test/v.mp4"), .init(type: "video/mp4", breaks: true),
        ] {
            // The image is the slow one: it is waited for.
            StubWeb.serve([url("v.mp4").absoluteString: video, url("i.png").absoluteString: .init(pause: 0.1)])
            let content = try await show(both)
            XCTAssertEqual(content.attachments.map(\.identifier), ["image"], "\(video)")
        }
        // One whose address is not even asked for.
        StubWeb.serve([url("i.png").absoluteString: .init()])
        let content = try await show(both.merging(["video": "http://media.test/v.mp4"]) { $1 })
        XCTAssertEqual(content.attachments.map(\.identifier), ["image"])
        XCTAssertEqual(StubWeb.requests, [url("i.png").absoluteString])
    }

    func testAVideoThatTakesTooLongFallsBackToTheImage() async throws {
        StubWeb.serve([url("v.mp4").absoluteString: .init(type: "video/mp4", hangs: true), url("i.png").absoluteString: .init()])
        let before = Date()
        let content = try await show(both, mediaTime: 0.5)
        XCTAssertEqual(content.attachments.map(\.identifier), ["image"])
        XCTAssertLessThan(Date().timeIntervalSince(before), 3)
        for _ in 0..<100 where files.count > 1 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(files.count, 1, "nothing is left of the video")
    }

    func testWithoutAnythingToShowItIsDeliveredAllTheSame() async throws {
        _ = await world.launch()
        StubWeb.serve([url("i.png").absoluteString: .init(hangs: true)])
        let content = try await show(both.merging(["receipt": true]) { $1 }, mediaTime: 0.3)
        XCTAssertEqual(content.attachments, [])
        XCTAssertEqual(content.title, "Hi")
        XCTAssertEqual(world.server.events, ["m1 received"], "the arrival does not depend on the media")
        await assertNoFiles()
    }

    func testWhenTheSystemsTimeEndsTheBestSoFarIsDeliveredOnce() async throws {
        StubWeb.serve([url("v.mp4").absoluteString: .init(type: "video/mp4", hangs: true), url("i.png").absoluteString: .init()])
        let service = make(mediaTime: 30)
        let done = start(service, both.merging(["buttons": [["id": "yes", "text": "Yes"]]] as [String: Any]) { $1 })
        // The image is there, and the video is still on its way.
        for _ in 0..<300 where !files.contains(where: { $0.hasSuffix(".png") }) { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(delivered.all.count, 0)
        service.serviceExtensionTimeWillExpire()
        XCTAssertEqual(delivered.all.count, 1, "before it returns")
        await fulfillment(of: [done], timeout: 1)
        XCTAssertEqual(delivered.all[0].attachments.map(\.identifier), ["image"])
        XCTAssertTrue(delivered.all[0].categoryIdentifier.hasPrefix("push.buttons."))
        XCTAssertEqual(service.changed, 1)
        service.serviceExtensionTimeWillExpire()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(delivered.all.count, 1)
        XCTAssertEqual(files.count, 1)
    }

    func testConfirmingNeverDelaysShowing() async throws {
        _ = await world.launch()
        let server = SlowTransport()
        let service = make(transport: server)
        await fulfillment(of: [start(service, ["id": "m1", "receipt": true])], timeout: 2)
        XCTAssertEqual(server.finished, 0, "it was shown while the server had not answered")
        server.release()
        for _ in 0..<200 where server.finished == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(server.finished, 1, "and it was confirmed afterwards")
    }

    func testANotificationOfSomeoneElsePassesUntouched() async {
        let service = make()
        let done = start(service, nil)
        XCTAssertEqual(delivered.all.count, 1, "at once")
        await fulfillment(of: [done], timeout: 1)
        XCTAssertEqual(delivered.all[0].attachments, [])
        XCTAssertEqual(delivered.all[0].categoryIdentifier, "")
        XCTAssertEqual(categories.names, ["APP"])
        XCTAssertEqual(StubWeb.requests, [])
    }

    func testTheButtonsAreRegisteredBesideTheAppsOwn() async throws {
        let service = make()
        service.title = "Mandar"
        let done = start(service, ["id": "m1", "buttons": [
            ["id": "open", "text": "Open", "url": "myapp://x", "icon": "star.fill"],
            ["id": "answer", "text": "Answer", "reply": true, "placeholder": "Your answer"],
            ["id": "no", "text": "No", "destructive": true],
        ]])
        await fulfillment(of: [done], timeout: 5)
        let name = delivered.all[0].categoryIdentifier
        XCTAssertEqual(categories.names, ["APP", name])
        let actions = try XCTUnwrap(categories.category(name)).actions
        XCTAssertEqual(actions.map(\.identifier), ["open", "answer", "no"])
        XCTAssertEqual(actions.map(\.options), [[.foreground], [], [.destructive]], "only the one with an address opens the app")
        XCTAssertNotNil(actions[0].icon)
        let reply = try XCTUnwrap(actions[1] as? UNTextInputNotificationAction)
        XCTAssertEqual(reply.textInputButtonTitle, "Mandar")
        XCTAssertEqual(reply.textInputPlaceholder, "Your answer")
        XCTAssertFalse(actions[2] is UNTextInputNotificationAction)
    }
}

/// A server that does not answer until it is told to.
final class SlowTransport: PushTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false, count = 0
    var finished: Int { lock.guarded { count } }
    func release() { lock.guarded { isOpen = true } }
    func send(_ request: URLRequest) async throws -> HTTPAnswer {
        while !lock.guarded({ isOpen }) { try await Task.sleep(nanoseconds: 5_000_000) }
        lock.guarded { count += 1 }
        return HTTPAnswer(status: 204)
    }
}

final class CategoryTests: XCTestCase {
    private func category(_ name: String) -> UNNotificationCategory {
        UNNotificationCategory(identifier: PushMessage.categoryPrefix + name, actions: [], intentIdentifiers: [], options: [])
    }
    private func ours(_ range: Range<Int>) -> [String] { range.map { PushMessage.categoryPrefix + "\($0)" } }

    func testTheyDoNotPileUpAndThoseOnScreenStay() async {
        let shown = [PushMessage.categoryPrefix + "3", "APP", PushMessage.categoryPrefix + "7"]
        let store = FakeCategories(["APP", "OTHER"] + ours(0..<40), shown: shown)
        await ButtonCategories().register(category("new"), in: store)
        XCTAssertEqual(store.names, ["APP", "OTHER", "push.buttons.3", "push.buttons.7", "push.buttons.new"])
    }

    func testNotEvenWithEveryOneOnScreen() async {
        let store = FakeCategories(["APP"] + ours(0..<45), shown: ours(0..<45))
        let buttons = ButtonCategories()
        for index in 100..<110 {
            await buttons.register(category("\(index)"), in: store)
            XCTAssertLessThanOrEqual(store.names.count, ButtonCategories.limit + 1)
            XCTAssertTrue(store.names.isSuperset(of: ["APP", "push.buttons.0", "push.buttons.\(index)"]), "the newest stay")
        }
        XCTAssertTrue(store.names.contains("push.buttons.100"), "registered a moment ago, and maybe not on screen yet")
    }

    func testSeveralAtOnceDoNotEraseEachOther() async {
        let (store, buttons) = (FakeCategories(["APP"]), ButtonCategories())
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                let one = category("\(index)")
                group.addTask { await buttons.register(one, in: store) }
            }
        }
        XCTAssertEqual(store.names, Set(["APP"] + ours(0..<20)))
    }

    func testTheTitleOfSendFollowsTheSystem() {
        let cases: [([String], String)] = [
            (["es-MX", "en"], "Enviar"), (["en-GB"], "Send"), (["pt_BR"], "Enviar"), (["zh-Hans-CN"], "发送"), (["zh-Hant-TW"], "傳送"),
            (["zh-HK"], "傳送"), (["zh"], "发送"), (["xx", "fr-CA"], "Envoyer"), (["xx"], "Send"), ([], "Send"), ([""], "Send"),
        ]
        for (languages, text) in cases { XCTAssertEqual(SendTitle.text(for: languages), text, "\(languages)") }
        let reply = PushMessage(userInfo: ["push": ["id": "m", "buttons": [["id": "r", "text": "R", "reply": true] as [String: Any]]]])!
        XCTAssertNotEqual(reply.buttonCategory(sendTitle: "Send"), reply.buttonCategory(sendTitle: "Enviar"))
    }
}
