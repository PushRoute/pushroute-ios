import Foundation
import Network
import XCTest

@testable import Pushroute

/// What a firewall or a proxy answers in the place of the server.
final class SlowDownTests: XCTestCase {
    private let json = Data(#"{"error":"too many requests: try later","code":"slow_down"}"#.utf8)
    private let html = Data("<html><body>429 Too Many Requests</body></html>".utf8)

    func testA429KeepsEverythingAndNobodyIsCalledBeforeTheTimeItAsksFor() async {
        for body in [json, html, Data()] {
            let world = World()
            let core = await world.launch()
            world.server.clearCalls()
            world.server.answer("PATCH /device/tags", HTTPAnswer(body: body, status: 429, retryAfter: "300"))
            core.changeTags(set: ["plan": "pro"])
            await core.waitUntilIdle()
            core.setGroup("offers", joined: true)
            core.trackOutcome("signup", value: nil, id: nil)
            // Each return to the app, and the app opened again.
            for _ in 0..<5 { await core.refresh() }
            await core.waitUntilIdle()
            world.clock.advance(300)
            let next = await world.launch()
            XCTAssertEqual(world.server.lines, ["PATCH /device/tags"], "300 seconds are the least, and half of half as much the spread")
            XCTAssertEqual(next.state.tags, ["plan": "pro"])
            XCTAssertTrue(next.state.hasPendingChanges)

            world.clock.advance(76)
            await sync(next)
            XCTAssertEqual(world.server.lines, ["PATCH /device/tags", "PATCH /device/tags", "PUT /device/groups/offers", "POST /device/outcomes"])
            XCTAssertFalse(next.state.hasPendingChanges)
        }
    }

    func testAnArrivalWaitsLikeTheRestAndIsSaidOnce() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        let silent: (String) -> [AnyHashable: Any] = { ["aps": ["content-available": 1], "push": ["id": $0, "receipt": true]] }
        world.server.answer("POST /messages/m1/received", HTTPAnswer(body: json, status: 429, retryAfter: "300"))
        core.arrivedInBackground(userInfo: silent("m1"))
        await core.waitUntilIdle()
        core.arrivedInBackground(userInfo: silent("m1"))
        core.arrivedInBackground(userInfo: silent("m2"))
        await core.waitUntilIdle()
        XCTAssertEqual(world.server.lines, ["POST /messages/m1/received"])
        world.clock.advance(450)
        await world.launch()
        XCTAssertEqual(world.server.lines, ["POST /messages/m1/received", "POST /messages/m1/received", "POST /messages/m2/received"])
        XCTAssertEqual(world.server.events.filter { $0.hasSuffix("received") }, ["m1 received", "m2 received"])
    }

    func testAnArrivalTooOldToMatterIsNotSaid() async {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.offline = true
        core.arrivedInBackground(userInfo: ["aps": ["content-available": 1], "push": ["id": "m1", "receipt": true]])
        await core.waitUntilIdle()
        world.server.offline = false
        world.clock.advance(7 * 86_400)
        await world.launch()
        XCTAssertFalse(world.server.lines.contains("POST /messages/m1/received"))
    }

    func testItComesBackByItselfWhenTheTimeIsOver() async {
        let world = World()
        let environment = PushCore.Environment(
            storage: world.storage, secrets: { [secrets = world.secrets] _ in secrets }, transport: world.server, system: world.system,
            retryDelay: { _ in 0.01 }, jitter: { 0 }, deliver: { $0() })
        world.server.answer("PUT /device", HTTPAnswer(body: json, status: 429, retryAfter: "1"))
        let core = PushCore(environment: environment)
        let start = Date()
        core.configure(PushConfiguration(appId: "demo", appKey: "pk_demo", baseURL: world.baseURL))
        await core.refresh()
        let synced = await core.synced(timeout: 10)
        XCTAssertTrue(synced)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(world.server.lines, ["PUT /device", "PUT /device"])
    }

