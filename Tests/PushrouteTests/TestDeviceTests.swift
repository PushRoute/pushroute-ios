import Foundation
import XCTest

@testable import Pushroute

/// The code that adds a device to the test devices: asked by the device, accepted by a member in the console.
final class TestDeviceTests: XCTestCase {
    private func core(_ world: World, development: Bool = true) async -> PushCore {
        let core = world.process()
        let made = PushCore(environment: {
            var environment = core.environment
            environment.isDevelopmentBuild = { development }
            return environment
        }())
        return await world.start(made)
    }

    func testADevelopmentBuildGetsTheCodeOfTheServer() async throws {
        let world = World()
        let core = await core(world)
        let code = try await core.testDeviceCode()
        XCTAssertEqual(code, PushTestDeviceCode(code: "ABCDEFGHJK", expiresAt: Date(timeIntervalSince1970: 1_800_000_600)))
        XCTAssertEqual(code.formatted, "ABCDE-FGHJK")
        let call = world.server.calls.last { $0.line == "POST /device/test-code" }
        XCTAssertEqual(call?.body, "")
        XCTAssertEqual(call?.headers["X-Device-Id"], world.deviceId)
    }

    func testAnyOtherBuildSendsNothing() async {
        let world = World()
        let core = await core(world, development: false)
        let before = world.server.lines
        await XCTAssertThrowsAsync(try await core.testDeviceCode(), PushTestDeviceError.notADevelopmentBuild)
        XCTAssertEqual(world.server.lines, before)
    }

    func testBeforeTheDeviceIsRegisteredNothingIsSent() async {
        let world = World()
        world.server.offline = true
        let core = await core(world)
        await XCTAssertThrowsAsync(try await core.testDeviceCode(), PushTestDeviceError.notRegistered)
        XCTAssertFalse(world.server.lines.contains("POST /device/test-code"))
    }

    func testTooManyAndRefusalsSayWhy() async {
        let world = World()
        world.server.sendsCodes = true
        let core = await core(world)
        world.server.answer("POST /device/test-code", with: 404, code: "not_found")
        await XCTAssertThrowsAsync(try await core.testDeviceCode(), PushTestDeviceError.refused(status: 404, code: "not_found"))
        world.server.answer("POST /device/test-code", HTTPAnswer(body: Data(#"{"code":"rate_limited"}"#.utf8), status: 429, retryAfter: "60"))
        await XCTAssertThrowsAsync(try await core.testDeviceCode(), PushTestDeviceError.tooManyRequests(retryAfter: 60))
    }

    func testOnlyAProfileThatLetsADebuggerInIsDevelopment() {
        func profile(_ allows: Bool) -> Data {
            let plist = try! PropertyListSerialization.data(fromPropertyList: ["Entitlements": ["get-task-allow": allows]], format: .xml, options: 0)
            return Data([0x30, 0x82, 0x01]) + plist + Data([0x00, 0xA0])
        }
        XCTAssertTrue(PushBuild.allowsDebugger(profile: profile(true)))
        XCTAssertFalse(PushBuild.allowsDebugger(profile: profile(false)))
        XCTAssertFalse(PushBuild.allowsDebugger(profile: Data("not a profile".utf8)))
    }
}

private func XCTAssertThrowsAsync<E: Error & Equatable>(_ expression: @autoclosure () async throws -> some Any, _ expected: E, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("no error", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? E, expected, file: file, line: line)
    }
}
