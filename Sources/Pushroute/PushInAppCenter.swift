import Foundation

/// Where the messages are drawn. Tests replace it.
@MainActor protocol InAppStage: AnyObject {
    /// False when there is nowhere to draw it now. `ended` is called once: with the button that
    /// was pressed, or nil when it was closed some other way.
    func show(_ campaign: InAppCampaign, image: InAppPicture?, ended: @escaping @MainActor (PushInAppButton?) -> Void) -> Bool
    /// Takes away what is shown, and calls its `ended`.
    func dismiss()
    /// Asks Apple for its window to review the app, in the screen of the app. False when there is none to ask in.
    func askForReview() -> Bool
}

/// Decides when a message shows: one for each thing that happens, one at a time, the most
/// important first.
@MainActor final class InAppCenter {
    struct Environment {
        /// Seconds of the clock that only goes forward: a person may change the time of the phone.
        var now: @Sendable () -> TimeInterval
        /// Runs something later, and answers how to take it back.
        var wait: @MainActor (_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (() -> Void)
        /// Brings the picture. Nil when it cannot, or takes too long.
        var fetch: @Sendable (URL) async -> InAppPicture?
        /// The system would still show its question about notifications.
        var canAsk: () -> Bool
        var ask: () -> Void
        var open: (URL) -> Void
        var report: (InAppReport) -> Void
        var log: (String) -> Void
    }

    private let store: InAppStore
    private let environment: Environment
    var stage: (any InAppStage)?
    var shouldShow: (@MainActor (PushInAppMessage) -> Bool)?
    private var buttonHandlers: [Int: @MainActor (PushInAppButtonEvent) -> Void] = [:]
    private var nextHandler = 0

    private struct Happened { let event: String?, at: TimeInterval }
    private struct Pending { let campaign: InAppCampaign, due: TimeInterval }

    private(set) var isPaused = false
    private var isActive = false
    private var leftAt: TimeInterval?
    /// What happened lately and showed nothing: the messages may still be on their way.
    private var happened: [Happened] = []
    private var pending: [Pending] = []
    private var stopWaiting: (() -> Void)?
    /// On the screen, or about to be while its picture comes.
    private(set) var current: InAppCampaign?
    /// Which showing `current` is of: what comes late of another one is not.
    private var turn = 0
    /// Until then the window of the store may be on the screen: Apple does not say when it goes, nor whether it is there.
    private var behindStore: TimeInterval = 0

    /// How long something that happened waits for the messages to come from the server.
    static let patience: TimeInterval = 30
    /// How long a message stays behind the window of the store.
    static let storePatience: TimeInterval = 30
    /// Away for longer than this, coming back is opening the app again.
    static let session: TimeInterval = 30 * 60

    init(store: InAppStore, environment: Environment) { (self.store, self.environment) = (store, environment) }

    // MARK: What happens

    func appIsActive() {
        guard !isActive else { return }
        isActive = true
        let away = leftAt.map { environment.now() - $0 }
        if away.map({ $0 >= Self.session }) ?? true {
            // What waited since the last time is of the last time.
            pending = []
            happened = [Happened(event: nil, at: environment.now())]
        }
        step()
    }

    func appIsAway() {
        guard isActive else { return }
        isActive = false
        leftAt = environment.now()
    }

    func trigger(_ event: String) {
        guard PushLimits.isId(event) else {
            environment.log("event ignored: its name must be 1 to 64 characters of A-Z a-z 0-9 _ -")
            return
        }
        happened = Array((happened + [Happened(event: event, at: environment.now())]).suffix(20))
        step()
    }

    /// The server gave other messages.
    func changed() { step() }

    /// What waits and what is on the screen were for who left. That it goes is nobody's doing: it is not counted.
    func anotherPerson() {
        pending = []
        current = nil
        turn += 1
        stage?.dismiss()
        step()
    }

    func pause() { isPaused = true }

    func resume() {
        isPaused = false
        step()
    }

    func dismiss() { stage?.dismiss() }

    func onButton(_ handler: @escaping @MainActor (PushInAppButtonEvent) -> Void) -> PushObservation {
        nextHandler += 1
        let id = nextHandler
        buttonHandlers[id] = handler
        return PushObservation { [weak self] in Task { @MainActor in self?.buttonHandlers[id] = nil } }
    }

    // MARK: Choosing

    private func mayShow(_ campaign: InAppCampaign) -> Bool {
        // A question that the system will not show again helps nobody.
        store.isDue(campaign) && !(campaign.asksForPermission && !environment.canAsk())
    }