    func testHowLongToWait() {
        let now = Date(timeIntervalSince1970: 1_445_412_420)
        func wait(_ header: String?) -> TimeInterval? { ServerRefusal(HTTPAnswer(status: 429, retryAfter: header)).wait(from: now) }
        XCTAssertEqual(wait("300"), 300)
        XCTAssertEqual(wait(" 0 "), 0)
        XCTAssertEqual(wait("Wed, 21 Oct 2015 07:28:00 GMT"), 60)
        XCTAssertEqual(wait("Wed, 21 Oct 2015 07:00:00 GMT"), 0, "already over")
        for odd in [nil, "", "soon", "-5", "1.5", "٣", String(repeating: "9", count: 5000)] as [String?] { XCTAssertNil(wait(odd), odd ?? "none") }
    }

    func testAnOddHeaderNeitherLoopsNorSilencesForEver() async {
        for (header, quiet, over) in [(nil, 74.0, 2.0), ("0", 1, 1), ("99999999999999999999", 86_399, 2)] as [(String?, TimeInterval, TimeInterval)] {
            let world = World()
            let core = await world.launch()
            world.server.clearCalls()
            world.server.answer("PUT /device/groups", HTTPAnswer(status: 429, retryAfter: header))
            core.setGroup("a", joined: true)
            await core.waitUntilIdle()
            world.clock.advance(quiet)
            await sync(core)
            XCTAssertEqual(world.server.calls.count, 1, header ?? "none")
            world.clock.advance(over)
            await sync(core)
            XCTAssertEqual(world.device.groups, ["a"], header ?? "none")
        }
    }

    func testAClockSetBackDoesNotMakeItLonger() async {
        let world = World()
        let core = await world.launch()
        world.server.answer("PUT /device/groups", HTTPAnswer(status: 429, retryAfter: "300"))
        core.setGroup("a", joined: true)
        await core.waitUntilIdle()
        world.clock.advance(-10 * 86_400)
        await sync(core)
        XCTAssertEqual(world.device.groups, ["a"])
    }

