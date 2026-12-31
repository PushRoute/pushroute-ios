import Foundation
import UserNotifications
import XCTest

@testable import Pushroute

/// What a person does with an app, from the first launch until they are erased, against the platform's server, and
/// what the server has of them after each step. See `RealServerTests` for how to run it.
/// `JourneyTest` of Android takes the same steps.
final class RealServerJourneyTests: XCTestCase {
    private var backend: Backend!
    private var phones: [Phone] = []

    override func setUp() async throws {
        guard let address = ProcessInfo.processInfo.environment["PUSH_TEST_SERVER"], let url = URL(string: address) else {
            throw XCTSkip("PUSH_TEST_SERVER names no server")
        }
        backend = try await Backend.shared(url)
    }

    override func tearDown() async throws {
        for id in phones.flatMap(\.ids) { _ = try await backend.call("DELETE", "/api/v1/apps/\(backend.app)/devices/\(id)", key: backend.serverKey) }
        phones = []
    }

    private func phone(_ permission: PushPermission = .granted) -> Phone {
        let phone = Phone(backend)
        phone.system.current = permission
        phones.append(phone)
        return phone
    }

    private func assertSynced(_ core: PushCore, line: UInt = #line) async {
        let synced = await core.synced(timeout: 10)
        XCTAssertTrue(synced, "synced", line: line)
    }

    /// Nil: the server has no such thing.
    private func kept(_ path: String) async throws -> [String: Any]? {
        let answer = try await backend.call("GET", "/api/v1/apps/\(backend.app)\(path)", key: backend.serverKey)
        if answer.status == 404 { return nil }
        XCTAssertEqual(answer.status, 200, path)
        return try JSONSerialization.jsonObject(with: answer.body) as? [String: Any]
    }

