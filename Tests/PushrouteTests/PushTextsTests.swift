import UserNotifications
import XCTest

@testable import Pushroute

final class PushTextsTests: XCTestCase {
    private func content(title: String, subtitle: String = "", body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        (content.title, content.subtitle, content.body) = (title, subtitle, body)
        return content
    }

    private let all: [String: Any] = [
        "aps": ["alert": ["title-loc-key": "order_title", "title-loc-args": ["7"], "subtitle-loc-key": "order_sub", "loc-key": "order_body"]],
        "push": ["id": "m1", "texts": ["title": "Hi", "subtitle": "you", "body": "there"]],
    ]

    func testTheTextOfTheMessageShowsWhereTheAppHasNone() {
        let shown = content(title: "order_title", subtitle: "order_sub", body: "")
        PushTexts(userInfo: all).put(on: shown)
        XCTAssertEqual([shown.title, shown.subtitle, shown.body], ["Hi", "you", "there"])
    }

    func testTheTextOfTheAppStays() {
        let shown = content(title: "Your order 7", subtitle: "order_sub", body: "It is on its way")
        PushTexts(userInfo: all).put(on: shown)
        XCTAssertEqual([shown.title, shown.subtitle, shown.body], ["Your order 7", "you", "It is on its way"])
    }

    func testAMessageThatSaysItsTextIsNotTouched() {
        for info: [String: Any] in [
            [:], ["aps": ["alert": "order_title"], "push": ["id": "m1"]],
            ["aps": ["alert": ["title": "order_title"]], "push": ["id": "m1", "texts": ["title": "Hi"]]],
            // A platform that sends no text of its own.
            ["aps": ["alert": ["title-loc-key": "order_title"]], "push": ["id": "m1"]],
            ["aps": ["alert": ["title-loc-key": 7]], "push": ["id": "m1", "texts": ["title": 7]]],
        ] {
            let shown = content(title: "order_title", body: "")
            PushTexts(userInfo: info).put(on: shown)
            XCTAssertEqual([shown.title, shown.subtitle, shown.body], ["order_title", "", ""])
        }
    }
}
