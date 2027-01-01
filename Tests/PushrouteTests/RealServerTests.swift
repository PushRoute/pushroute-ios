import CryptoKit
import Foundation
import UserNotifications
import XCTest

@testable import Pushroute

/// The SDK's own HTTP against the platform's server on this machine (`make up` in its
/// repository). Only with the address in the environment:
///
///     PUSH_TEST_SERVER=http://localhost:8081 swift test --filter RealServerTests
///
/// Each run makes one app of its own, and each test erases its devices.
final class RealServerTests: XCTestCase {
    private var backend: Backend!
    private var phones: [Phone] = []

    override func setUp() async throws {
        guard let address = ProcessInfo.processInfo.environment["PUSH_TEST_SERVER"], let url = URL(string: address) else {
            throw XCTSkip("PUSH_TEST_SERVER names no server")
        }
        backend = try await Backend.shared(url)
    }

    override func tearDown() async throws {
        for id in phones.flatMap(\.ids) { _ = try await backend.api("DELETE", "/devices/\(id)") }
        phones = []
    }

    private func phone(_ permission: PushPermission = .granted) -> Phone {
        let phone = Phone(backend)
        phone.system.current = permission
        phones.append(phone)
        return phone
    }

    private func assertSynced(_ core: PushCore, _ expected: Bool = true, file: StaticString = #filePath, line: UInt = #line) async {
        let synced = await core.synced(timeout: 10)
        XCTAssertEqual(synced, expected, "synced", file: file, line: line)
    }

