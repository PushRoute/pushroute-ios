import Foundation

/// A message shown inside the app, as the server describes it. The description is data: the SDK
/// draws it, and nothing of it runs.
///
/// What this version does not know how to draw is not one: a form or an action of a later server
/// makes the whole message be left out, and never the others.
struct InAppCampaign: Codable, Equatable, Sendable {
    enum Position: String, Codable, Sendable { case top, bottom }

    struct Palette: Codable, Equatable, Sendable {
        let background, text, button, buttonText: InAppColor
    }

    let id: String
    /// Says to the server that it gave the message to this device. It goes with what is counted.
    let ticket: String
    let form: PushInAppMessage.Form
    let position: Position
    let title: String
    let body: String
    let image: URL?
    /// Nil: the picture only decorates.
    let imageAlt: String?
    let buttons: [PushInAppButton]
    let light, dark: Palette
    /// What has to happen. Nil: that the app opens.
    let event: String?
    let after: Double
    let priority: Int
    let startsAt, endsAt: Double?
    let times: Int
    let hoursApart: Double
    /// Somebody tries it on this phone since then: it shows at once, once, and counts nothing.
    let test: Double?
    /// The window of the store, and nothing of ours. Nil in what an earlier version kept.
    private let review: Bool?
    var isReview: Bool { review == true }

    /// Under which it is remembered here.
    var key: String { test.map { "\(id)@\(Int($0))" } ?? id }

    var message: PushInAppMessage {
        PushInAppMessage(id: id, form: form, title: title, body: body, buttons: buttons, event: event, isTest: test != nil, asksForReview: isReview)
    }

    var asksForPermission: Bool { buttons.contains { $0.action == .permission } }

    init?(_ value: Any) {
        guard let fields = value as? [String: Any],
              let id = fields["id"] as? String, PushLimits.isId(id),
              let ticket = fields["ticket"] as? String, PushLimits.isId(ticket),
              let said = fields["form"] as? String,
              let form = said == "review" ? .card : PushInAppMessage.Form(rawValue: said),
              let title = fields["title"] as? String, !title.isEmpty || said == "review", title.utf8.count <= Self.maxText,
              let body = fields["body"] as? String, body.utf8.count <= Self.maxText,
              let light = Self.palette(fields["light"]), let dark = Self.palette(fields["dark"]) else { return nil }
        (self.id, self.ticket, self.form, self.title, self.body, self.light, self.dark) = (id, ticket, form, title, body, light, dark)
        review = said == "review" ? true : nil
        if let said = fields["position"] {
            guard let known = (said as? String).flatMap(Position.init(rawValue:)) else { return nil }
            position = known
        } else {
            position = .top
        }
        var seen = Set<String>(), buttons: [PushInAppButton] = []
        for entry in fields["buttons"] as? [Any] ?? [] {
            guard let button = entry as? [String: Any], let id = button["id"] as? String, PushLimits.isId(id), seen.insert(id).inserted,
                  let text = button["text"] as? String, !text.isEmpty, text.utf8.count <= Self.maxText,
                  let said = button["action"] as? String,
                  let action = said == "review" ? .close : PushInAppButton.Action(rawValue: said) else { return nil }
            let url = PushMessage.link(button["url"])
            if action == .link, url == nil { return nil }
            buttons.append(PushInAppButton(id: id, text: text, action: action, url: action == .link ? url : nil, review: said == "review" ? true : nil))
        }
        guard buttons.count <= 2 else { return nil }
        self.buttons = buttons
        // Without its picture it still says what it says.
        image = PushMessage.link(fields["image"])
        imageAlt = fields["imageAlt"] as? String
        if let said = fields["event"] {
            guard let name = said as? String, PushLimits.isId(name) else { return nil }
            event = name
        } else {
            event = nil
        }
        func number(_ key: String) -> Double? { (fields[key] as? NSNumber)?.doubleValue }
        after = min(max(number("after") ?? 0, 0), 3_600)
        priority = Int(min(max(number("priority") ?? 5, 0), 100))
        (startsAt, endsAt) = (number("startsAt"), number("endsAt"))
        times = Int(min(max(number("times") ?? 1, 1), 1_000))
        hoursApart = min(max(number("hoursApart") ?? 0, 0), 24 * 365)
        test = number("test").flatMap { (0...1e11).contains($0) ? $0 : nil }
    }

    /// Far more than the server takes.
    private static let maxText = 16 * 1024