    private func devices(of user: String) async throws -> [String] {
        (try await kept("/users/\(user)")?["devices"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    /// Makes a message inside the app and turns it on, or skips the test where the server has none.
    private func campaign(_ more: [String: Any]) async throws -> String {
        var body: [String: Any] = [
            "name": "Journey", "form": "card", "defaultLanguage": "en",
            "content": [
                "en": ["title": "Hi {{name|there}}", "body": "New", "buttons": ["See", "Later"]],
                "es": ["title": "Hola {{name|vos}}", "body": "Nuevo", "buttons": ["Ver", "Luego"]],
            ],
            "buttons": [["id": "see", "action": "link", "url": "shop://new"], ["id": "later", "action": "close"]],
        ]
        body.merge(more) { $1 }
        let made = try await backend.call("POST", "/api/v1/apps/\(backend.app)/in-app-messages", body, key: backend.serverKey)
        if made.status == 404 { throw XCTSkip("the server has no messages inside the app yet") }
        XCTAssertEqual(made.status, 201, String(decoding: made.body, as: UTF8.self))
        let id = try XCTUnwrap((JSONSerialization.jsonObject(with: made.body) as? [String: Any])?["id"] as? String)
        _ = try await backend.api("POST", "/in-app-messages/\(id)/activate")
        return id
    }

    /// Asks as `Push.InApp.refresh()` does, until what is there is what is expected: a server may take a moment to know.
    private func campaigns(_ core: PushCore, until check: ([InAppCampaign]) -> Bool) async -> [InAppCampaign] {
        for _ in 0..<50 where !check(core.inAppStore.campaigns) {
            core.refreshInApp()
            _ = await core.synced(timeout: 10)
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return core.inAppStore.campaigns
    }

    @MainActor private func open(_ core: PushCore) -> FakeStage {
        let stage = FakeStage()
        core.inApp.stage = stage
        core.inApp.appIsActive()
        return stage
    }

    func testFromTheFirstLaunchUntilThePersonIsErased() async throws {
        // 1. The first launch: nobody was asked anything.
        let phone = phone(.notAsked)
        let user = "ana-\(UUID().uuidString)"
        let core = await phone.launch()
        await assertSynced(core)
        var device = try await backend.device(phone.id)
        XCTAssertEqual(device["allowed"] as? Bool, false)
        XCTAssertEqual(device["hasToken"] as? Bool, false)
        XCTAssertNil(device["user"] as? String)

        // 2. They log in, choose, and allow notifications.
        core.login(user: user, proof: try backend.proof(user))
        core.changeTags(set: ["plan": "pro", "name": "Ana", "age": 31])
        core.setGroup("offers", joined: true)
        _ = await core.requestPermission(provisional: false)
        core.received(deviceToken: phone.token)
        await assertSynced(core)
        device = try await backend.device(phone.id)
        XCTAssertEqual(device["allowed"] as? Bool, true)
        XCTAssertEqual(device["hasToken"] as? Bool, true)
        XCTAssertEqual(device["user"] as? String, user)
        XCTAssertEqual(device["tags"] as? NSDictionary, ["plan": "pro", "name": "Ana", "age": 31])
        XCTAssertEqual(device["groups"] as? [String], ["offers"])
        var found = try await devices(of: user)
        XCTAssertEqual(found, [phone.id])

        // 3. A message for the person arrives, shows with the app open, and is opened.
        let message = try await backend.send(to: ["users": [user]], ["data": ["order": "7"]])
        var pushes = try await backend.pushes(message)
        let userInfo = try XCTUnwrap((pushes.first?["payload"] as? [String: Any])?["body"] as? [String: Any])
        let worker = ServiceExtensionWorker(secrets: phone.secrets, transport: URLSessionTransport(), download: { _, _ in nil })
        let confirmed = await worker.confirm(try XCTUnwrap(PushMessage(userInfo: userInfo)))
        XCTAssertTrue(confirmed)
        XCTAssertEqual(core.willPresent(userInfo: userInfo), true)
        let clicks = Box<PushClickEvent>()
        core.onClick { clicks.add($0) }
        XCTAssertTrue(core.responded(userInfo: userInfo, action: UNNotificationDefaultActionIdentifier, text: nil))
        core.trackOutcome("purchase", value: 9.5, id: "order-7")
        await assertSynced(core)
        XCTAssertEqual(clicks.all.map(\.message.data), [["order": "7"]])
        let counted = try await backend.api("GET", "/messages/\(message)")
        XCTAssertEqual([counted["received"] as? Int, counted["opened"] as? Int], [1, 1])

        // 4. They take the permission back in the settings: the next one does not leave.
        phone.system.current = .denied
        await core.refresh()
        await assertSynced(core)
        device = try await backend.device(phone.id)
        XCTAssertEqual(device["allowed"] as? Bool, false)
        let unseen = try await backend.send(to: ["users": [user]])
        pushes = try await backend.pushes(unseen)
        XCTAssertEqual(pushes.count, 0)
        phone.system.current = .granted
        await core.refresh()
        await assertSynced(core)
        device = try await backend.device(phone.id)
        XCTAssertEqual(device["allowed"] as? Bool, true)

        // 5. The app is deleted and installed again. The keychain stays, so it is the same device, with nobody logged in.
        let id = phone.id
        phone.storage = FakeStorage()
        let again = await phone.launch()
        again.received(deviceToken: phone.token)
        await assertSynced(again)
        XCTAssertEqual(phone.id, id)
        XCTAssertNil(again.state.userId)
        found = try await devices(of: user)
        XCTAssertEqual(found, [])
        again.login(user: user, proof: try backend.proof(user))
        await assertSynced(again)
        found = try await devices(of: user)
        XCTAssertEqual(found, [id])
        XCTAssertEqual(again.state.groups, ["offers"])
        XCTAssertEqual(again.state.tags["age"], 31)

        // 6. They log out: what is sent to them does not come here, and the phone goes on.
        again.logout()
        await assertSynced(again)
        found = try await devices(of: user)
        XCTAssertEqual(found, [])
        let missed = try await backend.send(to: ["users": [user]])
        pushes = try await backend.pushes(missed)
        XCTAssertEqual(pushes.count, 0)
        device = try await backend.device(phone.id)
        XCTAssertNil(device["user"] as? String)
        XCTAssertEqual(device["hasToken"] as? Bool, true)

        // 7. Back in, they ask to be erased, and the app's backend does it.
        again.login(user: user, proof: try backend.proof(user))
        await assertSynced(again)
        let export = try await kept("/users/\(user)/export")
        XCTAssertEqual((export?["devices"] as? [[String: Any]])?.count, 1)
        XCTAssertTrue((export?["messages"] as? [[String: Any]] ?? []).contains { $0["message"] as? String == message }, "what they did is told too")
        _ = try await backend.api("DELETE", "/users/\(user)")
        for path in ["/users/\(user)/export", "/devices/\(id)"] {
            let left = try await kept(path)
            XCTAssertNil(left, path)
        }

        // 8. And the app, here: from then on it says nothing, in this launch and in the next.
        try await again.erase()
        XCTAssertNil(phone.secrets.item)
        await again.refresh()
        let last = await phone.launch()
        await last.waitUntilIdle()
        XCTAssertNil(phone.secrets.item)
        XCTAssertNil(last.state.userId)
        found = try await devices(of: user)
        XCTAssertEqual(found, [])
        let left = try await kept("/devices/\(id)")
        XCTAssertNil(left)
    }

    /// The person was erased by the backend, and the app was not told: it is open, and goes on.
    func testAPhoneWhosePersonWasErasedElsewhereDoesNotBringThemBackWithoutAProof() async throws {
        let phone = phone()
        let user = "eva-\(UUID().uuidString)"
        let core = await phone.launch()
        core.received(deviceToken: phone.token)
        core.login(user: user, proof: try backend.proof(user))
        await assertSynced(core)
        _ = try await backend.api("DELETE", "/users/\(user)")
        // The next launch has no proof left from the last one, and the app gives none.
        let next = await phone.launch()
        next.received(deviceToken: phone.token)
        next.setGroup("offers", joined: true)
        // `synced` says no as soon as the proof is missing, with the group still on its way.
        _ = await next.synced(timeout: 10)
        await next.waitUntilIdle()
        XCTAssertEqual(next.state.loginStatus, .needsProof)
        let device = try await backend.device(phone.id)
        XCTAssertNil(device["user"] as? String)
        XCTAssertEqual(device["groups"] as? [String], ["offers"])
        let found = try await devices(of: user)
        XCTAssertEqual(found, [])
    }

    @MainActor func testAMessageInsideTheAppIsShownPressedAndCounted() async throws {
        let phone = phone(.notAsked)
        let user = "bea-\(UUID().uuidString)"
        let core = await phone.launch()
        core.login(user: user, proof: try backend.proof(user))
        core.changeTags(set: ["name": "Bea", "journey": .string(user)])
        core.setLanguage("es-MX")
        await assertSynced(core)
        let segment = "j-\(UUID().uuidString.prefix(8).lowercased())"
        _ = try await backend.api("PUT", "/segments/\(segment)", ["filter": ["tag": ["key": "journey", "op": "eq", "value": user]]])
        let id = try await campaign(["audience": ["segment": segment], "event": "cart", "image": "https://media.test/not-there.png"])
        let given = await campaigns(core) { $0.contains { $0.id == id } }
        let one = try XCTUnwrap(given.first { $0.id == id })
        // In their language, with their name.
        XCTAssertEqual(one.message.title, "Hola Bea")
        XCTAssertEqual(one.message.buttons.map(\.text), ["Ver", "Luego"])

        let stage = open(core)
        let pressed = Box<String>()
        let observation = core.inApp.onButton { event in
            pressed.add("\(event.message.id) \(event.button.id)")
            event.preventDefault()
        }
        core.inApp.trigger("cart")
        // Its picture is not to be had, and it shows all the same.
        for _ in 0..<400 where stage.shown.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(stage.shown, [id])
        stage.press("see")
        XCTAssertEqual(pressed.all, ["\(id) see"])
        observation.cancel()
        core.inApp.trigger("cart")
        XCTAssertEqual(stage.shown, [id], "once, as the console says")
        await assertSynced(core)
        let stats = try await backend.api("GET", "/in-app-messages/\(id)/stats")
        XCTAssertEqual(stats as NSDictionary, ["shown": 1, "ios": 1, "android": 0, "closed": 0, "buttons": ["see": 1, "later": 0]])

        // Taken back in the console, it is not here either.
        _ = try await backend.api("POST", "/in-app-messages/\(id)/deactivate")
        let left = await campaigns(core) { !$0.contains { $0.id == id } }
        XCTAssertFalse(left.contains { $0.id == id })

        // Tried on this phone: it shows whatever the audience, and nothing is counted.
        core.logout()
        await assertSynced(core)
        _ = try await backend.api("POST", "/in-app-messages/\(id)/test", ["device": phone.id])
        _ = await campaigns(core) { $0.contains { $0.id == id } }
        for _ in 0..<400 where stage.shown.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(stage.shown, [id, id])
        stage.dismiss()
        await assertSynced(core)
        let same = try await backend.api("GET", "/in-app-messages/\(id)/stats")
        XCTAssertEqual(same as NSDictionary, stats as NSDictionary)
    }
}