    /// `XCTAssertEqual` takes no `await`.
    private func assertSame<T: Equatable>(_ actual: T, _ expected: T, _ why: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, why, file: file, line: line)
    }

    // MARK: The device

    func testRegistrationTokenAndLanguage() async throws {
        let phone = phone(.notAsked)
        let core = await phone.launch()
        await assertSynced(core)
        XCTAssertTrue(core.state.isRegistered)
        XCTAssertFalse(core.state.isTokenRegistered)
        var device = try await backend.device(phone.id)
        XCTAssertEqual(device["platform"] as? String, "ios")
        XCTAssertEqual(device["language"] as? String, "en-US")
        XCTAssertEqual(device["appVersion"] as? String, "1.2.3")
        XCTAssertEqual(device["allowed"] as? Bool, false)
        XCTAssertEqual(device["hasToken"] as? Bool, false)

        _ = await core.requestPermission(provisional: false)
        core.received(deviceToken: phone.token)
        core.setLanguage("es-MX")
        await assertSynced(core)
        XCTAssertTrue(core.state.isTokenRegistered)
        device = try await backend.device(phone.id)
        XCTAssertEqual(device["allowed"] as? Bool, true)
        XCTAssertEqual(device["hasToken"] as? Bool, true)
        XCTAssertEqual(device["language"] as? String, "es-MX")
        XCTAssertEqual(device["sandbox"] as? Bool, true)

        // The text is in the language the server now holds.
        let message = try await backend.send(to: ["devices": [phone.id]])
        try await assertSame(backend.pushes(message).map { $0["title"] as? String }, ["Hola"])
    }

    /// A server of before the fourth round takes the device without it, which the rest of these tests show too.
    func testTheTimeZoneIsThereAndFollowsThePhone() async throws {
        let phone = phone()
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        XCTAssertTrue(core.state.isTokenRegistered)
        guard let zone = try await backend.device(phone.id)["timezone"] as? String else {
            throw XCTSkip("the server does not take time zones yet (docs/v4.md section 2); the device registered without it")
        }
        XCTAssertEqual(zone, "America/Sao_Paulo")
        phone.system.timezone = "Europe/Madrid"
        await core.refresh()
        await assertSynced(core)
        try await assertSame(backend.device(phone.id)["timezone"] as? String, "Europe/Madrid")

        // One that is on no list leaves the device registered, with its token.
        let odd = self.phone()
        odd.system.timezone = "Mars/Olympus_Mons"
        let other = await odd.launch()
        other.received(deviceToken: odd.token)
        await assertSynced(other)
        try await assertSame(backend.device(odd.id)["hasToken"] as? Bool, true)
        try await assertSame(backend.device(odd.id)["timezone"] as? String, nil)
    }

    /// The calls of the Live Activities, without ActivityKit: an iPhone has the rest.
    func testALiveActivityIsStartedFollowedAndEnded() async throws {
        let phone = phone()
        let core = await phone.launch()
        await assertSynced(core)
        let calls = try await backend.call("PUT", "/ingest/v1/apps/\(backend.app)/device/activities/any")
        guard !String(decoding: calls.body, as: UTF8.self).contains("no such call") else {
            throw XCTSkip("the server has no Live Activities yet (docs/v8.md)")
        }
        let desk = ActivityDesk(core: core, storage: FakeStorage()) { _ in nil }
        await desk.allowsStarts(of: "Trip", token: "aa01", channels: true)
        try await assertSame(backend.device(phone.id)["activityTypes"] as? [String], ["Trip"])

        let id = "trip-\(UUID().uuidString)"
        let made = try await backend.api("POST", "/activities", [
            "id": id, "type": "Trip", "audience": ["devices": [phone.id]], "attributes": ["tripId": id],
            "contentState": ["minutes": 9], "alert": ["title": "On its way", "body": "Nine minutes"],
        ])
        XCTAssertEqual(made["partsExpected"] as? Int, 1)
        struct Minutes: Codable, Equatable { let minutes: Int }
        let answers = Box<ActivityNow<Minutes>>()
        let apply: ActivityDesk.Apply = { data in
            if let now = try? JSONDecoder().decode(ActivityNow<Minutes>.self, from: data) { answers.add(now) }
        }
        // An update that left before the phone had said its token.
        _ = try await backend.api("PATCH", "/activities/\(id)", ["contentState": ["minutes": 7]])
        await desk.shows(id, of: "Trip", token: "aa02", apply: apply)
        XCTAssertEqual(answers.all.map(\.state), [Minutes(minutes: 7)])
        XCTAssertEqual(answers.all.first?.ended, false)
        let followed = try await backend.api("PATCH", "/activities/\(id)", ["contentState": ["minutes": 5]])
        XCTAssertEqual(followed["partsExpected"] as? Int, 1)

        // It is nobody else's.
        let other = self.phone()
        let stranger = ActivityDesk(core: await other.launch(), storage: FakeStorage()) { _ in nil }
        let nothing = await stranger.ask(id)
        XCTAssertNil(nothing)

        await desk.ended(id)
        let unfollowed = try await backend.api("POST", "/activities/\(id)/end", ["contentState": ["minutes": 0]])
        XCTAssertEqual(unfollowed["partsExpected"] as? Int, 0)
        await desk.shows(id, of: "Trip", token: "aa03", apply: apply)
        XCTAssertEqual(answers.all.last?.ended, true)
    }

    /// The next person on the same phone neither sees nor gets what was of the last one.
    func testALiveActivityOfAPersonLeavesWithThem() async throws {
        let phone = phone()
        let core = await phone.launch()
        let calls = try await backend.call("PUT", "/ingest/v1/apps/\(backend.app)/device/activities/any")
        guard !String(decoding: calls.body, as: UTF8.self).contains("no such call") else {
            throw XCTSkip("the server has no Live Activities yet (docs/v8.md)")
        }
        let (ana, bob) = ("ana-\(UUID().uuidString)", "bob-\(UUID().uuidString)")
        core.login(user: ana, proof: try backend.proof(ana))
        await assertSynced(core)
        let desk = ActivityDesk(core: core, storage: FakeStorage()) { _ in nil }
        let id = "order-\(UUID().uuidString)", ended = Box<String>()
        _ = try await backend.api("POST", "/activities", [
            "id": id, "type": "Order", "audience": ["users": [ana]], "remoteStart": false, "contentState": ["n": 1],
        ])
        await desk.appears(id) { ended.add(id) }
        await desk.shows(id, of: "Order", token: "aa04") { _ in }
        try await assertSame(backend.api("PATCH", "/activities/\(id)", ["contentState": ["n": 2]])["partsExpected"] as? Int, 1)
        XCTAssertEqual(ended.all, [])

        core.login(user: bob, proof: try backend.proof(bob))
        await desk.checkUser()
        XCTAssertEqual(ended.all, [id])
        await assertSynced(core)
        await desk.sync()
        try await assertSame(backend.api("PATCH", "/activities/\(id)", ["contentState": ["n": 3]])["partsExpected"] as? Int, 0)
        // One that was on its way.
        await desk.appears(id) { ended.add("late") }
        await desk.shows(id, of: "Order", token: "aa05") { _ in }
        XCTAssertEqual(ended.all, [id, "late"])
    }

    /// The code of the README for an app's backend, with the key the platform gave.
    func testALoginWithEachProofOfTheReadme() async throws {
        let phone = phone()
        let core = await phone.launch()
        for program in BackendProgram.all {
            guard program.isHere else { continue }
            // Plain: the arguments of a process on a Mac take the accents apart, and it would be another user.
            let user = "user-\(program.name)"
            core.login(user: user, proof: try program.proof(user: user, app: backend.app, key: backend.loginKeyPEM))
            await assertSynced(core)
            XCTAssertEqual(core.state.loginStatus, .loggedIn, program.name)
            try await assertSame(backend.device(phone.id)["user"] as? String, user)
        }
    }

    func testTagsOfEveryTypeAndGroupsOfAnyName() async throws {
        let phone = phone()
        let core = await phone.launch()
        let tags: [String: PushTagValue] = [
            "text": "ñandú 🎉", "empty": "", "int": 3, "decimal": 4.5, "negative": -2, "big": 1_800_000_000, "yes": true,
            "no": false, "list": ["a", "b"], "none": [], "a key/with: signs": "x",
        ]
        core.changeTags(set: tags)
        let names = ["offers", "a/b", "ñ 🎉", "100%", "a+b c?d#e", "%2F", "...", String(repeating: "é", count: 64)]
        names.forEach { core.setGroup($0, joined: true) }
        await assertSynced(core)
        XCTAssertEqual(core.state.tags, tags, "as the server answered them")
        XCTAssertEqual(core.state.groups, Set(names))
        var device = try await backend.device(phone.id)
        XCTAssertEqual(device["tags"] as? NSDictionary, [
            "text": "ñandú 🎉", "empty": "", "int": 3, "decimal": 4.5, "negative": -2, "big": 1_800_000_000, "yes": true,
            "no": false, "list": ["a", "b"], "none": [String](), "a key/with: signs": "x",
        ])
        XCTAssertEqual(Set(device["groups"] as? [String] ?? []), Set(names))
        // What the server filters by is the type it was given.
        let filter: [String: Any] = ["all": [
            ["tag": ["key": "int", "op": "gte", "value": 3]], ["tag": ["key": "yes", "op": "eq", "value": true]],
            ["tag": ["key": "list", "op": "contains", "value": "b"]], ["group": "a/b"],
        ]]
        let message = try await backend.send(to: ["filter": filter])
        try await assertSame(backend.pushes(message).count, 0, "no token yet")
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        let second = try await backend.send(to: ["filter": filter])
        try await assertSame(backend.pushes(second).map { $0["device"] as? String }, [phone.id])

        core.changeTags(remove: Array(tags.keys.filter { $0 != "int" }))
        names.dropFirst().forEach { core.setGroup($0, joined: false) }
        await assertSynced(core)
        device = try await backend.device(phone.id)
        XCTAssertEqual(device["tags"] as? NSDictionary, ["int": 3])
        XCTAssertEqual(device["groups"] as? [String], ["offers"])
    }

    func testWhatTheServerRefusesIsReported() async throws {
        let phone = phone()
        let core = await phone.launch()
        let seen = Refusals()
        core.onRefusal { seen.add($0) }
        // Within every limit the SDK checks, and over the 16 KB for all the tags.
        var heavy: [String: PushTagValue] = [:]
        for index in 0..<90 { heavy["k\(index)"] = .string(String(repeating: "x", count: 250)) }
        core.changeTags(set: heavy)
        await assertSynced(core, false)
        XCTAssertEqual(core.state.tags, [:])
        XCTAssertEqual(seen.all.map(\.change), [.tags(set: heavy, removed: [])])

        core.changeTags(remove: Array(heavy.keys))
        core.setGroup("own", joined: true)
        await assertSynced(core)
        let many = (0..<999).map { "g\($0)" }
        _ = try await backend.api("PATCH", "/devices/\(phone.id)", ["groups": ["add": many]])
        core.setGroup("one too many", joined: true)
        await assertSynced(core, false)
        XCTAssertEqual(seen.all.last?.change, .joinGroup("one too many"))
        XCTAssertEqual(seen.all.map(\.code), ["invalid", "invalid"])
        XCTAssertEqual(seen.all.map(\.status), [400, 400])
        core.setGroup("one too many", joined: false)
        core.setGroup("own", joined: false)
        await assertSynced(core)
        XCTAssertEqual(core.state.groups.count, 999)
    }

    // MARK: The login

    func testLoginWithARealProofAndLogout() async throws {
        let phone = phone()
        let core = await phone.launch()
        let user = "user/\(UUID().uuidString) ñ"
        core.login(user: user, proof: try backend.proof(user))
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
        try await assertSame(backend.device(phone.id)["user"] as? String, user)
        let message = try await backend.send(to: ["users": [user]])
        try await assertSame(backend.pushes(message).map { $0["device"] as? String }, [phone.id])

        core.logout()
        await assertSynced(core)
        try await assertSame(backend.device(phone.id)["user"] as? String, nil)
        let second = try await backend.send(to: ["users": [user]])
        try await assertSame(backend.pushes(second).count, 0)
    }

    func testASecondDeviceOfAPersonInheritsWhatTheFirstHad() async throws {
        let (first, second) = (phone(), phone())
        let user = UUID().uuidString
        let one = await first.launch()
        one.changeTags(set: ["plan": "pro"])
        one.setGroup("offers", joined: true)
        one.login(user: user, proof: try backend.proof(user))
        await assertSynced(one)
        let two = await second.launch()
        two.setGroup("own", joined: true)
        two.login(user: user, proof: try backend.proof(user))
        await assertSynced(two)
        XCTAssertEqual(two.state.tags, ["plan": "pro"])
        XCTAssertEqual(two.state.groups, ["offers", "own"])
    }

    func testProofsThatDoNotHold() async throws {
        let phone = phone()
        let core = await phone.launch()
        await assertSynced(core)
        let seen = Refusals()
        core.onRefusal { seen.add($0) }
        let bad = [
            "not-a-proof", try backend.proof("somebody-else"), try backend.proof("user-1", app: "another-app"),
            try backend.proof("user-1", lasting: 7200), try backend.proof("user-1", key: P256.Signing.PrivateKey()),
        ]
        for proof in bad {
            core.login(user: "user-1", proof: proof)
            await assertSynced(core, false)
            XCTAssertEqual(core.state.loginStatus, .needsProof)
        }
        XCTAssertEqual(seen.all, bad.map { _ in
            PushRefusal(change: .login(userId: "user-1"), status: 401, code: "bad_proof", message: seen.all.first?.message)
        })
        XCTAssertEqual(phone.ids.count, 1, "a bad proof is not a bad device")
        try await assertSame(backend.device(phone.id)["user"] as? String, nil)

        let backend = backend!
        core.setProofProvider { try? backend.proof($0) }
        // Setting it retries the login that waited.
        await core.waitUntilIdle()
        await assertSynced(core)
        XCTAssertEqual(core.state.loginStatus, .loggedIn)
    }

    // MARK: Messages

    func testOptingOutStopsEverythingAndOptingInBringsItBack() async throws {
        let phone = phone()
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        core.setGroup("offers", joined: true)
        core.setOptedIn(false)
        await assertSynced(core)
        let device = try await backend.device(phone.id)
        XCTAssertEqual(device["allowed"] as? Bool, false)
        XCTAssertEqual(device["groups"] as? [String], ["offers"])
        let first = try await backend.send(to: ["devices": [phone.id]])
        try await assertSame(backend.pushes(first).count, 0)
        core.setOptedIn(true)
        await assertSynced(core)
        let second = try await backend.send(to: ["devices": [phone.id]])
        try await assertSame(backend.pushes(second).count, 1)
    }

    func testAMessageArrivesIsConfirmedAndOpenedOnce() async throws {
        let phone = phone()
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        let id = try await backend.send(to: ["devices": [phone.id]], [
            "url": "https://example.com/page", "image": "https://example.com/a.jpg", "data": ["k": "v"], "group": "offers",
            "buttons": [["id": "see", "text": "See", "url": "https://example.com/see"], ["id": "later", "text": "Later"]],
        ])
        let pushes = try await backend.pushes(id)
        let push = try XCTUnwrap(pushes.first)
        let payload = try XCTUnwrap(push["payload"] as? [String: Any])
        let address = try XCTUnwrap(payload["url"] as? String)
        XCTAssertTrue(address.hasPrefix("https://api.sandbox.push.apple.com/"))
        XCTAssertTrue(address.hasSuffix(phone.token.map { String(format: "%02x", $0) }.joined()))
        let userInfo = try XCTUnwrap(payload["body"] as? [String: Any])

        // What the SDK reads is what the server writes.
        let message = try XCTUnwrap(PushMessage(userInfo: userInfo))
        XCTAssertEqual(message.id, id)
        XCTAssertTrue(message.receipt)
        XCTAssertEqual(message.data, ["k": "v"])
        XCTAssertEqual(message.image?.absoluteString, "https://example.com/a.jpg")
        XCTAssertEqual(message.group, "offers")
        XCTAssertEqual(message.buttons.map(\.id), ["see", "later"])
        XCTAssertEqual(PushClickEvent(message: message, buttonId: "see").url?.path, "/see")

        // The extension confirms, with the keychain item of the app and nothing else.
        let worker = ServiceExtensionWorker(secrets: phone.secrets, transport: URLSessionTransport(), download: { _, _ in nil })
        for _ in 0..<2 {
            let confirmed = await worker.confirm(message)
            XCTAssertTrue(confirmed)
        }
        for _ in 0..<2 {
            core.clicked(userInfo: userInfo, button: nil)
            await assertSynced(core)
        }
        let counted = try await backend.api("GET", "/messages/\(id)")
        XCTAssertEqual(counted["received"] as? Int, 1)
        XCTAssertEqual(counted["opened"] as? Int, 1)
    }

    func testASilentMessageIsConfirmedByTheApp() async throws {
        let phone = phone()
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        let id = try await backend.send(to: ["devices": [phone.id]], ["silent": true, "data": ["k": "v"]], content: false)
        let pushes = try await backend.pushes(id)
        let push = try XCTUnwrap(pushes.first)
        let userInfo = try XCTUnwrap((push["payload"] as? [String: Any])?["body"] as? [String: Any])
        XCTAssertTrue(core.arrivedInBackground(userInfo: userInfo))
        XCTAssertTrue(core.arrivedInBackground(userInfo: userInfo))
        await assertSynced(core)
        try await assertSame(backend.api("GET", "/messages/\(id)")["received"] as? Int, 1)
    }

    // MARK: The third round

    /// Sends a message with what docs/v3.md adds, or skips the test where the server does not take it yet.
    private func sendRich(to phone: Phone, _ fields: [String: Any]) async throws -> String {
        do {
            return try await backend.send(to: ["devices": [phone.id]], fields)
        } catch let failure as Backend.Failure where failure.status == 400 && failure.body.contains("unknown field") {
            throw XCTSkip("the server does not take rich messages yet: \(failure.body)")
        }
    }

    private func skipWithoutAnalytics() async throws {
        let answer = try await backend.call("POST", "/ingest/v1/apps/\(backend.app)/device/outcomes", [:])
        if answer.status == 404, String(decoding: answer.body, as: UTF8.self).contains("no such call") {
            throw XCTSkip("the server does not take outcomes yet")
        }
    }

    private func payload(_ id: String) async throws -> [String: Any] {
        let pushes = try await backend.pushes(id)
        return try XCTUnwrap((pushes.first?["payload"] as? [String: Any])?["body"] as? [String: Any])
    }

    func testARichMessageIsReadAsTheServerWritesIt() async throws {
        let phone = phone()
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        let id = try await sendRich(to: phone, [
            "image": "https://example.com/a.jpg", "video": "https://example.com/v.mp4", "largeIcon": "https://example.com/i.png",
            "color": "#112233", "url": "https://example.com/page", "iosUrl": "myapp://orders/7", "androidUrl": "other://x",
            "buttons": [
                ["id": "answer", "text": "Answer", "reply": true, "placeholder": "Say it", "icon": "arrowshape.turn.up.left"],
                ["id": "no", "text": "No", "destructive": true], ["id": "see", "text": "See", "url": "myapp://see"],
            ],
        ])
        let userInfo = try await payload(id)
        let message = try XCTUnwrap(PushMessage(userInfo: userInfo))
        XCTAssertEqual(message.media.map(\.kind), [.video, .image])
        XCTAssertEqual(message.url?.absoluteString, "myapp://orders/7")
        XCTAssertEqual(message.buttons, [
            PushButton(id: "answer", text: "Answer", isReply: true, placeholder: "Say it", icon: "arrowshape.turn.up.left"),
            PushButton(id: "no", text: "No", isDestructive: true), PushButton(id: "see", text: "See", url: URL(string: "myapp://see")),
        ])
        XCTAssertEqual((userInfo["aps"] as? [String: Any])?["mutable-content"] as? Int, 1, "or the extension never runs")

        let sound = try await sendRich(to: phone, ["image": "https://example.com/a.jpg", "audio": "https://example.com/s.mp3"])
        let heard = try await payload(sound)
        XCTAssertEqual(PushMessage(userInfo: heard)?.media.map(\.kind), [.audio, .image])
    }

    func testOpeningsButtonsAndOutcomesAreCounted() async throws {
        try await skipWithoutAnalytics()
        let phone = phone()
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        let id = try await backend.send(to: ["devices": [phone.id]], ["buttons": [["id": "yes", "text": "Yes"], ["id": "no", "text": "No"]]])
        let userInfo = try await payload(id)
        core.trackOutcome("before", value: nil, id: nil)
        XCTAssertTrue(core.responded(userInfo: userInfo, action: UNNotificationDismissActionIdentifier, text: nil))
        await assertSynced(core)
        var stats = try await backend.api("GET", "/messages/\(id)/stats")
        XCTAssertEqual(stats["opened"] as? Int, 0, "swiped away")

        for action in [UNNotificationDefaultActionIdentifier, "yes", "yes"] {
            XCTAssertTrue(core.responded(userInfo: userInfo, action: action, text: nil))
        }
        core.trackOutcome("purchase", value: 12.5, id: "order-7")
        core.trackOutcome("purchase", value: 12.5, id: "order-7")
        core.trackOutcome("purchase", value: 1, id: nil)
        core.trackOutcome("signup", value: nil, id: nil)
        await assertSynced(core)
        stats = try await backend.api("GET", "/messages/\(id)/stats")
        XCTAssertEqual(stats["opened"] as? Int, 1)
        let presses = stats["buttons"] as? [String: Int]
        XCTAssertEqual(presses?["yes"], 1)
        XCTAssertEqual(presses?["no"] ?? 0, 0)
        let outcomes = try XCTUnwrap(stats["outcomes"] as? [String: [String: Any]])
        XCTAssertEqual(Set(outcomes.keys), ["purchase", "signup"], "the one from before the opening is not of this message")
        XCTAssertEqual(outcomes["purchase"]?["count"] as? Int, 2, "the repeated id counts once")
        XCTAssertEqual(outcomes["purchase"]?["value"] as? Double, 13.5)
        let who = try await backend.api("GET", "/messages/\(id)/openings")["openings"] as? [[String: Any]]
        XCTAssertEqual(who?.first?["device"] as? String, phone.id)
    }

    func testEventsAreCounted() async throws {
        let phone = phone()
        let core = await phone.launch()
        await assertSynced(core)
        // One with events off answers as to a call that never was, and then the SDK loses them and nothing else.
        core.track("not_declared", properties: [:])
        core.trackOutcome("signup", value: nil, id: nil)
        await assertSynced(core)
        guard try await backend.declare(events: ["cart_updated"]) else { throw XCTSkip("the server does not take events yet") }
        core.track("cart_updated", properties: ["items": 2, "gift": true, "plan": "pro"])
        core.track("cart_updated", properties: [:])
        await assertSynced(core)
        // The days of the platform are of UTC.
        let day = DateFormatter()
        (day.locale, day.timeZone, day.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(secondsFromGMT: 0), "yyyy-MM-dd")
        let stats = try await backend.api("GET", "/stats?from=\(day.string(from: Date() - 86_400))&to=\(day.string(from: Date()))")
        XCTAssertEqual((stats["events"] as? [String: Int])?["cart_updated"], 2, "\(stats)")
    }

    // MARK: Losing things

    func testADeviceTheServerLostRegistersAgainWithEverything() async throws {
        let phone = phone()
        let core = await phone.launch()
        let (user, backend) = (UUID().uuidString, backend!)
        core.setProofProvider { try? backend.proof($0) }
        core.received(deviceToken: phone.token)
        core.changeTags(set: ["plan": "pro"])
        core.setGroup("offers", joined: true)
        core.login(user: user, proof: try backend.proof(user))
        await assertSynced(core)
        _ = try await backend.api("DELETE", "/devices/\(phone.id)")

        core.setGroup("late", joined: true)
        await assertSynced(core)
        XCTAssertEqual(phone.ids.count, 1, "the same device")
        XCTAssertTrue(core.state.isTokenRegistered)
        let device = try await backend.device(phone.id)
        XCTAssertEqual(device["hasToken"] as? Bool, true)
        XCTAssertEqual(device["tags"] as? NSDictionary, ["plan": "pro"])
        XCTAssertEqual(Set(device["groups"] as? [String] ?? []), ["offers", "late"])
        XCTAssertEqual(device["user"] as? String, user)
    }

    func testAReinstalledAppWithTheSameTokenGetsOnePush() async throws {
        let phone = phone()
        let group = "g-\(UUID().uuidString)"
        let first = await phone.launch()
        first.received(deviceToken: phone.token)
        first.setGroup(group, joined: true)
        await assertSynced(first)
        let oldId = phone.id

        // The keychain stays, as iOS leaves it: the same device, with what it had.
        phone.storage = FakeStorage()
        let second = await phone.launch()
        second.received(deviceToken: phone.token)
        await assertSynced(second)
        XCTAssertEqual(phone.id, oldId)
        XCTAssertEqual(second.state.groups, [group])
        XCTAssertTrue(second.state.isTokenRegistered)

        // And without the keychain: a new device, that takes the token from the old one.
        (phone.storage, phone.secrets) = (FakeStorage(), FakeSecrets())
        let third = await phone.launch()
        third.received(deviceToken: phone.token)
        third.setGroup(group, joined: true)
        await assertSynced(third)
        XCTAssertNotEqual(phone.id, oldId)
        try await assertSame(backend.device(oldId)["hasToken"] as? Bool, false)
        let message = try await backend.send(to: ["filter": ["group": group]])
        try await assertSame(backend.pushes(message).map { $0["device"] as? String }, [phone.id])
    }

    func testAWrongKeyAnUnknownAppAndAWrongSecretAreToldApart() async throws {
        let phone = phone()
        let first = await phone.launch()
        first.setGroup("offers", joined: true)
        await assertSynced(first)
        let id = phone.id

        for (app, key, code) in [(backend.app, "not-the-key", "bad_app_key"), ("no-such-app", backend.publicKey, "unknown_app")] {
            let wrong = Phone(backend)
            let seen = Refusals()
            let core = wrong.process()
            core.onRefusal { seen.add($0) }
            await wrong.start(core, app: app, key: key)
            await assertSynced(core, false)
            XCTAssertEqual(seen.all.map(\.change), [.registration])
            XCTAssertEqual(seen.all.map(\.code), [code])
            XCTAssertEqual(wrong.ids.count, 1, "and no second device was made")
        }

        // Only a secret that is not the device's makes it start over.
        phone.secrets.item?.secret = String(repeating: "z", count: 43)
        let core = await phone.launch()
        core.setGroup("late", joined: true)
        await assertSynced(core)
        XCTAssertNotEqual(phone.id, id)
        try await assertSame(Set(backend.device(phone.id)["groups"] as? [String] ?? []), ["offers", "late"])
    }

    func testErasingAlsoBeforeInitialize() async throws {
        let phone = phone()
        let first = await phone.launch()
        first.received(deviceToken: phone.token)
        first.setGroup("offers", joined: true)
        await assertSynced(first)
        let id = phone.id

        let core = phone.process()
        try await core.erase()
        let gone = try await backend.call("GET", "/api/v1/apps/\(backend.app)/devices/\(id)", key: backend.serverKey)
        XCTAssertEqual(gone.status, 404)
        XCTAssertNil(phone.secrets.item)
        await phone.start(core)
        XCTAssertNil(phone.secrets.item, "silent until something is asked")

        core.setGroup("again", joined: true)
        await assertSynced(core)
        XCTAssertNotEqual(phone.id, id)
        try await core.erase()
        // A device the server no longer has is erased all the same.
        let last = await phone.launch()
        last.setGroup("x", joined: true)
        await assertSynced(last)
        _ = try await backend.api("DELETE", "/devices/\(phone.id)")
        try await last.erase()
        XCTAssertNil(phone.secrets.item)
    }
}

