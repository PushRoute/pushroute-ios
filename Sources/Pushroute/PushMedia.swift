import Foundation
import UniformTypeIdentifiers
import UserNotifications

/// What the system shows inside a notification, with its own limits (`UNNotificationAttachment`).
enum MediaKind: String, Sendable {
    case image, video, audio

    /// The system refuses a file with one byte more.
    var maxBytes: Int64 {
        switch self {
        case .image: return 10 * 1024 * 1024
        case .video: return 50 * 1024 * 1024
        case .audio: return 5 * 1024 * 1024
        }
    }

    /// The content types it takes, with the extension each file gets: the system
    /// tells the kind of a file by it.
    private var formats: [String: String] {
        switch self {
        case .image:
            return ["image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif", "image/heic": "heic"]
        case .video:
            return ["video/mp4": "mp4", "video/x-m4v": "m4v", "video/quicktime": "mov", "video/mpeg": "mpg"]
        case .audio:
            return [
                "audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/mp4": "m4a", "audio/m4a": "m4a", "audio/x-m4a": "m4a",
                "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/vnd.wave": "wav",
                "audio/aiff": "aiff", "audio/x-aiff": "aiff",
            ]
        }
    }

    /// The extension for a file of this content type. Nil: the system would not show it as this kind.
    /// - Parameter address: tells what it is when the server does not, as a bucket that says "bytes".
    func fileExtension(contentType: String?, address: URL) -> String? {
        let type = (contentType ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if let known = formats[type] { return known }
        guard ["", "application/octet-stream", "binary/octet-stream"].contains(type) else { return nil }
        let named = address.pathExtension.lowercased() == "jpeg" ? "jpg" : address.pathExtension.lowercased()
        return formats.values.contains(named) ? named : nil
    }
}

struct MediaFile: Equatable, Sendable {
    let url: URL
    let kind: MediaKind

    /// Nil when the system does not take the file.
    func attachment() -> UNNotificationAttachment? {
        var options: [String: Any] = [:]
        if let type = UTType(filenameExtension: url.pathExtension) {
            options[UNNotificationAttachmentOptionsTypeHintKey] = type.identifier
        }
        return try? UNNotificationAttachment(identifier: kind.rawValue, url: url, options: options)
    }
}

/// Brings a picture, a video or a sound to a file. The service extension may use
/// 24 MB of memory, so nothing is ever held whole.
struct MediaDownloader: Sendable {
    var configuration: @Sendable () -> URLSessionConfiguration = {
        let settings = URLSessionConfiguration.ephemeral
        // An ephemeral session caches in memory.
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        return settings
    }
    /// Asked for the address and for every one it redirects to.
    var isAllowed: @Sendable (URL) -> Bool = { $0.scheme?.lowercased() == "https" }
    var directory = FileManager.default.temporaryDirectory.appendingPathComponent("push-media", isDirectory: true)

    /// Nil when it cannot be had, is not what the system takes, or the task was canceled.
    func fetch(_ address: URL, _ kind: MediaKind) async -> MediaFile? {
        guard isAllowed(address) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The time goes in the name: reading it from the file system needs a declared reason.
        let name = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)"
        let download = MediaDownload(kind: kind, target: directory.appendingPathComponent(name), isAllowed: isAllowed)
        return await download.run(address, configuration())
    }

    /// Removes what earlier notifications left: the system copies what it shows, and
    /// an extension that ran out of time leaves its files behind.
    func sweep(olderThan age: TimeInterval = 600) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let limit = Date().timeIntervalSince1970 - age
        for file in files where (file.lastPathComponent.split(separator: "-").first.flatMap { Double($0) } ?? 0) <= limit {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// One download. The session calls it from one queue, one call at a time; only the answer is shared with who waits.
private final class MediaDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let kind: MediaKind
    private let partial: URL
    private let isAllowed: @Sendable (URL) -> Bool
    private var handle: FileHandle?
    private var fileExtension: String?
    private var count: Int64 = 0
    private var failed = false
    private let lock = NSLock()
    private var answer: CheckedContinuation<MediaFile?, Never>?
    /// It ended before anybody waited, as one canceled at once.
    private var early: MediaFile??

    init(kind: MediaKind, target: URL, isAllowed: @escaping @Sendable (URL) -> Bool) {
        (self.kind, partial, self.isAllowed) = (kind, target, isAllowed)
    }

    func run(_ address: URL, _ configuration: URLSessionConfiguration) async -> MediaFile? {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // Compressed, the length announced would not be the one that arrives.
        var request = URLRequest(url: address)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // Whoever hosts the file learns neither the app nor the language of the phone.
        request.setValue(URLSessionTransport.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                let ended = early
                if ended == nil { answer = continuation }
                lock.unlock()
                if let ended { continuation.resume(returning: ended) }
                task.resume()
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Not followed, the redirection itself is the answer, and it is not a 200.
        completionHandler(request.url.map(isAllowed) == true ? request : nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.expectedContentLength <= kind.maxBytes,
              let address = http.url, isAllowed(address),
              let found = kind.fileExtension(contentType: http.value(forHTTPHeaderField: "Content-Type"), address: address),
              FileManager.default.createFile(atPath: partial.path, contents: nil),
              let file = try? FileHandle(forWritingTo: partial) else {
            failed = true
            completionHandler(.cancel)
            return
        }
        (fileExtension, handle) = (found, file)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !failed, let handle else { return }
        count += Int64(data.count)
        // Whatever length was announced, or none.
        if count <= kind.maxBytes, (try? handle.write(contentsOf: data)) != nil { return }
        failed = true
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        var file: MediaFile?
        if error == nil, !failed, count > 0, let fileExtension {
            let target = partial.appendingPathExtension(fileExtension)
            if (try? FileManager.default.moveItem(at: partial, to: target)) != nil { file = MediaFile(url: target, kind: kind) }
        }
        if file == nil { try? FileManager.default.removeItem(at: partial) }
        lock.lock()
        let waiting = answer
        answer = nil
        if waiting == nil { early = .some(file) }
        lock.unlock()
        waiting?.resume(returning: file)
    }
}

/// What has been fetched so far for one notification. The system may ask for it at any moment.
final class FoundMedia: @unchecked Sendable {
    private let lock = NSLock()
    /// By preference: 0 is the best.
    private var found: [Int: (file: MediaFile, attachment: UNNotificationAttachment)] = [:]
    private var isClosed = false

    /// False: the system does not take the file, or it came too late. It is deleted then.
    @discardableResult
    func add(_ file: MediaFile, rank: Int) -> Bool {
        let attachment = file.attachment()
        lock.lock()
        let isKept = !isClosed && attachment != nil
        if isKept, let attachment { found[rank] = (file, attachment) }
        lock.unlock()
        if !isKept { try? FileManager.default.removeItem(at: file.url) }
        return isKept
    }

    var best: Int? { lock.lock(); defer { lock.unlock() }; return found.keys.min() }

    /// The best there is. Nothing is taken afterwards, and the other files are deleted.
    func take() -> UNNotificationAttachment? {
        lock.lock()
        let all = found.sorted { $0.key < $1.key }.map(\.value)
        (found, isClosed) = ([:], true)
        lock.unlock()
        all.dropFirst().forEach { try? FileManager.default.removeItem(at: $0.file.url) }
        return all.first?.attachment
    }
}
