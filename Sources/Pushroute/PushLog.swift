import Foundation
import os

/// Where the log lines go. Lines above the debug level never carry a token, a
/// user id or a key, and no line at any level carries the device secret.
final class PushLogger: @unchecked Sendable {
    typealias Sink = @Sendable (PushLogLevel, String) -> Void

    private let lock = NSLock()
    private var current = PushLogLevel.warning
    /// The app's own, as a bridge that shows the lines in another language's console.
    private var handler: Sink?
    private let sink: Sink
    /// Where the app's handler runs, one line at a time and in order. A line may be written while the SDK holds its state,
    /// and a handler that asks the SDK for something there would wait for itself.
    private let queue = DispatchQueue(label: "pushroute.log")

    init(sink: @escaping Sink = PushLogger.system) { self.sink = sink }

    var level: PushLogLevel {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }

    /// Also gets every line the level lets through. Nil takes it away.
    func setHandler(_ handler: Sink?) {
        lock.lock()
        let old = self.handler
        self.handler = handler
        lock.unlock()
        // What the last one held goes here, with nothing locked: it may call the SDK as it goes, and the SDK writes a line.
        _ = old
    }

    func log(_ level: PushLogLevel, _ message: @autoclosure () -> String) {
        let (current, handler) = { () -> (PushLogLevel, Sink?) in
            lock.lock()
            defer { lock.unlock() }
            return (self.current, self.handler)
        }()
        guard level != .none, level <= current else { return }
        let text = message()
        sink(level, text)
        if let handler { queue.async { handler(level, text) } }
    }

    /// Waits until the app's handler has every line written so far. For the tests.
    func drain() { queue.sync {} }

    private static let logger = Logger(subsystem: "Pushroute", category: "sdk")

    private static let system: Sink = { level, message in
        let logger = PushLogger.logger
        switch level {
        case .error: logger.error("\(message, privacy: .public)")
        case .warning: logger.warning("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        default: logger.debug("\(message, privacy: .public)")
        }
    }
}