    func testWhatStandsInBetweenIsLaterAndNotARefusal() async {
        let html = html
        for (status, body) in [(403, html), (403, Data()), (403, Data(#"{"code":"blocked"}"#.utf8)), (302, html), (307, Data()), (405, html), (451, html), (502, html), (503, html)] {
            for call in ["PUT /device/groups", "PATCH /device/tags", "PUT /device"] {
                let world = World()
                let core = world.process()
                let seen = Refusals()
                core.onRefusal { seen.add($0) }
                core.setGroup("a", joined: true)
                core.changeTags(set: ["b": 1])
                world.server.answer(call, HTTPAnswer(body: body, status: status))
                await world.start(core)
                XCTAssertTrue(core.state.hasPendingChanges, "\(status) to \(call)")
                await sync(core)
                XCTAssertFalse(core.state.hasPendingChanges, "\(status) to \(call)")
                XCTAssertEqual(world.device.groups, ["a"])
                XCTAssertEqual(seen.all, [])
                XCTAssertEqual(world.server.devices.count, 1)
            }
        }
    }

    func testANetworkThatStopsTheTagsLetsTheRestPass() async {
        let world = World()
        // Made before the SDK is set up, so that all goes in one pass.
        let core = world.process()
        world.server.answer("PATCH /device/tags", HTTPAnswer(body: html, status: 403))
        core.changeTags(set: ["a": 1])
        core.setGroup("g", joined: true)
        core.trackOutcome("signup", value: nil, id: nil)
        await world.start(core)
        XCTAssertEqual(world.device.groups, ["g"])
        XCTAssertEqual(core.state.tags, ["a": 1])
        XCTAssertTrue(core.state.hasPendingChanges)
        await sync(core)
        XCTAssertEqual(world.device.tags as NSDictionary, ["a": 1])
    }

    func testErasingWaitsToo() async throws {
        let world = World()
        let core = await world.launch()
        world.server.clearCalls()
        world.server.answer("DELETE /device", HTTPAnswer(body: json, status: 429, retryAfter: "300"))
        for _ in 0..<3 {
            do {
                try await core.erase()
                XCTFail("it must throw")
            } catch {
                XCTAssertEqual(error as? PushError, .refused(status: 429))
            }
        }
        XCTAssertEqual(world.server.lines, ["DELETE /device"])
        world.clock.advance(400)
        try await core.erase()
        XCTAssertTrue(world.server.devices.isEmpty)
    }

    // MARK: The real client

    func testARedirectionIsNotFollowedAndTheSecretStaysHere() async throws {
        for status in ["301 Moved Permanently", "302 Found", "307 Temporary Redirect", "308 Permanent Redirect"] {
            let server = try await LocalServer("HTTP/1.1 \(status)\r\nLocation: /elsewhere\r\nRetry-After: 7\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            let installation = Installation.new(appId: "demo", appKey: "pk", baseURL: "http://127.0.0.1:\(server.port)")
            let answer = await PushServer(installation: installation, transport: URLSessionTransport()).send("PUT", ["device"], Data("{}".utf8))
            guard case let .failure(failure) = answer, case let .refused(refusal) = failure else { return XCTFail("\(answer)") }
            XCTAssertEqual(refusal.status, Int(status.prefix(3)))
            XCTAssertEqual(refusal.retryAfter, "7")
            XCTAssertTrue(failure.isTransient)
            XCTAssertEqual(server.requests.count, 1)
            XCTAssertTrue(server.requests[0].hasPrefix("PUT /v1/apps/demo/device "))
            XCTAssertTrue(server.requests[0].contains("User-Agent: \(URLSessionTransport.userAgent)\r\n"))
            server.stop()
        }
    }

    func testAnAnswerThatNeverEndsIsLeft() async throws {
        let installation = { (port: UInt16) in Installation.new(appId: "demo", appKey: "pk", baseURL: "http://127.0.0.1:\(port)") }
        // More than any answer of the platform.
        let endless = try await LocalServer("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n\"" + String(repeating: "a", count: URLSessionTransport.maxAnswer + 10) + "\"")
        let big = await PushServer(installation: installation(endless.port), transport: URLSessionTransport()).send("GET", ["device"])
        XCTAssertEqual(big, .failure(.offline))
        endless.stop()

        // One that says it has more, and does not send it.
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForResource = 1
        let held = try await LocalServer("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n{", closes: false)
        let slow = await PushServer(installation: installation(held.port), transport: URLSessionTransport(session: URLSession(configuration: settings)))
            .send("GET", ["device"])
        XCTAssertEqual(slow, .failure(.offline))
        held.stop()
        XCTAssertEqual(URLSessionTransport.session.configuration.timeoutIntervalForResource, 60)
    }

    func testOrdinaryRetriesWaitUpToHalfAsLongAgainAtRandom() async {
        let world = World()
        world.retryDelay = { 30 * pow(2, Double($0)) }
        world.server.answer("PUT /device", with: 500)
        let core = await world.launch()
        // A fixed jitter of 0.5: a quarter more than 30 seconds.
        XCTAssertTrue(world.logs.lines.contains { $0.1 == "trying again in 38 seconds" }, "\(world.logs.lines.map(\.1))")

        world.server.offline = true
        await sync(core)
        XCTAssertTrue(world.logs.lines.contains { $0.1 == "trying again in 75 seconds" }, "\(world.logs.lines.map(\.1))")
    }

    /// The podspec is the only file that has the number apart from the SDK.
    func testTheVersionInEveryCallIsTheOneOfThePodspec() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let podspec = try String(contentsOf: root.appendingPathComponent("Pushroute.podspec"), encoding: .utf8)
        XCTAssertTrue(podspec.contains("s.version = '\(URLSessionTransport.version)'"))
        XCTAssertEqual(URLSessionTransport.userAgent, "pushroute-ios/\(URLSessionTransport.version)")
    }

    func testTheTextOfARefusalIsReadFromAServerOfNowAndOfBefore() {
        func text(_ body: String) -> String? { ServerRefusal(HTTPAnswer(body: Data(body.utf8), status: 400, retryAfter: nil)).text }
        XCTAssertEqual(text(#"{"detail":"now","error":"before"}"#), "now")
        XCTAssertEqual(text(#"{"error":"before"}"#), "before")
    }
}

/// Answers the same to every request, over a real socket.
final class LocalServer: @unchecked Sendable {
    private let listener: NWListener
    private let seen = Box<String>()
    var requests: [String] { seen.all }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(_ answer: String, closes: Bool = true) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let (seen, listener) = (seen, listener)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                seen.add(String(decoding: data ?? Data(), as: UTF8.self))
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in if closes { connection.cancel() } })
            }
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
    }

    func stop() { listener.cancel() }
}
