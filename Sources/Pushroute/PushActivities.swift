import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

extension Push {
    /// Live Activities that the app's backend starts, updates and ends by an id of its own: an
    /// order on its way, a trip, a game. The app keeps its `ActivityAttributes` and its widget.
    @available(iOS 16.2, *)
    public enum Activities {
        /// Follows the activities of a type: those that the backend starts, from iOS 17.2, and those
        /// that the app starts with a push type. Call it for each type at every launch, right after
        /// `Push.initialize`: the system also launches the app in the background when it starts one.
        ///
        /// Calling it again for the same type does nothing.
        /// - Parameter id: the id by which the backend knows the activity, from its attributes. Nil: the
        ///   activity is the app's own business, and the platform hears nothing of it.
        public static func follow<Attributes: ActivityAttributes & Sendable>(
            _ type: Attributes.Type, id: @escaping @Sendable (Attributes) -> String?
        ) where Attributes.ContentState: Sendable {
            let name = String(describing: type)
            Task {
                guard await desk.begins(name) else { return }
                Follower<Attributes>(type: name, id: id).start()
            }
        }

        /// How to ask the system for an activity that the app starts itself, so that the backend can
        /// update it: `Activity.request(attributes:content:pushType:)`. Ask it always: it is also how the SDK knows that
        /// the activity is of the app, and not one that was started for somebody who has just logged out.
        ///
        /// It asks the server, for a few seconds at most, whether the activity has a channel. Without
        /// an answer it is `.token`, which works for any.
        public static func pushType(for id: String) async -> PushType {
            struct Shared: Decodable { let channel: String? }
            // Before iOS 18 there are no channels to ask for, and it is of the app all the same.
            await desk.isOwn(id)
            guard #available(iOS 18.0, *), let answer = await desk.ask(id),
                  let channel = (try? JSONDecoder().decode(Shared.self, from: answer))?.channel else { return .token }
            return .channel(channel)
        }

        /// The person allows Live Activities in this app. The system asks by itself the first time.
        public static var areAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    }

    /// Live Activities, by the name the other SDKs give them. It is the same type as `Push.Activities`, its first name,
    /// which keeps working.
    @available(iOS 16.2, *)
    public typealias LiveActivities = Activities
}

/// Listens to what the system says of the activities of one type.
@available(iOS 16.2, *)
private struct Follower<Attributes: ActivityAttributes & Sendable>: Sendable where Attributes.ContentState: Sendable {
    let type: String
    let id: @Sendable (Attributes) -> String?

    /// ActivityKit does not say that an activity may cross threads, although its calls are of no thread.
    struct Held: @unchecked Sendable {
        let activity: Activity<Attributes>
    }

    func start() {
        if #available(iOS 17.2, *) {
            Task {
                let channels: Bool
                if #available(iOS 18.0, *) { channels = true } else { channels = false }
                for await token in Activity<Attributes>.pushToStartTokenUpdates {
                    await Push.desk.allowsStarts(of: type, token: token.hexadecimal, channels: channels)
                }
            }
        }
        Task {
            var known: Set<String> = []
            // Those there already, which the updates may not tell of.
            let present = Activity<Attributes>.activities
            await Push.desk.isShowing(present.compactMap { id($0.attributes) }, of: type)
            for activity in present where known.insert(activity.id).inserted { follow(Held(activity: activity)) }
            for await activity in Activity<Attributes>.activityUpdates where known.insert(activity.id).inserted {
                follow(Held(activity: activity))
            }
        }
    }

    private func follow(_ held: Held) {
        guard let name = id(held.activity.attributes) else { return }
        guard PushLimits.isId(name) else {
            Push.core.environment.logger.log(.warning, "a Live Activity is not followed: its id must be 1 to 64 characters of A-Z a-z 0-9 _ -")
            return
        }
        Task {
            await Push.desk.appears(name) { await held.activity.end(nil, dismissalPolicy: .immediate) }
            // One that is updated through a channel has no token: there is nothing to say of it.
            for await token in held.activity.pushTokenUpdates {
                let text = token.hexadecimal
                // The system launches the app in the background for this, and soon suspends it.
                await withCheckedContinuation { done in
                    Push.core.environment.system.stayAwake {
                        await Push.desk.shows(name, of: type, token: text) { await Self.apply($0, to: held) }
                        done.resume()
                    }
                }
            }
        }
        Task {
            for await state in held.activity.activityStateUpdates where state == .ended || state == .dismissed {
                await Push.desk.ended(name)
                return
            }
        }
    }

    /// Takes the activity to where the server says it is: what was sent before the server had the
    /// token of this activity did not come here.
    private static func apply(_ answer: Data, to held: Held) async {
        guard let now = try? JSONDecoder().decode(ActivityNow<Attributes.ContentState>.self, from: answer) else {
            Push.core.environment.logger.log(.warning, "the state of a Live Activity does not fit its ContentState")
            return
        }
        let content = ActivityContent(
            state: now.state, staleDate: now.staleAt.map(Date.init(timeIntervalSince1970:)), relevanceScore: now.relevanceScore ?? 0)
        let moment = Date(timeIntervalSince1970: now.timestamp)
        if now.ended {
            let policy: ActivityUIDismissalPolicy
            switch now.dismissAt.map(Date.init(timeIntervalSince1970:)) {
            case nil: policy = .default
            case let date? where date <= Date(): policy = .immediate
            case let date?: policy = .after(date)
            }
            if #available(iOS 17.2, *) {
                await held.activity.end(content, dismissalPolicy: policy, timestamp: moment)
            } else {
                await held.activity.end(content, dismissalPolicy: policy)
            }
        } else if held.activity.content.state != now.state {
            // With its moment, so the system leaves it out if a newer push came first.
            if #available(iOS 17.2, *) {
                await held.activity.update(content, alertConfiguration: nil, timestamp: moment)
            } else {
                await held.activity.update(content)
            }
        }
    }
}
#endif

extension Data {
    /// As a token goes to the server.
    var hexadecimal: String { map { String(format: "%02x", $0) }.joined() }
}

/// How an activity is, as the server answers it. The state is read as the system reads that of a
/// push: with a plain decoder.
struct ActivityNow<State: Decodable>: Decodable {
    let state: State
    let timestamp: Double
    let ended: Bool
    var staleAt: Double?
    var relevanceScore: Double?
    var dismissAt: Double?
}