    private func step() {
        let now = environment.now()
        let campaigns = store.campaigns
        // One that is gone, or is for somebody else now, does not show any more.
        // The rest, as the server says them now.
        pending = pending.compactMap { waiting in
            campaigns.first { $0.key == waiting.campaign.key && mayShow($0) }.map { Pending(campaign: $0, due: waiting.due) }
        }
        for campaign in campaigns where campaign.test != nil && isFree(campaign) && mayShow(campaign) {
            pending.append(Pending(campaign: campaign, due: now))
        }
        happened.removeAll { one in
            guard now - one.at < Self.patience else { return true }
            // In the order of the server, which is that of what matters most.
            let best = campaigns.filter { $0.test == nil && $0.event == one.event && isFree($0) && mayShow($0) }
                .enumerated().max { ($0.element.priority, -$0.offset) < ($1.element.priority, -$1.offset) }?.element
            guard let best else { return false }
            pending.append(Pending(campaign: best, due: one.at + best.after))
            return true
        }

        stopWaiting?()
        stopWaiting = nil
        guard isActive, !isPaused, current == nil, stage != nil else { return }
        guard now >= behindStore else {
            if !pending.isEmpty { stopWaiting = environment.wait(behindStore - now) { [weak self] in self?.step() } }
            return
        }
        let ready = pending.filter { $0.due <= now }
        let next = ready.first { $0.campaign.test != nil } ?? ready.max { $0.campaign.priority < $1.campaign.priority }
        if let next {
            pending.removeAll { $0.campaign.key == next.campaign.key }
            prepare(next)
        } else if let first = pending.map(\.due).min() {
            stopWaiting = environment.wait(first - now) { [weak self] in self?.step() }
        }
    }

    private func isFree(_ campaign: InAppCampaign) -> Bool {
        current?.key != campaign.key && !pending.contains { $0.campaign.key == campaign.key }
    }

    // MARK: Showing

    private func prepare(_ next: Pending) {
        let campaign = next.campaign
        if let shouldShow, !shouldShow(campaign.message) {
            environment.log("a message inside the app was held back by the app")
            // One that is being tried would come up again at once.
            if campaign.test != nil { store.shown(campaign) }
            step()
            return
        }
        if campaign.isReview {
            askForReview(next)
            return
        }
        current = campaign
        turn += 1
        let mine = turn
        guard let address = campaign.image else {
            present(next, image: nil)
            return
        }
        Task { [weak self] in
            guard let fetch = self?.environment.fetch else { return }
            let image = await fetch(address)
            guard let self, self.turn == mine else { return }
            self.present(next, image: image)
        }
    }

    private func askForReview(_ next: Pending) {
        let campaign = next.campaign
        guard let stage, stage.askForReview() else {
            // Nowhere to ask in yet. It waits, as a message that has nowhere to be drawn.
            pending.append(next)
            stopWaiting?()
            stopWaiting = environment.wait(1) { [weak self] in self?.step() }
            return
        }
        behindStore = environment.now() + Self.storePatience
        store.shown(campaign)
        tell(campaign, .shown)
        step()
    }

    private func present(_ next: Pending, image: InAppPicture?) {
        let campaign = next.campaign
        // Things may have changed while its picture came.
        let isStill = store.campaigns.contains { $0.key == campaign.key } && mayShow(campaign)
        guard isStill, isActive, !isPaused,
              stage?.show(campaign, image: image, ended: { [weak self, turn] in self?.ended(campaign, $0, turn) }) == true else {
            current = nil
            // It waits for the app to come back, or to be let.
            if isStill { pending.append(next) }
            if isStill, isActive, !isPaused {
                // Nowhere to draw it yet, as while the first screen is made.
                stopWaiting?()
                stopWaiting = environment.wait(1) { [weak self] in self?.step() }
            } else if !isStill {
                step()
            }
            return
        }
        store.shown(campaign)
        tell(campaign, .shown)
    }

    private func tell(_ campaign: InAppCampaign, _ event: InAppReport.Event, button: String? = nil) {
        if let report = store.report(campaign, event, button: button) { environment.report(report) }
    }

    private func ended(_ campaign: InAppCampaign, _ button: PushInAppButton?, _ mine: Int) {
        // The stage is free again, whoever took it away.
        guard current != nil, turn == mine else { return step() }
        current = nil
        guard let button else {
            tell(campaign, .closed)
            step()
            return
        }
        tell(campaign, .pressed, button: button.id)
        let event = PushInAppButtonEvent(message: campaign.message, button: button)
        buttonHandlers.sorted { $0.key < $1.key }.forEach { $0.value(event) }
        if !event.isPrevented {
            switch button.action {
            case .close:
                // Ours is gone from the screen by now, so the window of Apple is not lost under it.
                if button.asksForReview, stage?.askForReview() == true {
                    behindStore = environment.now() + Self.storePatience
                    store.askedForReview()
                }
            case .link: button.url.map(environment.open)
            case .permission: environment.ask()
            }
        }
        step()
    }
}
