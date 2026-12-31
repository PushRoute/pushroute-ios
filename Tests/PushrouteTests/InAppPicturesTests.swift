import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Pushroute

/// The pictures of the messages inside the app: what is kept of them, for how long, and what is drawn.
final class InAppPicturesTests: MediaTestCase {
    private lazy var pictures = InAppPictures(downloader: downloader)
    private var address: URL { url("a.png") }

    /// A picture of one colour, as a file.
    private func file(_ width: Int, _ height: Int, _ type: UTType = .png, orientation: Int = 1) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return data as Data
    }

    private func serve(_ data: Data, type: String = "image/png") { StubWeb.serve([address.absoluteString: .init(type: type, chunks: [data])]) }

    func testAPictureIsFetchedOnceAndIsThereWithoutAConnection() async throws {
        serve(try file(40, 20))
        let first = await pictures.picture(address)
        XCTAssertEqual(first.map { [$0.image.width, $0.image.height] }, [40, 20])
        XCTAssertEqual(files.count, 1, "nothing is left of the download")
        StubWeb.serve([:])
        let second = await pictures.picture(address)
        XCTAssertNotNil(second)
        XCTAssertEqual(StubWeb.requests, [])
        // Another address is another picture.
        let other = await pictures.picture(url("b.png"))
        XCTAssertNil(other)
    }

    func testItIsKeptForAMonth() async throws {
        let clock = Clock()
        pictures.now = { clock.now }
        serve(try file(4, 4))
        _ = await pictures.picture(address)
        clock.advance(29 * 86_400)
        _ = await pictures.picture(address)
        XCTAssertEqual(StubWeb.requests.count, 1)
        clock.advance(2 * 86_400)
        _ = await pictures.picture(address)
        XCTAssertEqual(StubWeb.requests.count, 2)
        XCTAssertEqual(files.count, 1, "the old one is gone")
        // One from the future, as after the clock was set back, would never grow old.
        clock.setTime(by: -86_400)
        _ = await pictures.picture(address)
        XCTAssertEqual(StubWeb.requests.count, 3)
        XCTAssertEqual(files.count, 1)
    }

    /// As from a server that had a bad moment: the message would go without its picture for a month.
    func testWhatIsNoPictureIsNotKept() async throws {
        let good = try file(400, 400, .jpeg)
        for bad in [Data("<html></html>".utf8), Data([0x89, 0x50, 0x4E, 0x47]), good.prefix(20)] {
            serve(Data(bad))
            let none = await pictures.picture(address)
            XCTAssertNil(none)
            XCTAssertEqual(files, [])
        }
        serve(good, type: "image/jpeg")
        let now = await pictures.picture(address)
        XCTAssertNotNil(now)
    }

    func testAMessageShowsWithoutThePictureThatCannotBeHad() async {
        for page in [StubWeb.Page(status: 404), .init(type: "text/html"), .init(redirect: "http://media.test/b.png"), .init(breaks: true)] {
            StubWeb.serve([address.absoluteString: page])
            let none = await pictures.picture(address)
            XCTAssertNil(none, "\(page)")
        }
        StubWeb.serve(["http://media.test/a.png": .init()])
        let plain = await pictures.picture(URL(string: "http://media.test/a.png")!)
        XCTAssertNil(plain)
        XCTAssertEqual(StubWeb.requests, [], "only over https")
        await assertNoFiles()
    }

    func testAPictureIsNoLargerThanAScreenNeedsAndStandsAsItWasTaken() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let place = directory.appendingPathComponent("x")
        func drawn(_ data: Data) throws -> [Int]? {
            try data.write(to: place)
            return InAppPicture(place).map { [$0.image.width, $0.image.height] }
        }
        XCTAssertEqual(try drawn(file(3_200, 1_600)), [1_600, 800])
        XCTAssertEqual(try drawn(file(10, 10)), [10, 10], "a small one is not made larger")
        // 6: the phone that took it was on its side.
        XCTAssertEqual(try drawn(file(40, 20, .jpeg, orientation: 6)), [20, 40])
    }

    /// A small file may be a very large picture, and some formats are unpacked whole to be drawn small.
    func testAPictureOfTooManyPixelsIsNotDrawn() throws {
        func grey(_ width: Int, _ height: Int) throws -> URL {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let place = directory.appendingPathComponent("\(width)x\(height).png")
            let target = try XCTUnwrap(CGImageDestinationCreateWithURL(place as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(target))
            return place
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertNotNil(InAppPicture(try grey(8_000, 5_000)))
        XCTAssertNil(InAppPicture(try grey(8_000, 5_001)))
    }

    func testErasingTakesThemToo() async throws {
        let world = World()
        serve(try file(4, 4))
        world.pictures = pictures
        let core = await world.launch()
        _ = await pictures.picture(address)
        XCTAssertEqual(files.count, 1)
        // Not when it could not be done: then nothing changes.
        world.server.offline = true
        do { try await core.erase(); XCTFail("it must throw") } catch {}
        XCTAssertEqual(files.count, 1)
        world.server.offline = false
        try await core.erase()
        XCTAssertEqual(files, [])
    }
}
