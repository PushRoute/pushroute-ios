#if os(iOS) && canImport(PushKit) && canImport(CallKit)
import AVFAudio
import CallKit
import Foundation
import PushKit
@_spi(PushrouteCalls) import Pushroute

/// What the app does with its calls. All of it is called on the main thread.
@MainActor public protocol PushCallsDelegate: AnyObject {
    /// The person answered: connect the call. False when it cannot be: the system then ends it. The system waits some seconds. After
    /// them `callEnded` says that it failed, and what this returns no longer counts.
    func callAnswered(_ call: PushCall) async -> Bool
    /// It is over, and it was not the app that said so: the person declined or hung up, nobody answered, or the backend ended it. Tell
    /// your backend when it does not know.
    func callEnded(_ call: PushCall, reason: PushCallEnd)
    /// The sound is of the call from now on: start it here and not before. False: it is no more.
    func callAudioChanged(isActive: Bool, session: AVAudioSession)
    /// The person muted it on the call screen, or stopped. Stop sending their sound: the system shows it as done.
    func callMuted(_ call: PushCall, isMuted: Bool)
    /// The person put it on hold, as to take another call, or came back to it. Neither side hears the other meanwhile: the system shows it
    /// as done.
    func callHeld(_ call: PushCall, isOnHold: Bool)
}

extension Push {
    /// Incoming calls that the app's backend makes: the phone rings with the call screen of the system, also with the app closed.
    ///
    /// Only for calls that arrive: one that begins in the app is refused. It needs the capability Push Notifications and the background mode Voice over IP.
    @MainActor public enum Calls {
        private static var phone: CallPhone?

        /// Call it at every launch in `application(_:didFinishLaunchingWithOptions:)`, after `Push.initialize`, and never later: the
        /// system launches the app in the background for a call, and ends it if the call does not show at once. Calling it again changes only
        /// the delegate.
        /// - Parameters:
        ///   - delegate: held weakly.
        ///   - configuration: the ringtone, the icon and the rest of what CallKit shows.
        public static func start(_ delegate: any PushCallsDelegate, configuration: CXProviderConfiguration? = nil) {
            if let phone {
                phone.delegate = delegate
                return
            }
            phone = CallPhone(delegate, configuration ?? .calls)
        }

        /// The person hung up in a screen of the app. The delegate is told with `callEnded`.
        public static func hangUp(_ id: String) { phone?.hangUp(PushCall.uuid(for: id)) }

        /// The call is over on the other side, and the app knew it by its own connection. The delegate is not told.
        public static func ended(_ id: String, reason: PushCallEnd = .ended) { phone?.book.ended(PushCall.uuid(for: id), reason) }
    }
}

extension CXProviderConfiguration {
    fileprivate static var calls: CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic, .phoneNumber, .emailAddress]
        return configuration
    }
}

@MainActor private final class CallKitScreen: CallScreen {
    let provider: CXProvider

    init(_ configuration: CXProviderConfiguration) { provider = CXProvider(configuration: configuration) }

    func ring(_ call: PushCall, done: @escaping @MainActor (Bool) -> Void) {
        let update = CXCallUpdate()
        let handle = call.callerHandle ?? call.callerName
        update.remoteHandle = CXHandle(type: Self.type(of: handle), value: handle)
        update.localizedCallerName = call.callerName
        update.hasVideo = call.isVideo
        update.supportsGrouping = false
        update.supportsUngrouping = false
        // Nobody would hear the keys.
        update.supportsDTMF = false
        provider.reportNewIncomingCall(with: call.uuid, update: update) { error in
            let shows = error == nil
            Task { @MainActor in done(shows) }
        }
    }

    func end(_ uuid: UUID, _ reason: PushCallEnd) {
        let why: CXCallEndedReason
        switch reason {
        case .ended: why = .remoteEnded
        case .answered: why = .answeredElsewhere
        case .declined: why = .declinedElsewhere
        case .unanswered: why = .unanswered
        case .failed: why = .failed
        }
        provider.reportCall(with: uuid, endedAt: nil, reason: why)
    }