    private static func palette(_ value: Any?) -> Palette? {
        guard let fields = value as? [String: Any] else { return nil }
        func color(_ key: String) -> InAppColor? { (fields[key] as? String).flatMap(InAppColor.init) }
        guard let background = color("background"), let text = color("text"), let button = color("button"),
              let buttonText = color("buttonText") else { return nil }
        return Palette(background: background, text: text, button: button, buttonText: buttonText)
    }
}

/// A colour written `#RRGGBB`.
struct InAppColor: Codable, Equatable, Sendable {
    let value: UInt32

    init?(_ text: String) {
        let digits = text.dropFirst()
        guard text.utf8.count == 7, text.hasPrefix("#"), digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let value = UInt32(digits, radix: 16) else { return nil }
        self.value = value
    }

    var red: Double { Double(value >> 16 & 0xff) / 255 }
    var green: Double { Double(value >> 8 & 0xff) / 255 }
    var blue: Double { Double(value & 0xff) / 255 }
}

/// What the server answers to `GET in-app`.
struct InAppAnswer {
    var campaigns: [InAppCampaign] = []
    /// Nil: the app has none, and it is not asked again until it says otherwise.
    var refreshAfter: Double?

    init() {}

    /// Nil when the answer is of something in between.
    init?(_ data: Data) {
        guard data.count <= 1 << 20, let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = fields["campaigns"] as? [Any] else { return nil }
        campaigns = list.prefix(50).compactMap(InAppCampaign.init)
        refreshAfter = (fields["refreshAfter"] as? NSNumber).map { min(max($0.doubleValue, 60), 86_400) }
    }
}

/// What the server is told that happened with a message.
struct InAppReport: Codable, Equatable, Sendable {
    enum Event: String, Codable, Sendable { case shown, closed, pressed }

    let campaign: String
    let ticket: String
    let event: Event
    var button: String?
}

/// What is kept of the messages inside the app between launches.
struct InAppKept: Codable, Equatable, Sendable {
    /// What was shown here of one.
    struct Past: Codable, Equatable, Sendable {
        var times = 0
        var last: Double = 0
        /// What the server was told already: it counts each thing once.
        var said: Set<String> = []
    }

    var appId: String?
    /// Whose the messages are: their texts may name them.
    var person: String?
    var campaigns: [InAppCampaign] = []
    var fetchedAt: Double = 0
    var refreshAfter: Double?
    var past: [String: Past] = [:]
}

/// The messages that the server gave this device, and what was shown of them. It decides nothing
/// of when: that is `InAppCenter`.
final class InAppStore: @unchecked Sendable {
    private let storage: any PushStorage
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var kept: InAppKept
    /// Asked for whatever the last answer said.
    private var isWanted = false
    /// Something changed that the server may judge by, as a tag.
    private var isStale = false
    /// Grows when what an answer on its way says is no longer of who uses the app.
    private var generation = 0
    private var listener: (@Sendable () -> Void)?
    private var personListener: (@Sendable () -> Void)?
    /// What was kept could not be read, in a phone still locked: until it is, nothing is written over it.
    private var isUnread: Bool

    init(storage: any PushStorage, isReadable: Bool = true, now: @escaping @Sendable () -> Date) {
        (self.storage, self.now, isUnread) = (storage, now, !isReadable)
        kept = storage.load().flatMap { try? JSONDecoder().decode(InAppKept.self, from: $0) } ?? InAppKept()
    }

    private func update<T>(_ body: () -> T) -> T {
        lock.lock()
        let before = kept
        let result = body()
        if kept != before, !isUnread { storage.save(try? JSONEncoder().encode(kept)) }
        let tells = kept.campaigns != before.campaigns ? listener : nil
        lock.unlock()
        tells?()
        return result
    }

    /// Told, on any thread, when there are other messages.
    func onChange(_ listener: @escaping @Sendable () -> Void) { update { self.listener = listener } }

    // MARK: What the server says

    /// The answers about the device say whether the app has any.
    func heard(refreshAfter: Double?) {
        update {
            kept.refreshAfter = refreshAfter
            if refreshAfter == nil { kept.campaigns = [] }
        }
    }

    func want() { update { isWanted = true } }

    func judgedAgain() { update { isStale = true } }

    /// Which answer to wait for, or nil when it is not time to ask.
    func turnToAsk() -> Int? {
        update {
            guard !isWanted else { return generation }
            guard let refreshAfter = kept.refreshAfter else { return nil }
            let age = now().timeIntervalSince1970 - kept.fetchedAt
            let isFresh = (0..<refreshAfter).contains(age)
            return isFresh && !(isStale && age >= 60) ? nil : generation
        }
    }

