import Foundation
import XCTest

@testable import Pushroute

/// Everything the SDK sends from its own calls, as the README's "Privacy" says it and the privacy manifest and the App
/// Store label are filled in from it. A field that is added fails here: it goes into the README, the manifest and the
/// answers for the label first.
final class WhatIsSentTests: XCTestCase {
    /// The names in a body, the ones inside an object as `outer.inner`. What the app named (a tag, a property of an event) is `*`.
    private func names(_ call: FakeServer.Call) -> [String] {
        call.json.flatMap { key, value -> [String] in
            guard let inner = value as? [String: Any] else { return [key] }
            return ["PATCH /device/tags", "POST /device/events"].contains(call.line) ? ["\(key).*"] : inner.keys.map { "\(key).\($0)" }
        }.sorted()
    }

    /// The call with what the app or a message named in its path left out.
    private func shape(_ line: String) -> String {
        line.replacingOccurrences(of: #"^(PUT|DELETE) /device/groups/.+"#, with: "$1 /device/groups/*", options: .regularExpression)
            .replacingOccurrences(of: #"^POST /messages/[^/]+/"#, with: "POST /messages/*/", options: .regularExpression)
            .replacingOccurrences(of: #"^POST /in-app/[^/]+/"#, with: "POST /in-app/*/", options: .regularExpression)
            .replacingOccurrences(of: #"^(PUT|DELETE) /device/activit(y-types|ies)/.+"#, with: "$1 /device/activit$2/*", options: .regularExpression)
    }

    private func entries(_ calls: [FakeServer.Call]) -> [String] {
        var seen: [String] = []
        for call in calls {
            let entry = "\(shape(call.line)) \(names(call).joined(separator: ","))"
            if !seen.contains(entry) { seen.append(entry) }
        }
        return seen.sorted()
    }

    func testWhatIsSentIsWhatTheREADMESaysAndNothingElse() async {
        let world = World()
        world.server.accept(proof: "proof-1")
        let core = await world.launch()
        core.received(deviceToken: Data(repeating: 0xAB, count: 32))
        core.changeTags(set: ["plan": "pro", "level": 3])
        core.setGroup("offers", joined: true)
        core.login(user: "user-1", proof: "proof-1")
        await core.waitUntilIdle()
        _ = core.arrivedInBackground(userInfo: ["aps": ["content-available": 1], "push": ["id": "m1", "receipt": true]])
        _ = core.clicked(userInfo: ["push": ["id": "m1"]], button: "yes")
        core.trackOutcome("purchase", value: 9.99, id: "order-1")
        core.track("cart_updated", properties: ["items": 2])
        core.setGroup("offers", joined: false)
        core.changeTags(remove: ["level"])
        core.logout()
        await core.waitUntilIdle()

        XCTAssertEqual(entries(world.server.calls), [
            "DELETE /device/groups/* ",
            "DELETE /device/user ",
            "PATCH /device/tags remove",
            "PATCH /device/tags set.*",
            "POST /device/events id,name,properties.*",
            // The message is the last one opened, which the outcome is credited to.
            "POST /device/outcomes id,message,name,value",
            "POST /messages/*/opened button",
            "POST /messages/*/received ",
            // Before the system gives the token, and after.
            "PUT /device allowed,appVersion,language,platform,sandbox,timezone",
            "PUT /device allowed,appVersion,language,platform,sandbox,timezone,token",
            "PUT /device/groups/* ",
            "PUT /device/user proof,user",
        ])
        // And in the headers: the app's public key, the device id and its secret, and whether a screen shows.
        let headers = Set(world.server.calls.flatMap { $0.headers.keys })
        XCTAssertEqual(headers.sorted(), ["Content-Type", "X-App-Key", "X-App-Open", "X-Device-Id", "X-Device-Secret"])
    }

    /// The README's lines for the messages inside the app and for Live Activities: that a message was shown or closed and
    /// the button pressed; the tokens of each type and each activity, its id, and that it is over; and that there is a widget, with its token and those of the controls.
    @MainActor func testMessagesInsideTheAppAndLiveActivitiesSendWhatTheREADMESays() async {
        let world = World()
        world.server.inApp = ["campaigns": [campaign("a"), campaign("b")], "refreshAfter": 3_600]
        world.server.sendsCodes = true
        world.server.setActivity("trip-7", #"{"state": {"minutes": 7}, "timestamp": 1800000000, "ended": false}"#)
        let core = await world.launch()
        await core.waitUntilIdle()
        let stage = FakeStage()
        core.inApp.stage = stage
        core.inApp.appIsActive()
        stage.press("go")
        core.inApp.appIsAway()
        core.inApp.appIsActive()
        stage.dismiss()
        await core.waitUntilIdle()

        let desk = ActivityDesk(core: core, storage: FakeStorage()) { _ in nil }
        await desk.allowsStarts(of: "Trip", token: "aa", channels: false)
        await desk.shows("trip-7", of: "Trip", token: "bb") { _ in }
        await desk.ended("trip-7")
        await WidgetDesk(core: core, storage: FakeStorage()) { SeenWidgets(placed: PlacedWidgets(widgets: true, token: "cc", controls: ["dd"])) }.sync()
        await core.waitUntilIdle()

        let own = world.server.calls.filter { !["PUT /device", "GET /in-app"].contains($0.line) }
        XCTAssertEqual(entries(own), [
            "DELETE /device/activities/* ",
            // Shown, then the button pressed; and closed with none.
            "POST /in-app/*/events button,event,ticket",
            "POST /in-app/*/events event,ticket",
            "PUT /device/activities/* token",
            "PUT /device/activity-types/* channels,token",
            "PUT /device/widgets controls,token,widgets",
        ])
        // Whether a screen shows goes only with the registration.
        let headers = Set(own.flatMap { $0.headers.keys })
        XCTAssertEqual(headers.sorted(), ["Content-Type", "X-App-Key", "X-Device-Id", "X-Device-Secret"])
    }
}