/// One phone with the SDK's real HTTP: only the keychain, the notes and the system are in memory.
private final class Phone {
    let backend: Backend
    let system = FakeSystem()
    var secrets = FakeSecrets()
    var storage = FakeStorage()
    let token = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    /// Every device id it has had.
    private(set) var ids: [String] = []

    init(_ backend: Backend) { self.backend = backend }

    var id: String {
        note()
        return secrets.item?.deviceId ?? "none"
    }

    private func note() { if let id = secrets.item?.deviceId, !ids.contains(id) { ids.append(id) } }

    func process() -> PushCore {
        let secrets = secrets
        return PushCore(environment: .init(
            storage: storage, secrets: { _ in secrets }, transport: URLSessionTransport(), system: system, deliver: { $0() }))
    }

    func start(_ core: PushCore, app: String? = nil, key: String? = nil) async {
        note()
        core.configure(PushConfiguration(
            appId: app ?? backend.app, appKey: key ?? backend.publicKey, baseURL: backend.url.appendingPathComponent("ingest")))
        await core.refresh()
        await core.waitUntilIdle()
        note()
    }

    func launch() async -> PushCore {
        let core = process()
        await start(core)
        return core
    }
}

/// What the app's own backend does: it holds the server key and the login key.
private final class Backend: @unchecked Sendable {
    struct Failure: Error { let call: String, status: Int, body: String }

