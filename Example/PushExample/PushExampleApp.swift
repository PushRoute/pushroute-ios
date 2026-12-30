import Observation
import Pushroute
import SwiftUI

/// Replace these with the values of your own app on the platform.
enum Config {
    static let appId = "demo"
    static let appKey = "pk_replace_me"
    static let baseURL = URL(string: "https://api.push.example.com")!
}

@main
struct PushExampleApp: App {
    // Hands the token and the notifications to the SDK.
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var delegate

    init() {
        Push.setLogLevel(.debug)
        Push.initialize(appId: Config.appId, appKey: Config.appKey, baseURL: Config.baseURL, opensLinks: true)
        // The SDK asks when it needs a proof it does not hold.
        Push.setLoginProofProvider { userId in await Backend.loginProof(for: userId) }
        Push.Notifications.onClick { event in
            Task { @MainActor in Inbox.shared.add(event) }
        }
        Task { @MainActor in
            // Without this the SDK does what the button says all the same.
            Push.InApp.onButton { event in Inbox.shared.lines.append("In-app button: \(event.button.id)") }
        }
        Push.Notifications.onForeground { event in
            // Shown by default. A chat app would hide the one of the open conversation.
            if event.data["quiet"] == "1" { event.suppress() }
        }
    }

    var body: some Scene {
        WindowGroup {
            // A link with the app's own scheme, `pushexample://...`, comes here: from a
            // notification, since `opensLinks` is on, as from anywhere else.
            ContentView().onOpenURL { Inbox.shared.lines.append("Link: \($0.absoluteString)") }
        }
    }
}

/// What came from the notifications, to be seen on the screen.
@MainActor @Observable
final class Inbox {
    static let shared = Inbox()
    var lines: [String] = []

    func add(_ event: PushClickEvent) {
        if let text = event.replyText {
            // The SDK gives the text to the app and to nobody else. A real app would send it to its backend
            // here, inside `beginBackgroundTask`: the app may be running in the background.
            lines.append("Reply: \(text)")
        } else if let button = event.button {
            lines.append("Button: \(button.id)")
        } else {
            lines.append("Opened: \(event.messageId)")
        }
    }
}