    func take(_ answer: InAppAnswer, asked: Int) {
        update {
            guard asked == generation else { return }
            (isWanted, isStale) = (false, false)
            kept.campaigns = answer.campaigns
            kept.refreshAfter = answer.refreshAfter
            kept.fetchedAt = now().timeIntervalSince1970
        }
    }

    func onAnotherPerson(_ listener: @escaping @Sendable () -> Void) { update { personListener = listener } }

    /// Who uses the app now. If it is another, what was for the last one goes, and is asked again.
    func use(person: String?) {
        let tells = update { () -> (@Sendable () -> Void)? in
            guard kept.person != person else { return nil }
            kept.person = person
            generation += 1
            if kept.refreshAfter != nil { isWanted = true }
            kept.campaigns = []
            return personListener
        }
        tells?()
    }

    /// - Parameter appId: what is kept is of this one.
    func use(appId: String, person: String?) {
        let tells = update { () -> (@Sendable () -> Void)? in
            guard kept.appId != appId else { return nil }
            let isAnother = kept.appId != nil
            generation += 1
            kept = InAppKept(appId: appId, person: person)
            // What is on the screen is of the app before.
            return isAnother ? personListener : nil
        }
        tells?()
        // The app may have been closed between one thing and the other.
        use(person: person)
    }

    /// The phone was unlocked: what was kept is read, with what happened meanwhile.
    func readLeft(person: String?) {
        update {
            guard isUnread else { return }
            isUnread = false
            let early = kept
            if let old = storage.load().flatMap({ try? JSONDecoder().decode(InAppKept.self, from: $0) }),
               old.appId == nil || early.appId == nil || old.appId == early.appId {
                kept = old
                kept.appId = early.appId ?? old.appId
                kept.past.merge(early.past) { $1 }
            }
            generation += 1
            storage.save(try? JSONEncoder().encode(kept))
        }
        use(person: person)
    }

    func forget() {
        update {
            // Read or not, it goes.
            if isUnread {
                isUnread = false
                storage.save(nil)
            }
            generation += 1
            (isWanted, isStale) = (false, false)
            kept = InAppKept(appId: kept.appId, person: kept.person)
        }
    }

    // MARK: What may show

    var campaigns: [InAppCampaign] { update { kept.campaigns } }

    /// Whether this phone may show it now, by its dates and by what it showed before.
    func isDue(_ campaign: InAppCampaign) -> Bool {
        update {
            let now = now().timeIntervalSince1970
            let past = kept.past[campaign.key] ?? .init()
            if campaign.test != nil { return past.times == 0 }
            if let start = campaign.startsAt, now < start { return false }
            if let end = campaign.endsAt, now >= end { return false }
            // Whichever message it was that asked.
            if campaign.isReview, let asked = kept.past[Self.review], (0..<campaign.hoursApart * 3_600).contains(now - asked.last) { return false }
            // A clock that was set back does not hide it for ever.
            let since = now - past.last
            return past.times < campaign.times && (past.times == 0 || since < 0 || since >= campaign.hoursApart * 3_600)
        }
    }

    func shown(_ campaign: InAppCampaign) {
        update {
            let now = now().timeIntervalSince1970
            // As long as the server remembers a device.
            kept.past = kept.past.filter { now - $0.value.last < 400 * 86_400 }
            var past = kept.past[campaign.key] ?? .init()
            past.times += 1
            past.last = now
            kept.past[campaign.key] = past
        }
        if campaign.isReview, campaign.test == nil { askedForReview() }
    }

    /// When any message asked for a review. No id has a `#`.
    private static let review = "#review"

    func askedForReview() {
        update { kept.past[Self.review, default: .init()].last = now().timeIntervalSince1970 }
    }

    /// What to tell the server of it, or nil when it knows already.
    func report(_ campaign: InAppCampaign, _ event: InAppReport.Event, button: String? = nil) -> InAppReport? {
        update {
            guard campaign.test == nil else { return nil }
            let what = button.map { "\(event.rawValue).\($0)" } ?? event.rawValue
            let isNew = kept.past[campaign.key, default: .init()].said.insert(what).inserted
            // The server counts a review once too, and has to know when the last one was.
            guard isNew || campaign.isReview || button.map({ id in campaign.buttons.contains { $0.id == id && $0.asksForReview } }) == true else { return nil }
            return InAppReport(campaign: campaign.id, ticket: campaign.ticket, event: event, button: button)
        }
    }
}
