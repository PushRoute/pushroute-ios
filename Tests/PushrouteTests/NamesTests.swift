import Foundation
import XCTest

@testable import Pushroute
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// Two names for one thing: the first one, which apps already use, and that of the other SDKs.
final class NamesTests: XCTestCase {
    override func tearDown() {
        Push.setLoginProofProvider(nil)
        super.tearDown()
    }

    private func proof() async -> String? { await Push.core.proofProvider?("user-1") }

    func testTheProviderOfProofsIsOneWhateverItsName() async {
        Push.onLoginProofNeeded { "old \($0)" }
        var given = await proof()
        XCTAssertEqual(given, "old user-1")
        Push.setLoginProofProvider { "new \($0)" }
        given = await proof()
        XCTAssertEqual(given, "new user-1", "the last one set")
        Push.onLoginProofNeeded { "old again \($0)" }
        given = await proof()
        XCTAssertEqual(given, "old again user-1", "the last one set")

        // Either name takes away what the other set.
        Push.setLoginProofProvider(nil)
        XCTAssertNil(Push.core.proofProvider)
        Push.setLoginProofProvider { _ in "new" }
        Push.onLoginProofNeeded(nil)
        XCTAssertNil(Push.core.proofProvider)
    }

    func testTheProviderOfObjectiveCIsTheSameOne() async {
        PushObjC.onLoginProofNeeded { userId, reply in reply("old \(userId)") }
        var given = await proof()
        XCTAssertEqual(given, "old user-1")
        PushObjC.setLoginProofProvider { userId, reply in
            reply("new \(userId)")
            reply("a second answer counts for nothing")
        }
        given = await proof()
        XCTAssertEqual(given, "new user-1")
        PushObjC.onLoginProofNeeded(nil)
        XCTAssertNil(Push.core.proofProvider)
        for name in ["setLoginProofProvider:", "onLoginProofNeeded:"] {
            XCTAssertTrue(PushObjC.responds(to: NSSelectorFromString(name)), name)
        }
    }

    #if canImport(ActivityKit) && os(iOS)
    func testLiveActivitiesHaveTwoNamesAndOneType() throws {
        guard #available(iOS 16.2, *) else { throw XCTSkip("Live Activities are from iOS 16.2") }
        XCTAssertTrue(Push.LiveActivities.self == Push.Activities.self)
        XCTAssertEqual(Push.LiveActivities.ofTheApp, "app")
    }
    #endif
}

#if canImport(ActivityKit) && os(iOS)
/// An app may have used the first name as the name of a type.
@available(iOS 16.2, *)
extension Push.Activities {
    fileprivate static var ofTheApp: String { "app" }
}
#endif
