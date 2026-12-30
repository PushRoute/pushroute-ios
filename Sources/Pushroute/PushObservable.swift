#if canImport(Observation)
import Foundation
import Observation

/// The state of the SDK for SwiftUI: a view that reads `Push.observable.state`
/// is drawn again when it changes.
@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
@MainActor @Observable
public final class PushObservableState {
    /// The one of the app: `Push.observable`.
    public static let shared = PushObservableState(core: Push.core)

    /// Everything, as `Push.state`.
    public private(set) var state: PushState

    /// `state.tags`.
    public var tags: [String: PushTagValue] { state.tags }
    /// `state.groups`.
    public var groups: Set<String> { state.groups }
    /// `state.permission`.
    public var permission: PushPermission { state.permission }
    /// `state.userId`.
    public var userId: String? { state.userId }
    /// `state.deviceId`.
    public var deviceId: String? { state.deviceId }
    /// `state.isOptedIn`.
    public var isOptedIn: Bool { state.isOptedIn }
    /// `state.isTokenRegistered`.
    public var isTokenRegistered: Bool { state.isTokenRegistered }

    init(core: PushCore) {
        state = core.state
        core.observe { [weak self] new in
            // The SDK delivers on the main thread.
            MainActor.assumeIsolated { self?.state = new }
        }
        // A change between the two lines above was not seen by either.
        state = core.state
    }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
extension Push {
    /// The state of the SDK for SwiftUI: a view that reads it is drawn again when it changes.
    @MainActor public static var observable: PushObservableState { .shared }
}
#endif
