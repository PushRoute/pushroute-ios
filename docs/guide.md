# Pushroute for iOS: the guide

Every call, what it does and its limits. To start, the [README](../README.md) is enough. The
[guide of the Android SDK](https://github.com/PushRoute/pushroute-android/blob/main/docs/guide.md) has the same sections.

## Five minutes

You need the app's id and public key from the platform, the address of the platform's API for the SDK, and the key of
Apple (`.p8`) loaded in the platform.

**1. Add the package** `https://github.com/PushRoute/pushroute-ios.git` in Xcode (File > Add Package Dependencies), with the
library `Pushroute` in the app target.

**2. Add the capabilities** to the app target (Signing & Capabilities): Push Notifications, and Keychain Sharing with one
group of your choice, first in the list.

**3. Initialize at launch**, and ask for the permission when the person wants notifications:

```swift
import Pushroute
import SwiftUI

@main
struct MyApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var delegate

    init() {
        Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.pushroute.dev")!)
    }

    var body: some Scene {
        WindowGroup {
            Button("Turn on notifications") { Task { await Push.Notifications.requestPermission() } }
        }
    }
}
```

**4. Add the notification service extension**: File > New > Target > Notification Service Extension. Add the library and
the same Keychain Sharing group to it, and replace the generated class with:

```swift
import Pushroute

final class NotificationService: PushNotificationServiceExtension {}
```

**5. Run it, tap the button, and send a message** from the console of the platform to the device that `Push.deviceId`
names. A simulator on a Mac with Apple silicon gets a token too. Nothing came? See
[My notification does not arrive](#my-notification-does-not-arrive).

## Install

Swift Package Manager. In Xcode: File > Add Package Dependencies, with the address of the SDK's repository,
and add the library `Pushroute` to the app target and to the notification service extension target. Or in
a `Package.swift`:

```swift
dependencies: [.package(url: "https://github.com/PushRoute/pushroute-ios.git", from: "0.6.0")],
targets: [.target(name: "App", dependencies: [.product(name: "Pushroute", package: "pushroute-ios")])]
```

Or with CocoaPods, as React Native and Flutter apps take their iOS dependencies. Until the pod is published, from the
repository:

```ruby
pod 'Pushroute', :git => 'https://github.com/PushRoute/pushroute-ios.git', :branch => 'main'
```

[Example/PushExample.xcodeproj](../Example) is an app with its extension, ready to run.

### An app with its own delegate

`PushAppDelegate` hands the SDK the token and the notifications. If the app has its own delegate, either make
it a subclass of `PushAppDelegate` and call `super` in the methods you override, or forward by hand:

```swift
func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    UNUserNotificationCenter.current().delegate = self   // before the launch ends
    Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.pushroute.dev")!)
    return true
}

func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Push.Notifications.didRegisterForRemoteNotifications(deviceToken: deviceToken)
}

func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    Push.Notifications.didFailToRegisterForRemoteNotifications(error: error)
}

func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                 fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
    // False: the notification is not of this platform, and answering is yours.
    if !Push.Notifications.didReceiveRemoteNotification(userInfo, fetchCompletionHandler: completionHandler) {
        completionHandler(.noData)
    }
}

func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    // False: the notification is not of this platform, and answering is yours.
    if !Push.Notifications.willPresent(notification, withCompletionHandler: completionHandler) {
        completionHandler([.banner, .list, .sound])
    }
}

func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler completionHandler: @escaping () -> Void) {
    if !Push.Notifications.didReceive(response, withCompletionHandler: completionHandler) {
        completionHandler()
    }
}
```

Use these completion-handler forms of the two notification center methods, not their `async` forms.

### The service extension

Add the library `Pushroute` to the extension target, and give it the Keychain Sharing capability with the
same group as the app, first in the list. The extension confirms the arrival of a notification when the
platform asks this device to, attaches the video, the sound or the image, and registers the buttons so the
system shows them. Without the extension a notification shows only its text. It
finds the device's credentials and the platform's address in the keychain item the app wrote, which is why
both targets share a group; it needs no configuration of its own. Open the app once after installing, or the
extension has nothing to read.

If the shared group cannot be first in the entitlements, name it, with the team prefix, in both places:
`Push.initialize(..., keychainAccessGroup: "ABCDE12345.com.example.shared")` and, in the extension,
`override var keychainAccessGroup: String? { "ABCDE12345.com.example.shared" }`.

Without the extension a notification shows only its text.

### Capabilities

| Capability | App | Extension | For |
|---|---|---|---|
| Push Notifications | yes | no | Everything |
| Keychain Sharing, the same group first | yes | yes | Confirming arrivals |
| Background Modes > Remote notifications | for silent messages | no | Silent messages |
| Associated Domains | for universal links | no | Links of your own site, from outside the app |
| A URL type (Info > URL Types) | for links of your own scheme | no | `myapp://...` |

Pictures, videos, sounds, buttons and replies need no capability, only the extension.

## The calls

### Setting up

```swift
Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.pushroute.dev")!)
let id = Push.deviceId          // for support; nil after eraseData()
```

Call it at launch. Again with the same values it does nothing. The SDK registers the device at the first launch, again
when something about it changes (token, permission, language, time zone, app version), and otherwise once a day, the first
time that somebody has the app in front of them: a day of normal use is one registration, however many times the app is opened and
whatever the system launches it for. The first launch of all may take two or three, as the screen and the token arrive.
What your backend changes in a device shows in the app at that daily registration, or with the answer to the next change
the app makes.

**When the system is asked for the push token.** By default at every launch and every return to the app, whatever
the permission, which shows nothing to the person. Before the permission, a token could only serve silent messages,
and the platform sends nothing, silent messages included, to a device that does not allow notifications. What the
default gives is a token already registered when the person says yes. To ask for it only while notifications are
allowed (provisional delivery counts) and the switch of `optOut()` is on:

```swift
Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: url, tokenRequest: .onceAllowed)
```

The state, at any moment and as it changes:

```swift
// iOS 17: an @Observable object for SwiftUI.
struct Settings: View {
    private var push = Push.observable
    var body: some View { Text(push.permission.rawValue) }
}

// iOS 15 and later: a closure, called on the main thread after every change.
let observation = Push.addObserver { state in print(state.groups, state.hasPendingChanges) }
observation.cancel()

let now: PushState = Push.state
```

Everything that takes a handler returns a `PushObservation`; `cancel()` removes the handler, and dropping the
object does not.

### Knowing that the platform has everything

```swift
if await Push.synced(timeout: 30), Push.state.isTokenRegistered {
    // The platform has the tags, groups, login, language, time zone, permission and token of this device.
}
```

`Push.synced()` answers true once everything asked so far is confirmed, the token included if the system has given
one. It does not wait for the system to give a token, so look at `isTokenRegistered` too. It answers false after the
timeout, and at once when it cannot be: a login needs a proof, the data was erased, the server refuses the app, or a
change it refused in this launch was neither made again nor undone. What only waits for a connection is still sent later.

### What the server refuses

```swift
Push.onChangeRefused { refusal in
    print(refusal.change, refusal.status, refusal.code ?? "")   // joinGroup("offers") 400 invalid
}
```

The SDK checks most limits before sending, and ignores what is over them with a warning in the log. A change that the server refuses is dropped, so it
disappears from `Push.state`, with a warning in the log. Making the same change again gets the same answer. Two
refusals keep what they were about:

- `.login`, with the code `bad_proof`: the login waits for another proof (`.needsProof`).
- `.registration`: the app's id, its key or the address is most likely wrong (`unknown_app`, `bad_app_key`).
  Nothing more is sent until the next launch, and the changes wait.

Waiting for a connection, for a firewall or for a server in trouble is not a refusal: see
[Waiting and trying again](#waiting-and-trying-again).

### The permission and the person's switch

```swift
let granted = await Push.Notifications.requestPermission()               // shows the system's question once
await Push.Notifications.requestPermission(provisional: true)            // quiet delivery, no question
if !granted { await Push.Notifications.openSettings() }                  // after a no, only the settings change it
switch Push.Notifications.permission { case .notAsked, .granted, .denied, .provisional: break }

Push.optOut()   // stops every notification; tags, groups and login stay
Push.optIn()
```

Notifications arrive when the switch is on and the system allows them (`Push.state.isSubscribed`).

iOS shows its question once. After a no, `requestPermission()` answers false without showing anything, and the
settings are the only way left: `openSettings()` opens the app's notification settings (from iOS 16; before, the app's
settings), and answers false when they could not be opened. Call it when the person asks for it, as from a button.

### Login

```swift
Push.login(userId: "user-1", proof: proofFromYourBackend)
Push.logout()
Push.setLoginProofProvider { userId in await myBackend.pushProof(for: userId) }
let status = Push.User.loginStatus   // .loggedOut, .pending, .loggedIn, .needsProof
```

The proof comes from your backend: see [The login proof](#the-login-proof-in-your-backend). Calling `Push.login` for the
user who is already logged in costs nothing, so it can be called at every launch.

- A device that logs in gets the tags and groups of the user's other device, under its own.
- When the server refuses the proof, the status is `.needsProof` until another comes. Whoever was logged in before is
  logged out of this device meanwhile: their notifications are not for who uses the app now.
- A device whose record was imported from another service keeps its tags and groups, and is logged in only by a proof.
- An app deleted and installed again is the same device, with its tags and groups, and starts with nobody logged in: the
  person signed in to the app that was deleted. An update of the app keeps whoever was logged in.

### Tags

A tag is a typed attribute of the device: text, a number, a boolean or a list of texts. A date is a number of
seconds since 1970.

```swift
Push.User.addTag("plan", "pro")
Push.User.addTag("level", 3)
Push.User.addTag("score", 4.5)
Push.User.addTag("beta", true)
Push.User.addTag("topics", ["a", "b"])
Push.User.addTag("renewsAt", Date())
Push.User.addTags(["plan": "pro", "level": 3, "beta": true, "topics": ["a", "b"]])
Push.User.removeTags(["plan"])
let tags: [String: PushTagValue] = Push.User.tags
```

Limits, as the server's, counted in Unicode scalars: 100 tags, keys up to 64 characters, texts up to 256, lists up to 50 texts. A tag
outside them is ignored with a warning in the log. The server also refuses a change that takes all the tags of the
device over 16 KB; that one comes back through `Push.onChangeRefused`.

### Groups

A group is a membership the device joins or leaves.

```swift
Push.User.joinGroup("offers")
Push.User.leaveGroup("offers")
let groups: Set<String> = Push.User.groups
```

A name has up to 64 characters, and is neither `.` nor `..`. A device is in at most 1,000 groups, whose names take
64 KB in all: the server refuses more.

Joining a group the device is already in sends nothing; "is in" is what `Push.User.groups` says. Leaving one that does
not show there **is** sent, because your backend may have added it since the last answer: once a day at most for each, so
an app may say it at every launch. Removing a tag does the same.

### Language and time zone

```swift
Push.User.setLanguage("es-MX")  // nil, or a blank one, goes back to the language of the system
```

The time zone of the phone, as `America/Sao_Paulo`, goes up by itself with the registration, and again when it changes:
it is what a message "at 9:30 where each person is" goes by. There is no call for it. A platform that does not take it
still registers the device, and is asked again a day later. A phone that only knows a difference (`GMT+3`) sends none,
and the platform uses the one of the app.

### Taps, buttons and replies

```swift
Push.Notifications.onClick { event in
    event.messageId   // the id of the message
    event.buttonId    // nil when the notification itself was tapped
    event.button      // the button: id, text, url, isReply, isDestructive...
    event.replyText   // what the person wrote, for a button that asks for a text
    event.url         // the message's address, or the pressed button's own
    event.data        // [String: String]
}
```

The handler runs on the main thread. A tap that comes before there is a handler waits for the first
one, as long as the process lives: the system may launch the app in the background for a reply and end it soon after. So set it at launch, in the same place as `Push.initialize`. The SDK reports the opening, with the id of the button, to the
server. Swiping a notification away, or opening the app from its icon, is not an opening.

What a button does depends on what the message says of it:

| Button | Looks | When pressed |
|---|---|---|
| with `url` | | The app comes to the front |
| without `url` | | The app stays where it is: it is told in the background, and launched there if needed |
| `"reply": true`, `placeholder` | Asks for a text | The same, with the text in `event.replyText` |
| `"destructive": true` | In red | Changes nothing else |
| `"icon": "star.fill"` | With that SF Symbol | Changes nothing else. A name the system does not know shows no icon |

`event.url` is nil for a button without one. The address of the message is still in `event.message.url`.

A reply goes to the app and to nobody else: the SDK does not send its text to the platform, write it on the device
or log it. The app sends it where it belongs, and since it may be running in the background, it asks for time:

```swift
Push.Notifications.onClick { event in
    guard let text = event.replyText else { return }
    Task { @MainActor in
        var time = UIBackgroundTaskIdentifier.invalid
        time = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(time) }
        await myBackend.answer(event.data["conversation"], text)
        UIApplication.shared.endBackgroundTask(time)
    }
}
```

The button that sends the text says "Send" in the language of the system (32 languages; English for the rest). To set
it, in the extension:

```swift
final class NotificationService: PushNotificationServiceExtension {
    override var replySendTitle: String { "Answer" }
}
```

**Categories of your own.** The extension adds a category for the buttons of each message, and never touches yours. It
keeps at most 40 of them: past that, those of notifications no longer on screen go. Call
`setNotificationCategories` once, at launch, as it replaces every category: notifications already on
screen may lose their buttons.

### Links

By default a tap only calls `onClick`, and the app decides what to do with `event.url`. To let the SDK open
it:

```swift
Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: url, opensLinks: true)
```

`onClick` is still called, before the link opens. What happens then depends on the link:

| Link | With `opensLinks` |
|---|---|
| Of a scheme your app declares (`myapp://orders/7`) | Opens inside the app: `onOpenURL` in SwiftUI, `scene(_:openURLContexts:)` or `application(_:open:options:)` in UIKit |
| `https`, a universal link of another app | That app opens |
| `https`, a universal link of **your own** app | The browser opens. iOS does not give an app its own universal links when the app itself opens them. Use a link of your own scheme, or leave `opensLinks` off and send `event.url` to your navigation |
| Any other `https` | The browser opens |
| Of a scheme no app declares | Nothing |
| `http`, `javascript`, `data`, `file`, `content`, `intent`, `blob`, `about`, or a text with spaces | It never reaches the app: `event.url` is nil. The platform refuses them too |

A link, like everything in a notification, comes from outside. Take it as a place to go to and not as an order:
do not buy, delete or log in because a link says so.

### Notifications with the app on the screen

```swift
Push.Notifications.onForeground { event in
    if event.data["conversation"] == openConversation { event.suppress() } else { event.display() }
}
```

A notification shows unless the handler calls `suppress()` before it returns. With no handler it shows.

### Clearing the notifications and the badge

```swift
await Push.Notifications.clearAll()          // the notifications of the platform still on the screen
await Push.Notifications.setBadge(0)         // the number on the app's icon; 0 takes it away
```

`clearAll()` takes away only what came through the platform: the app's own notifications, and those of other services,
stay. A message sets the number on the icon with its `badge`, and only the app takes it away: the SDK never changes it
by itself, also not when the app opens. `setBadge` answers false when the system did not take it. Android has no
number of its own: there `setBadge` does nothing and answers false, and the launcher counts the notifications on the
screen, which `clearAll()` takes away.

### Silent messages

A message with nothing to show is handed to the app, as `addSilentListener` on Android. It needs the Background Modes
capability, "Remote notifications":

```swift
Push.Notifications.onSilent { message in
    await refreshContent(message.data)   // true: there was new data
}
```

The handler runs in the background and has up to 25 seconds; then the system is told whether there was new data. One
handler at a time: another replaces it, and `nil` takes it away. With no handler the system is answered at once. The
arrival is confirmed to the platform in both cases. The system decides when, and whether, to deliver a silent message.

An app with its own delegate calls `Push.Notifications.didReceiveRemoteNotification(_:fetchCompletionHandler:)`, as
above. Up to 0.4.0 the message reached only the delegate, which still works: a subclass of `PushAppDelegate` that reads
`PushMessage(userInfo:)` and calls `super`.

### Live Activities

What an iPhone shows on its lock screen while something is under way: an order, a trip, a game. Your app keeps its
`ActivityAttributes` and its widget, and your backend starts each activity, updates it and ends it by an id of its own. The
only thing the SDK asks is that the attributes say that id:

```swift
struct OrderAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable { var step: String; var minutes: Int }
    var orderId: String     // the id your backend gives to the activity
}
```

At every launch, right after `Push.initialize`, for each type:

```swift
if #available(iOS 16.2, *) {
    Push.LiveActivities.follow(OrderAttributes.self) { $0.orderId }
}
```

With that, on iOS 17.2 and later your backend can start one with the app closed, and on iOS 16.2 and later update and end the
ones there are. The SDK tells the platform the tokens, their changes and that an activity is over, and takes the
activity to its last state when an update came before its token was known.

An app may also start one by itself. It asks how, so that your backend can update it:

```swift
let push = await Push.LiveActivities.pushType(for: "order-7")
let content = ActivityContent(state: OrderAttributes.ContentState(step: "paid", minutes: 30), staleDate: nil)
_ = try Activity.request(attributes: OrderAttributes(orderId: "order-7"), content: content, pushType: push)
```

- The app needs `NSSupportsLiveActivities` in its `Info.plist`, and the Push Notifications capability. The permission is not the one of
  notifications: `Push.LiveActivities.areAllowed`.
- The activity has to exist on the platform: your backend makes it with `start: false`, before or a moment after. Until then the SDK
  asks again, five times in a few minutes.
- The id is 1 to 64 of `A-Z a-z 0-9 _ -`. Give nil for an activity that is only of the app.
- An activity for users is only told to a device where one of them is logged in: call `Push.login` first.
- When somebody logs out, or another person logs in, the SDK takes off the screen at once the ones that were for them, and those the
  platform had not answered of yet. Those of a group, of everybody or of the device stay. One that was on its way goes as soon as the
  SDK hears of it.
- Ask `pushType(for:)` for every activity the app starts, so that the SDK does not take it for one of those.

### Outcomes

Something your app cares about, counted by the platform and credited to the notification that led to it:

```swift
Push.trackOutcome("signup")
Push.trackOutcome("purchase", value: 19.90, id: order.id)
```

**Declare the names first**, in the console of the platform: up to 100 for an app. One that is not declared is dropped there,
and nothing is told to the app.

- `name`: 1 to 64 of `A-Z a-z 0-9 _ -`, as declared in the console. `value`: a number that is added up, up to 1e9 either way. `id`: up
  to 64 characters; the same id from the same device counts once. Without one the SDK makes a random one, so a retry
  never counts twice.
- It is credited to the last message the person opened in the last 24 hours, buttons included, as it was
  at the moment of the call. With none, it counts for the app only.
- Offline it waits on the device, in order with every other change. Up to 500 openings and outcomes wait; past that the
  oldest are dropped.
- `Push.logout()` of a logged-in person ends the credit, and so does logging in as somebody else: what the next
  person does on a shared phone did not come from what the last one opened. Logging in after opening a notification
  keeps it. `Push.eraseData()` forgets it, and until the app asks for something again outcomes are not counted.
- An outcome the server refuses is dropped with a warning in the log. It does not reach `Push.onChangeRefused`.
- Do not put anything personal in `name` or `id`.

### Events

Something that happened in the app, with its details, for the journeys of the platform: an event may start one, or be what it
waits for.

```swift
Push.track("cart_updated")
Push.track("cart_updated", properties: ["items": 2, "gift": true, "plan": "pro"])
```

**Declare the names first**, in the console of the platform, in Events. One that is not declared is refused, and dropped here with
a warning in the log: `400 unknown_event`.

- `name`, and the name of each property: 1 to 64 of `A-Z a-z 0-9 _ -`. Up to 20 properties, each a text of up to 256
  characters, a number or a boolean, and 2 KB in all. An event outside the limits is ignored, with a warning in the log.
- Offline it waits on the device, in order with every other change, and says how long ago it happened. Up to 500 events
  wait, apart from the openings and outcomes; past that the oldest are dropped. Each has an id made by the SDK, so a retry
  never counts twice.
- A device may say some 500 events in a day (UTC). Past them the platform answers `429 slow_down`: that event is dropped,
  and nothing else waits for it.
- A platform without events, or with them turned off, takes none: they are dropped, and the rest goes on.
- It is for what people do, and not for each screen or each tap. To count something and credit it to the notification that led to
  it, use an [outcome](#outcomes).
- After `Push.eraseData()` events are not counted until the app asks for something again, as outcomes.
- Do not put anything personal in them.

### Messages inside the app

Banners, cards and full screens that are written in the console of the platform, for who is using the app, also without
permission for notifications. The SDK draws them with native views from a short description: no web view, and nothing in
it runs. The ones for "the app opens" show by themselves; for the rest say what happens:

```swift
Push.InApp.trigger("order_placed")   // the name stays on the phone
```

The app has the last word:

```swift
Push.InApp.pause()    // a video, a payment: what comes up meanwhile waits
Push.InApp.resume()
Push.InApp.shouldShow { message in message.form != .full }   // false holds it back, and it does not count as shown
Push.InApp.onButton { event in
    if event.button.url?.host == "offers" { event.preventDefault() }   // the SDK does not open the link: the app does
}
Push.InApp.dismiss()
Push.InApp.refresh()  // looks now: for a menu of the developers
```

`Push.InApp` is of the main actor. A link opens unless a handler prevents it, whatever `opensLinks` says.

For each thing that happens one message shows, the most important; the others wait for the next time. The SDK looks for them when it
talks to the server anyway, once an hour at most, and only if the app has some. A message that a later platform describes in a way this version
does not know is left out, and the others show.

### Erasing

```swift
try await Push.eraseData()
```

Deletes what the server keeps of the device, then the credentials and everything the SDK keeps on the device, and gives
the token back to the system. Nothing is left: not the tags, the groups or the login, nor the language of `setLanguage`
(it is the one of the system again), the switch of `optOut()` (it is on again), what waited to be sent, or a tap nobody
has handled. An app with a language of its own calls `setLanguage` again; that alone registers nothing.

If the server cannot be reached, or asked to wait, it throws and nothing changes. Make no other change until it returns:
it would be erased with the rest. It also works before `initialize`, with what an earlier launch left in the keychain;
with no credentials there, it forgets what was asked for and not sent. It throws `PushError.notInitialized` only when
there is nothing at all.

Afterwards the SDK sends nothing until the app asks for something again: a tag, a group, a login, `optIn()` or
`requestPermission()`. That registers a new device. Leaving a group, removing a tag, `logout()`, `optOut()`, outcomes
and events do not. Do not make such calls at launch for a person who erased their data.

### The log

```swift
Push.setLogLevel(.debug)        // .none, .error, .warning (default), .info, .debug
```

In Console.app or Xcode, subsystem `Pushroute`. Above `debug` no line names a token, a user id, a key or anything of a
notification. The device secret, a proof and the text of a reply are in none, at any level.

The same lines may also go to the app's own logger, or to the console of a bridge. The handler runs on any thread:

```swift
Push.setLogHandler { level, message in print("Pushroute \(level): \(message)") }
```

When nothing answers the notification center, the SDK says so in the log as an error, once the app is on the screen:
taps, buttons, replies and notifications in the foreground never reach it then.

### Objective-C, React Native and Flutter

Every call has a form that a bridge or Objective-C can use: a completion handler, called on the main thread, next to
each `async` call, and the values as dictionaries that `JSONSerialization` takes. The keys are the names of the Swift
properties, and a value that is nil is left out.

```swift
Push.Notifications.requestPermission { granted in print(granted) }
Push.eraseData { error in print(error?.localizedDescription ?? "erased") }
Push.synced(timeout: 30) { done in print(done) }

Push.User.addTags(dictionary: ["plan": "pro", "level": 3, "beta": true])   // a value of another kind is ignored
Push.track("cart_updated", dictionary: ["items": 2, "gift": true])          // with a value of another kind, the event is
let fields: [String: Any] = Push.state.dictionary
Push.Notifications.onClick { event in sendToJavaScript(event.dictionary) }
Push.onChangeRefused { refusal in sendToJavaScript(refusal.dictionary) }  // refusal["change"]["type"]: "joinGroup"...
```

A `PushError` has the domain `Pushroute.PushError` and the codes 1 (not initialized), 2 (offline), 3 (refused, with
`status` in `userInfo`) and 4 (keychain unavailable). In Objective-C the SDK is `PRPush`:

```objc
@import Pushroute;

[PRPush initializeWithAppId:@"my-app" appKey:@"pk_..." baseURL:[NSURL URLWithString:@"https://api.pushroute.dev"]
                    options:@{@"opensLinks": @YES}];   // and keychainAccessGroup, tokenRequest: @"onceAllowed"
[PRPush addTags:@{@"plan": @"pro", @"level": @3}];
[PRPush track:@"cart_updated" properties:@{@"items": @2}];   // properties may be nil
[PRPush onClick:^(NSDictionary *event) { NSLog(@"%@", event[@"messageId"]); }];
[PRPush requestPermissionProvisional:NO completion:^(BOOL granted) {}];
[PRPush openSettingsWithCompletion:^(BOOL opened) {}];
[PRPush clearAllWithCompletion:nil];
[PRPush setBadge:0 completion:nil];
```

An app delegate of Objective-C cannot be a subclass of `PushAppDelegate`: it forwards to `PRPush` as in
[An app with its own delegate](#an-app-with-its-own-delegate), with the same names
(`didRegisterForRemoteNotificationsWithDeviceToken:`, `willPresent:withCompletionHandler:`...). Live Activities take
the app's own Swift types, so they have no such form.

## The login proof, in your backend

Logging in ties the device to a person of your app, so a message "to user-1" reaches it. If the SDK could claim any
user id, anybody could read another person's notifications by claiming theirs. So the platform asks for a proof that
your backend vouches for this login.

- When you create the app on the platform you get a private login key (P-256, PEM), once. It lives in your **backend**
  and nowhere else: never in the app, never in a repository.
- Give the app an endpoint of your own, for who is signed in, that answers a proof **for the user of that session**.
  Never for a user id that comes in the request: that would be the hole the proof is there to close.
- A proof is a JWT signed with ES256, with the claims `sub` (the user id), `aud` (the app id) and `exp` (at most one
  hour ahead; ten minutes is plenty).
- The app passes it on with `Push.login(userId:proof:)`. The SDK only carries it: it cannot make one and does not check it.

Node, with nothing to install:

```js
import { sign } from "node:crypto";

// loginKey: the private login key of the app, the PEM text the platform gave once.
export function pushProof(userId, appId, loginKey) {
  const part = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const claims = { sub: userId, aud: appId, exp: Math.floor(Date.now() / 1000) + 600 };
  const text = part({ alg: "ES256", typ: "JWT" }) + "." + part(claims);
  const signature = sign("sha256", Buffer.from(text), { key: loginKey, dsaEncoding: "ieee-p1363" });
  return text + "." + signature.toString("base64url");
}
```

Go, with the standard library:

```go
// loginKey: the private login key of the app, the PEM text the platform gave once.
func pushProof(userID, appID, loginKey string) (string, error) {
	block, _ := pem.Decode([]byte(loginKey))
	if block == nil {
		return "", errors.New("the login key is not PEM")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return "", err
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok {
		return "", errors.New("the login key is not a P-256 key")
	}
	claims, err := json.Marshal(map[string]any{"sub": userID, "aud": appID, "exp": time.Now().Add(10 * time.Minute).Unix()})
	if err != nil {
		return "", err
	}
	encode := base64.RawURLEncoding.EncodeToString
	text := encode([]byte(`{"alg":"ES256","typ":"JWT"}`)) + "." + encode(claims)
	hash := sha256.Sum256([]byte(text))
	r, s, err := ecdsa.Sign(rand.Reader, key, hash[:])
	if err != nil {
		return "", err
	}
	signature := make([]byte, 64)
	r.FillBytes(signature[:32])
	s.FillBytes(signature[32:])
	return text + "." + encode(signature), nil
}
```

Python, with `pip install "pyjwt[crypto]"`:

```python
import time

import jwt  # pip install "pyjwt[crypto]"


# login_key: the private login key of the app, the PEM text the platform gave once.
def push_proof(user_id: str, app_id: str, login_key: str) -> str:
    claims = {"sub": user_id, "aud": app_id, "exp": int(time.time()) + 600}
    return jwt.encode(claims, login_key, algorithm="ES256")
```

The three are in [Example/backend](../Example/backend) and are run by the tests. Two errors are common: signing with the clock of a machine
that is wrong, and a signature in DER, which is what most libraries of cryptography give when they know nothing of JWT
(`ieee-p1363` above is the other form).

A proof is short-lived, and the SDK may need one later than the login: when the login was made offline and the proof
expired before it could be sent, when the server lost the device, or after a backup was restored on a new phone. Set
`Push.setLoginProofProvider` so the SDK can ask your backend then. Without it the login waits, as `.needsProof`, until the
app calls `Push.login` again. It waits so too when your backend has not answered in 60 seconds: the rest goes up, and the login goes on if
the proof comes later. The SDK never writes a proof to the disk.

## My notification does not arrive

Go down the list: each line rules out one thing, and the first that fails is the cause.

| # | Look at | If it is not so |
|---|---|---|
| 1 | `Push.state.isRegistered` is true | The device never reached the platform. With the log at `debug`: a wrong app id, key or address is an error there and comes as a refusal of the registration. Without connection, or with a firewall in between, it says so and tries later |
| 2 | `Push.state.permission` is `.granted` or `.provisional` | Ask for the permission. After a no, only the settings of the phone change it |
| 3 | `Push.state.isOptedIn` is true | The person, or your code, called `optOut()` |
| 4 | `Push.state.isTokenRegistered` is true | The system gave no token, or it did not reach the SDK: the Push Notifications capability, `PushAppDelegate` connected (or `didRegisterForRemoteNotifications` forwarded), and a warning in the log when the system fails. `tokenRequest: .onceAllowed` waits for the permission |
| 5 | `GET /v1/apps/{app}/devices/{id}`, from your backend or in the console, with the id of `Push.deviceId`: `hasToken` and `allowed` are true | The app talks to another app of the platform or to another environment, or the same token was registered later by another installation, which then has it |
| 6 | The audience takes the device: its tags, its groups, and the user it is logged in as | `await Push.synced()` says whether the platform has them already. A login waits for a proof: see `Push.User.loginStatus` |
| 7 | `GET /v1/apps/{app}/messages/{id}/deliveries?device={id}` says `accepted` | `rejected` comes with the reason: see below. 404: the message was not for this device, or has not left yet. A message at the local time of each person waits for the time zone of the phone |
| 8 | The phone shows it: no Focus, notifications of the app on in Settings, not in the summary or only in the Notification Center | Provisional delivery is quiet, and `iosInterruptionLevel: "passive"` too. It is the system's decision from here on |
| 9 | With the app on the screen: no `onForeground` handler called `suppress()` | Your own code hid it: no notification shows then, by design |

Reasons of a rejection that tell what to do:

| Reason | What it is |
|---|---|
| `400 BadDeviceToken` | The key of the platform is fine and the token is of the other side of Apple: a build from Xcode uses the sandbox, TestFlight and the App Store production. The SDK says which; a build signed in an unusual way may be taken for the wrong one |
| `400 DeviceTokenNotForTopic` | The bundle id in the platform is not the one of the app |
| `403 InvalidProviderToken` | The key, its id or the team id loaded in the platform |
| `the message expired` | `ttlSeconds` was over before it could leave |

It arrives, but:

| What is missing | Where to look |
|---|---|
| The picture, the video or the buttons | The service extension: its deployment target is not above the system of the phone, the library is added to it, and `video` and `image` are `https` files within the [limits](#pictures-videos-and-sounds). `xcrun simctl push` starts no extension |
| The arrival is not counted | Only the share of devices that the platform picks confirms, and only one registered before the message started counts. And the same Keychain Sharing group is first in both targets, and the app was opened once |
| The tap does nothing | `onClick` is set at launch. `opensLinks` is off by default on iOS |
| Twice | Two ids of device for one phone: each installation has its own, and the platform gives a token to the last one only |

## Waiting and trying again

Every change is kept on the device until the platform answers, and goes up in the order it was made.

| What happens | What the SDK does |
|---|---|
| No connection, or a server in trouble (5xx) | Keeps everything. Tries again by itself, with growing waits (30 seconds, doubling up to an hour, each up to half as long again at random so that phones that failed together do not come back together), and each time the app comes to the front, the connection returns or something changes |
| 429, or a 503 that says for how long | Calls nobody before the time in `Retry-After` is over, and then up to half as long again, at random, so that all the phones do not come back at once. Opening the app does not shorten it, nor does closing it. One minute when it does not say, a day at most |
| 403, a redirection, a page instead of the platform's answer (even with 200), or any other answer that is not the platform's own | A firewall or a proxy: the same as no connection. Nothing is dropped, and a redirection is never followed: it would take the secret of the device to another address |
| 400, 409, 413 or 422 | The platform will never take it: that change is dropped and told, and the rest goes on |
| 401, 404 | Told apart by their code: another proof, the device registered again with everything, or the app refused until it starts again |

Tags go up as `PATCH`. If a network blocks that method, the tags wait and everything else passes.
The system suspends an app that is not on the screen, so what waits goes up when it is opened next.

## What a notification looks like

The platform puts an object under the key `push`, next to `aps`. The SDK reads `id`, `receipt`, `url`,
`data`, `image`, `video`, `audio`, `buttons` and `group`, ignores any key it does not know, and treats a value of the wrong
kind as missing. A notification without that object is not this platform's: the SDK leaves it alone.

When a message has buttons, the extension sets the notification's category to one made for those buttons,
which replaces the `category` of the message for that notification.

### Pictures, videos and sounds

Send `image`, `video` (with `image`) or `audio` in the message: there is nothing to do in the app. The extension
attaches the video, or else the sound, or else the image. The image is fetched at the same time, and shows when the
other fails, is too large or is not there after 25 seconds.

| | Types | Limit |
|---|---|---|
| `image` | JPEG, PNG, GIF (it moves), HEIC | 10 MB |
| `video` | MP4, M4V, MOV, MPEG | 50 MB |
| `audio` | MP3, M4A, WAV, AIFF | 5 MB |

- The limits are the system's. The notification shows only when the download ends, so a heavy file delays it:
  keep a video under 10 MB and an image under 1 MB.
- A video plays when the person holds the notification down. Use H.264 or HEVC with AAC sound.
- Only `https`, redirections included. The server must send the right `Content-Type`; `application/octet-stream` is
  taken when the address ends in the right extension.
- A notification is always shown, at worst without its media, and its arrival is confirmed all the same.
- The address is fetched without cookies and with nothing that names the device, but whoever hosts the file sees the
  IP address of each phone, as with any download.

To change the notification last of all, override `willDeliver(_:message:)` in the extension. It must be quick: it is
also called when the system's time has run out.

## What the SDK adds to an app

| | Today | Limit, checked on each change |
|---|---|---|
| Code and data, for iPhones, in Release | 1.29 MB | 1.56 MB |

As `xcrun size` counts it, before the app's own linking strips what it does not use; plus the privacy manifest. The SDK
depends on nothing else. `scripts/sizes.sh` checks it; a change over the limit says so in its pull request and moves it
here too.

The network: a registration at most once a day when nothing changed, and only with the app on the screen; each change
of the app as one small call, sent when there is a connection. Nothing waits for the network at launch. A launch with nothing
new reads the preferences and the keychain once each, writes neither and sends nothing: `LaunchCostTests` counts it on each
change. The time the launch takes and the memory are not measured yet: that needs a device.

## Privacy

The SDK talks only to the address given to `Push.initialize`, and uses no advertising identifier, no location
and no contacts.

### What is sent and when

| What | When |
|---|---|
| A random device id made by the SDK, and a random secret that proves later calls come from the same installation (the platform keeps only its hash) | Every call, and never to another address: a redirection is not followed |
| The app's public key | Every call |
| The name and the version of the SDK, as `pushroute-ios/0.6.0` | Every call |
| That it is iOS, the push token Apple gives the app, and whether the build is a development one | Registration |
| The language (the system's first preferred language, or the one the app set) | Registration |
| The time zone the phone is set to, as `America/Sao_Paulo`. It is a setting and not a place: the location is never read | Registration, and again when it changes |
| The app's version, and whether a screen of the app shows | Registration |
| Whether notifications are allowed: the system's permission and the person's switch | Registration |
| The tags and groups the app sets | When they change |
| The user id and the login proof the app passes | Login |
| That a message arrived, when the platform asks this device to confirm it | On arrival |
| That a notification was opened, and the id of the button pressed | On the tap. Not when it is swiped away, nor when the app is opened from its icon |
| An outcome: its name, its value and its id, as the app gives them (or a random id), and the id of the message it is credited to | When the app calls `trackOutcome` |
| An event: its name and its properties, as the app gives them, and a random id | When the app calls `track` |
| How many seconds ago an opening, an outcome or an event happened, measured by the phone since then, not its date and time | When one waited for a connection |
| That a message inside the app was shown or closed, and the id of the button pressed | Once for each |
| That this device asks for a code for a test device, and nothing more | When the app calls `Push.testDeviceCode()`, only in a build for development |
| The token that starts Live Activities of each type, with whether the system can follow channels (iOS 18 or later); the token of each activity, its id, and that it is over | When the system gives them, only for the types the app follows |
| **Never**: the text of a reply, the address of a link, the contents of `data`, the names given to `Push.InApp.trigger` | |

To whoever hosts the picture, the video or the sound of a message (the platform, or the address the message names): a
plain download, when the notification arrives, with no identifier, no name of the app and no language: whoever hosts it sees the IP
address and `pushroute-ios` with the version of the SDK.

The platform also learns when the app was last used, from the time of a registration with a screen showing (once a day
when nothing changes), and the device's IP address as with any request.

### What is kept on the device

- In the keychain, on this device only: the device id, the secret, the app id, the public key and the
  platform's address. It is not part of a backup that moves to another phone, so two phones never share an
  installation. It survives deleting the app; a reinstalled app is the same device for the platform.
- In the app's preferences: the tags, groups and user id as last confirmed, the changes still to send, the
  switch, the language, the last registration including the push token and the time zone, the id and the time of the last message
  opened, when the groups and tags taken away lately were, and until when the server asked to wait. Never the secret, never a proof.
  Apart from them, the tokens of the Live Activities it told the platform.

- Also in the preferences, the messages inside the app that are for this device, and how many times and when each was shown. Their
  pictures are in the caches, for 30 days.
- In the extension's temporary folder: the files it attached, deleted when a later notification arrives.

A reply that no handler has had yet is in memory only. `Push.eraseData()` deletes all but those files, on the platform and
on the device.

### The form of the store

The package brings its own privacy manifest (`PrivacyInfo.xcprivacy`), which Xcode adds to the app's privacy report.
It declares:

- `UserDefaults`, reason `CA92.1`: the app's own preferences. It is the only API with a required reason that the SDK uses.
- Data collected, linked to the person and not used for tracking:

| In the manifest and in App Store Connect | What it is | For |
|---|---|---|
| Identifiers, Device ID | The device id the SDK makes, and the push token | App functionality |
| Identifiers, User ID | The user id, if you use `Push.login` | App functionality |
| Usage Data, Product Interaction | Arrivals, openings, outcomes and events | Analytics |
| Other Data | The settings a message needs: language, time zone, version of the app, whether notifications are allowed | App functionality |

The time zone is not Location: it is a setting of the phone, as the language is, and says neither where it is nor in which
country. "Other Data" is declared since 0.3.0, also for what was sent before it. The labels in App Store Connect are yours to
fill in. Add what your app puts in tags and in the properties of events, and "Purchases" if your outcomes or events tell them.

The table is checked against the code: `WhatIsSentTests` lists every field and header the SDK's own calls send, and a field
added to the SDK fails it until this section, the manifest and these answers say it too. Read this section again before
each release, and change the app's label when it changes.

## What differs between iOS and Android

The same calls do the same on both, but for this:

| | iOS | Android |
|---|---|---|
| Names | `onClick`, `onForeground`, `onChangeRefused`, `addObserver` | `addClickListener`, `addForegroundListener`, `addRefusalListener`, `addStateListener` |
| A tap opens the link by itself | Only with `opensLinks: true` | Unless `opensLinks = false` |
| `eraseData()` | Waits for the server, and throws when it cannot be reached | Returns at once, and the server is told when there is a connection |
| `deviceId` after it | `nil` | The id the next device will have |
| A refused login | Shows as the user, with `.needsProof` | Shows as nobody, with `REFUSED` |
| A reply before there is a handler | Waits as long as the process lives | Waits for a week, encrypted, also if the process ends |
| Silent messages | To `onSilent` | To `addSilentListener` |
| Live Activities | `Push.LiveActivities` | There are none: a silent message that updates an ongoing notification of the app |
| `setBadge` | Sets the number on the icon | Does nothing and answers false: the launcher counts the notifications on the screen |
| What is read back right after `initialize` | What the last launch left | Nothing for a moment, while the files are read |

## From an earlier version

### 0.6.0

Change the version of the package: the calls of 0.5.0 are the same, and what it kept on the phone is still good. New: `Push.track`, for the
events of the app. Every change is in [CHANGELOG.md](../CHANGELOG.md).

### 0.5.0

Change the version of the package: the calls of 0.4.0 are the same. New: [CocoaPods](#install), [clearing the notifications and the badge](#clearing-the-notifications-and-the-badge), the calls for
[Objective-C and bridges](#objective-c-react-native-and-flutter), `Push.setLogHandler`, and a ready
[example app](../Example). `Push.setLoginProofProvider` and `Push.LiveActivities` are the names the other SDKs use for
`Push.onLoginProofNeeded` and `Push.Activities`, which keep working: each pair is the same thing. A silent message's
arrival now goes up before the system suspends the app, and the log says when nothing answers the notification center.
Every change is in [CHANGELOG.md](../CHANGELOG.md).

### 0.4.0

Change the version of the package. The calls of 0.3.0 are the same, what it kept on the phone is still good, and nothing has to be
moved. New, and nothing happens until the platform or your app uses it:

- [Messages inside the app](#messages-inside-the-app): `Push.InApp`. The ones for "the app opens" show without a line of code,
  so call `pause()` on the screens where nothing should come up.
- [Live Activities](#live-activities): `Push.Activities`, from iOS 16.2; started by your backend, from 17.2.
- The platform knows whether somebody opened the app or the system launched it. A silent push, a Live Activity or a task no longer
  counts as using it, so "last seen" in the console may be earlier than before, and is right.

When somebody logs out, or another person logs in, the messages and the Live Activities that were theirs leave the phone.

### 0.3

It has another name: the module was `PushPlatform` and is `Pushroute`. Change the product of the package and the `import`; the
calls are the same. What the SDK keeps has another name too: an app that had 0.2 or 0.1 registers as a new device, and
what was waiting is lost. Nobody had published one.

From 0.2, these behave in another way:

- The time zone goes up with the registration.
- `synced()` is false while a change the server refused in this launch was neither made again nor undone. It used to be true
  the next time it was asked.
- Leaving a group, or removing a tag, that does not show in the app is sent, once a day for each.
- A login that is refused logs out whoever was there before, on the platform too.
- `eraseData()` before `initialize`, with nothing in the keychain, forgets what was waiting instead of throwing.
- The token is asked for as soon as an erased installation asks for something again, and not at the next return to the app.
- With `.onceAllowed`, no token is asked for while the person's switch is off.
- A 403 or a redirection is "later" and no longer a refusal, and a redirection is not followed.
- A blank language is the one of the system. It used to be ignored.
- The `value` of an outcome is up to 1e9. It used to be 1e12.
- Past 500 openings and outcomes without connection, the oldest go and not the newest.

From 0.1, besides:

- A button without `url` no longer opens the app. Give it one, as `myapp://...`, if it should.
- `event.url` is nil for such a button, instead of the message's address.
- Links with `http` and the other schemes of the table above are no longer given to the app.
- `willDeliver` is now also called when the system's time ran out.

## Tests

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The example app is built with `xcodebuild -project Example/PushExample.xcodeproj -scheme PushExample -destination
'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`, and the package in the language mode of Swift 6 with
`xcodebuild -scheme Pushroute -destination 'generic/platform=iOS Simulator' build SWIFT_VERSION=6`.

They run on a Mac against a server and system services made for the tests. macOS is a platform of the
package only for that; the SDK is for iOS. The code of this guide is compiled with them: the parts with UIKit only in
the build for iOS, `xcodebuild -scheme Pushroute -destination 'generic/platform=iOS Simulator' build-for-testing`. The
proofs of the backend are made with `node`, `go` and `python3`, whichever there is; `PUSH_TEST_PYTHON` names a Python that
has PyJWT.

On each pull request, before each release and every Monday, the workflow `devices` runs them on iPhone simulators, where the parts with UIKit run too:

| Version | |
|---|---|
| iOS 18 | The oldest that GitHub's runners have |
| iOS 26 | The newest that GitHub's runners have |

The SDK supports iOS 15 and later. iOS 15 to 17 are not run each week, and neither is a beta: the runners do not have
them. To run the tests on a simulator of your own: `xcodebuild test -scheme Pushroute -destination 'platform=iOS
Simulator,name=<an iPhone you have>'`.

`RealServerTests` run only when the environment names a server. They use the SDK's own HTTP against the platform on
one machine, in an app they make there. What a server does not have yet is skipped, and says so:

```
PUSH_TEST_SERVER=http://localhost:8081 swift test --filter RealServerTests
```

## License

Apache 2.0. See [LICENSE](../LICENSE). To change something, or to report a problem: [CONTRIBUTING.md](../CONTRIBUTING.md) and
[SECURITY.md](../SECURITY.md).
