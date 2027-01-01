import Foundation
#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

/// What the phone has of the app that can be drawn again: its widgets, and its controls in Control Center.
struct PlacedWidgets: Codable, Equatable, Sendable {
    /// There is a widget of the app somewhere.
    var widgets = false
    /// By which Apple has the widgets drawn again, from iOS 26 on.
    var token: String?
    /// One for each control, from iOS 18 on.
    var controls: [String]?

    var isEmpty: Bool { !widgets && token == nil && controls == nil }

    /// As many as the platform takes, and only what can be a token.
    static let controlLimit = 16

    init(widgets: Bool = false, token: String? = nil, controls: [String] = []) {
        self.widgets = widgets
        self.token = widgets ? token.flatMap { PushLimits.isActivityToken($0) ? $0 : nil } : nil
        let good = Set(controls.filter(PushLimits.isActivityToken)).sorted().prefix(Self.controlLimit)
        self.controls = good.isEmpty ? nil : Array(good)
    }
}

/// What the system said of them just now.
struct SeenWidgets: Equatable, Sendable {
    var placed: PlacedWidgets
    /// False: it said nothing of the controls, and the server goes on with those it was told.
    var knowsControls = true
}

/// Tells the server which widgets and controls of the app there are (docs/widgets.md). It knows nothing of WidgetKit, so it
/// is tested without it.
///
/// Only the last word counts, and the app is opened often: what could not be said waits for the next time.
actor WidgetDesk {
    /// What the server knows, as far as this phone does.
    struct Notes: Codable, Equatable {
        /// Of which installation, and of which of its registrations: see `Persisted.registration`.
        var deviceId: String?
        var registration = 0
        var told: PlacedWidgets
        var at: Double
        /// The server did not take it, as one from before the widgets.
        var isRefused = false
    }

    private let core: PushCore
    private let storage: any PushStorage
    /// Nil: the system did not say.
    private let look: @Sendable () async -> SeenWidgets?
    private var isBusy = false
    private var needsAnother = false
    /// How many times in a row the server did not know the device.
    private var unknown = 0

    /// The server forgets a token that Apple calls dead: now and then it hears it again.
    private static let toldFor: Double = 7 * 86_400
    private static let refusedFor: Double = 86_400

    init(core: PushCore, storage: any PushStorage, look: @escaping @Sendable () async -> SeenWidgets?) {
        (self.core, self.storage, self.look) = (core, storage, look)
    }

    /// Says what the server does not know yet. Call it at launch and when the app wakes.
    func sync() async {
        guard !isBusy else {
            needsAnother = true
            return
        }
        isBusy = true
        repeat {
            needsAnother = false
            await syncOnce()
        } while needsAnother
        isBusy = false
    }

    /// The device has to register again, and this is told again after it. Once: a server that never knows the device would
    /// be asked with no pause.
    func registrationLost() async {
        if !isBusy, unknown < 2 { await sync() }
    }

    /// After `eraseData`: the server has nothing of this phone, and here nothing stays.
    func forget() { storage.save(nil) }

    private func syncOnce() async {
        // Of a phone still locked nothing can be read: without this it would be told again.
        guard !core.isWaitingForNotes, let seen = await look() else { return }
        let notes = storage.load().flatMap { try? JSONDecoder().decode(Notes.self, from: $0) }
        var found = seen.placed
        if !seen.knowsControls {
            core.environment.logger.log(.debug, "the system did not say which controls there are")
            found.controls = notes?.told.controls
        }
        // An app with no widgets never makes a call for it.
        if found.isEmpty, notes?.told.isEmpty ?? true { return }
        let now = core.environment.now().timeIntervalSince1970
        if let notes, notes.told == found, notes.registration == core.registration, notes.deviceId == core.state.deviceId,
           (0..<(notes.isRefused ? Self.refusedFor : Self.toldFor)).contains(now - notes.at) { return }
        guard let server = await core.registeredServer(), let body = try? JSONEncoder().encode(found) else { return }
        let (registration, device) = (core.registration, server.installation.deviceId)
        let log = core.environment.logger
        log.log(.debug, "PUT device/widgets")
        var isRefused = false
        switch await server.send("PUT", ["device", "widgets"], body) {
        case .success: break
        case .failure(.offline): return
        case let .failure(.refused(refusal)):
            if refusal.slowsDown { return core.hold(refusal) }
            if refusal.code == ServerRefusal.unknownDevice {
                storage.save(nil)
                unknown += 1
                return core.deviceIsUnknown()
            }
            if PushServer.Failure.refused(refusal).isTransient { return }
            log.log(.warning, "the server refused to hear of the widgets: \(refusal.summary)")
            isRefused = true
        }
        unknown = 0
        // Erased while the server answered: nothing stays.
        guard core.state.deviceId == device else { return }
        storage.save(try? JSONEncoder().encode(Notes(deviceId: device, registration: registration, told: found, at: now, isRefused: isRefused)))
    }
}

/// What WidgetKit says and does. Nothing outside of an iPhone or an iPad.
enum SystemWidgets {
    /// The app brings an extension of widgets. Without one, WidgetKit is never asked.
    private static let areInApp: Bool = {
        guard let folder = Bundle.main.builtInPlugInsURL,
              let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return false }
        return all.contains { url in
            let point = Bundle(url: url)?.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
            return point?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension"
        }
    }()

    /// Nil: the system did not say.
    static func placed() async -> SeenWidgets? {
        #if canImport(WidgetKit) && os(iOS)
        guard areInApp else { return SeenWidgets(placed: PlacedWidgets()) }
        let there: Bool? = await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { done.resume(returning: (try? $0.get()).map { !$0.isEmpty }) }
        }
        guard let there else { return nil }
        var token: String?
        var controls: [String] = []
        // The SDK of Xcode 26 is the first that has it. Without the token the platform wakes the app, as before iOS 26.
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), there { token = await WidgetCenter.shared.currentPushInfo?.token.hexadecimal }
        #endif
        var knowsControls = true
        if #available(iOS 18.0, *) {
            if let all = try? await ControlCenter.shared.currentControls() {
                controls = all.compactMap { $0.pushInfo?.token.hexadecimal }
            } else {
                knowsControls = false
            }
        }
        return SeenWidgets(placed: PlacedWidgets(widgets: there, token: token, controls: controls), knowsControls: knowsControls)
        #else
        return SeenWidgets(placed: PlacedWidgets())
        #endif
    }

    /// Each one asks the app for what it shows, as if its time had come.
    static func redraw() {
        #if canImport(WidgetKit) && os(iOS)
        guard areInApp else { return }
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
        #endif
    }
}
