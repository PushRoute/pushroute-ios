import CryptoKit
import Foundation
import ImageIO

/// The pictures of the messages inside the app, kept for a while: one that shows again, or
/// without a connection, does not fetch it again.
struct InAppPictures: Sendable {
    var downloader: MediaDownloader
    /// Then the message shows without it. It goes on coming, and is there the next time.
    var patience: TimeInterval = 2
    var now: @Sendable () -> Date = { Date() }

    private static let keptFor: TimeInterval = 30 * 86_400

    static let live: InAppPictures = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return InAppPictures(downloader: MediaDownloader(directory: caches.appendingPathComponent("pushroute-inapp", isDirectory: true)))
    }()

    /// Ready to be drawn. A file that is no picture is not kept: the message would go without one until it expired.
    func picture(_ address: URL) async -> InAppPicture? {
        guard let file = await fetch(address) else { return nil }
        let picture = InAppPicture(file)
        if picture == nil { try? FileManager.default.removeItem(at: file) }
        return picture
    }

    /// Those kept say what the person was shown.
    func forget() { try? FileManager.default.removeItem(at: downloader.directory) }

    func fetch(_ address: URL) async -> URL? {
        let folder = downloader.directory
        let name = SHA256.hash(data: Data(address.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // The time goes in the name: reading it from the file system needs a declared reason.
        for file in files {
            let at = file.lastPathComponent.split(separator: "-").first.flatMap { Double($0) } ?? 0
            if !(0..<Self.keptFor).contains(now().timeIntervalSince1970 - at) { try? FileManager.default.removeItem(at: file) }
            else if file.lastPathComponent.contains("-" + name + ".") { return file }
        }
        let (downloader, at) = (downloader, Int(now().timeIntervalSince1970))
        let first = First()
        Task {
            guard let found = await downloader.fetch(address, .image) else { return first.answer(nil) }
            let kept = folder.appendingPathComponent("\(at)-\(name).\(found.url.pathExtension)")
            try? FileManager.default.removeItem(at: kept)
            first.answer((try? FileManager.default.moveItem(at: found.url, to: kept)) != nil ? kept : found.url)
        }
        Task { [patience] in
            try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
            first.answer(nil)
        }
        return await withCheckedContinuation { first.wait($0) }
    }

    /// The first of the two that ends.
    private final class First: @unchecked Sendable {
        private let lock = NSLock()
        private var said: URL??
        private var waiting: CheckedContinuation<URL?, Never>?

        func answer(_ url: URL?) {
            lock.lock()
            let waits = said == nil ? waiting : nil
            if said == nil { said = .some(url) }
            waiting = nil
            lock.unlock()
            waits?.resume(returning: url)
        }

        func wait(_ continuation: CheckedContinuation<URL?, Never>) {
            lock.lock()
            let known = said
            if known == nil { waiting = continuation }
            lock.unlock()
            if let known { continuation.resume(returning: known) }
        }
    }
}

/// A picture ready to be drawn, no larger than a screen needs. Made off the main thread.
struct InAppPicture: @unchecked Sendable {
    // Never changed after it is made.
    let image: CGImage

    /// Some formats are unpacked whole however small they are drawn. The same as on Android.
    static let mostPixels = 40_000_000

    init?(_ file: URL, side: Int = 1_600) {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = about[kCGImagePropertyPixelWidth] as? Int, let height = about[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= Self.mostPixels / height,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        self.image = image
    }
}
