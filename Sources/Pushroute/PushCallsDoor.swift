import Foundation

/// What `PushrouteCalls` needs of this library: the calls of the server as this device, and a place for its notes.
/// It is no part of the interface for apps.
@_spi(PushrouteCalls) public struct PushCallsDoor: Sendable {
    public struct Answer: Sendable, Equatable {
        public let status: Int
        public let body: Data
        /// Asking the same again gets the same, as from a server that does not know the call.
        public var isFinal = false
    }

    let core: PushCore
    let storage: any PushStorage

    public static var live: PushCallsDoor {
        PushCallsDoor(core: Push.core, storage: DefaultsStorage(defaults: .standard, key: "pushroute.sdk.calls"))
    }

    /// Which installation this is, and which of its registrations: with another one the server knows nothing of before. Nil: none.
    public var installation: String? { core.state.deviceId.map { "\($0)#\(core.registration)" } }

    public var notes: Data? { storage.load() }

    public func save(_ notes: Data?) { storage.save(notes) }

    /// Nil: the device is not registered, or no answer came.
    public func ask(_ method: String, _ path: [String], _ body: Data? = nil) async -> Answer? {
        guard var server = await core.registeredServer() else { return nil }
        server.timeout = 10
        switch await server.send(method, path, body) {
        case let .success(data): return Answer(status: 200, body: data)
        case .failure(.offline): return nil
        case let .failure(.refused(refusal)):
            if refusal.code == ServerRefusal.unknownDevice { core.deviceIsUnknown() }
            let isFinal = !PushServer.Failure.refused(refusal).isTransient && refusal.code != ServerRefusal.unknownDevice
            return Answer(status: refusal.status, body: Data(), isFinal: isFinal)
        }
    }

    public func warn(_ line: String) { core.environment.logger.log(.warning, line) }

    /// The app came to the screen, or has a connection again.
    public func onWake(_ handler: @escaping @Sendable () -> Void) { core.environment.system.onWake(handler) }
}