    let url: URL
    private(set) var app = "", publicKey = "", serverKey = ""
    private var person = ""
    private var loginKey = P256.Signing.PrivateKey()

    var loginKeyPEM: String { loginKey.pemRepresentation }
    private static var made: Backend?

    static func shared(_ url: URL) async throws -> Backend {
        if let made { return made }
        let backend = Backend(url)
        try await backend.makeApp()
        made = backend
        return backend
    }

    private init(_ url: URL) { self.url = url }

    /// Through the console, where every device can be asked to confirm what arrives and the outcomes
    /// are declared. A person and a team of this run alone: a team has room for 20 apps.
    private func makeApp() async throws {
        let session = try await json("POST", "/console/v1/session", ["credential": "dev:sdk-ios-\(UUID().uuidString.lowercased())@example.com"])
        person = session["token"] as? String ?? ""
        let team = try await json("POST", "/console/v1/teams", ["name": "iOS SDK tests"], key: person)["id"] as? String
        let id = "sdk-ios-" + UUID().uuidString.prefix(8).lowercased()
        let keys = try await json("POST", "/console/v1/teams/\(team ?? "")/apps", ["id": id, "name": "iOS SDK tests"], key: person)
        _ = try await json("PATCH", "/console/v1/apps/\(id)", ["receiptPercent": 100, "outcomes": ["purchase", "signup"]], key: person)
        (app, publicKey, serverKey) = (id, keys["publicKey"] as? String ?? "", keys["serverKey"] as? String ?? "")
        if serverKey.isEmpty {
            // A later server gives none with the app: it is asked for apart.
            serverKey = try await json("POST", "/console/v1/apps/\(id)/keys", ["name": "Tests", "role": "fullAccess", "reason": "The tests of the SDK"], key: person)["secret"] as? String ?? ""
        }
        loginKey = try P256.Signing.PrivateKey(pemRepresentation: keys["loginKey"] as? String ?? "")
    }