    private static func type(of handle: String) -> CXHandle.HandleType {
        if handle.contains("@") { return .emailAddress }
        let isNumber = handle.contains(where: \.isNumber) && handle.allSatisfy { $0.isNumber || "+-() ".contains($0) }
        return isNumber ? .phoneNumber : .generic
    }
}

/// What the system calls, on the main thread because it was asked so.
@MainActor private final class CallPhone: NSObject {
    /// What the system gives and gets back on the same thread, which its types do not say.
    struct Held<Value>: @unchecked Sendable { let value: Value }

    weak var delegate: (any PushCallsDelegate)?
    let screen: CallKitScreen
    let book: CallBook
    private let desk: CallsDesk
    private let registry = PKPushRegistry(queue: .main)
    private let controller = CXCallController()

    init(_ delegate: any PushCallsDelegate, _ configuration: CXProviderConfiguration) {
        let door = PushCallsDoor.live
        let desk = CallsDesk(door: door)
        self.delegate = delegate
        self.desk = desk
        screen = CallKitScreen(configuration)
        book = CallBook(door: door, screen: screen)
        super.init()
        book.onEnd = { [weak self] in self?.delegate?.callEnded($0, reason: $1) }
        screen.provider.setDelegate(self, queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        door.onWake { Task { await desk.sync() } }
    }

    func hangUp(_ uuid: UUID) {
        controller.request(CXTransaction(action: CXEndCallAction(call: uuid))) { [weak self] error in
            // The system does not know it: the app is told all the same.
            guard error != nil else { return }
            Task { @MainActor in self?.book.hungUp(uuid) }
        }
    }
}

extension CallPhone: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        Task { await desk.has(token) }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        Task { await desk.lost() }
    }

    nonisolated func pushRegistry(
        _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        let call = PushCall(payload.dictionaryPayload)
        let done = Held(value: completion)
        // Before this returns: it may not wait for another turn of the thread.
        MainActor.assumeIsolated { book.arrived(call) { done.value() } }
    }
}

extension CallPhone: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) { MainActor.assumeIsolated { book.reset() } }

    private struct Action: CallAction {
        let action: CXAction
        var id: UUID { action.uuid }
        var isComplete: Bool { action.isComplete }
        func fulfill() { action.fulfill() }
        func fail() { action.fail() }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        let (uuid, held) = (action.callUUID, Held(value: action))
        MainActor.assumeIsolated {
            book.answer(uuid, Action(action: held.value)) { [weak self] call in await self?.delegate?.callAnswered(call) ?? false }
        }
    }

    nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        guard let action = action as? CXAnswerCallAction else { return }
        let (uuid, held) = (action.callUUID, Held(value: action))
        MainActor.assumeIsolated { book.answerIsLate(uuid, Action(action: held.value)) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        let (uuid, held) = (action.callUUID, Held(value: action))
        MainActor.assumeIsolated { book.end(uuid, Action(action: held.value)) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let (uuid, isMuted, held) = (action.callUUID, action.isMuted, Held(value: action))
        MainActor.assumeIsolated {
            book.change(uuid, Action(action: held.value)) { call in delegate.map { $0.callMuted(call, isMuted: isMuted) } != nil }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        let (uuid, isOnHold, held) = (action.callUUID, action.isOnHold, Held(value: action))
        MainActor.assumeIsolated {
            book.change(uuid, Action(action: held.value)) { call in delegate.map { $0.callHeld(call, isOnHold: isOnHold) } != nil }
        }
    }

    // Not of this version. Any part of the app may ask the system for them, and without an answer they wait until their time is out.
    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) { action.fail() }
    nonisolated func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) { action.fail() }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) { audio(audioSession, isActive: true) }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) { audio(audioSession, isActive: false) }

    private nonisolated func audio(_ session: AVAudioSession, isActive: Bool) {
        let held = Held(value: session)
        MainActor.assumeIsolated { delegate?.callAudioChanged(isActive: isActive, session: held.value) }
    }
}
#endif