    /// False from a server that has no events, or has them off.
    func declare(events: [String]) async throws -> Bool {
        let answer = try await call("PATCH", "/console/v1/apps/\(app)", ["events": events], key: person)
        return (200..<300).contains(answer.status)
    }

    /// The JWT of the README, signed with ES256.
    func proof(_ user: String, app: String? = nil, lasting seconds: Int = 600, key: P256.Signing.PrivateKey? = nil) throws -> String {
        func encoded(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let claims: [String: Any] = ["sub": user, "aud": app ?? self.app, "exp": Int(Date().timeIntervalSince1970) + seconds]
        let text = encoded(try JSONSerialization.data(withJSONObject: ["alg": "ES256", "typ": "JWT"])) + "."
            + encoded(try JSONSerialization.data(withJSONObject: claims))
        return text + "." + encoded(try (key ?? loginKey).signature(for: Data(text.utf8)).rawRepresentation)
    }

    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil, key: String? = nil) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: URL(string: url.absoluteString + path)!)
        request.httpMethod = method
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private func json(_ method: String, _ path: String, _ body: [String: Any]? = nil, key: String? = nil) async throws -> [String: Any] {
        let answer = try await call(method, path, body, key: key)
        guard (200..<300).contains(answer.status) else {
            throw Failure(call: "\(method) \(path)", status: answer.status, body: String(decoding: answer.body, as: UTF8.self))
        }
        return (try? JSONSerialization.jsonObject(with: answer.body)) as? [String: Any] ?? [:]
    }

    /// The API of an app's backend, below the app.
    func api(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        try await json(method, "/api/v1/apps/\(app)\(path)", body, key: serverKey)
    }

    func device(_ id: String) async throws -> [String: Any] { try await api("GET", "/devices/\(id)") }

    /// Sends a message and waits until it has all left.
    func send(to audience: [String: Any], _ extra: [String: Any] = [:], content: Bool = true) async throws -> String {
        var body = extra
        body["audience"] = audience
        if content {
            body["content"] = ["en": ["title": "Hello", "body": "there"], "es": ["title": "Hola", "body": "ahí"]]
            body["defaultLanguage"] = "en"
        }
        let id = try await api("POST", "/messages", body)["id"] as? String ?? ""
        for _ in 0..<200 {
            if try await api("GET", "/messages/\(id)")["state"] as? String == "finished" { return id }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw Failure(call: "the message \(id) never finished", status: 0, body: "")
    }

    /// What left for Apple.
    func pushes(_ message: String) async throws -> [[String: Any]] {
        try await json("GET", "/local/outbox?message=\(message)")["pushes"] as? [[String: Any]] ?? []
    }
}
