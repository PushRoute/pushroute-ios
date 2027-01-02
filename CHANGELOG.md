# Changelog

Every change to the public API of the SDK. Calls of an earlier version keep working: they are added to, or deprecated, and never
removed in a minor version. For earlier versions, see "From an earlier version" in the [guide](docs/guide.md).

## Unreleased

## 0.8.0 - 2027-01-02

**Not tried on a real phone yet**: neither the window of Apple, alone or after a button, nor what is under "Fixed". The tests stand in for both.

### Added

- **Reviews**: a message inside the app may ask for a review in the App Store, with nothing to add in the app. Either the window of Apple
  alone, or a button of a message, which asks once the message has gone. Apple decides whether its window shows. The SDK asks once in 120 days
  at most. `PushInAppMessage.asksForReview` and `PushInAppButton.asksForReview` say that it is one of these. Such a message has empty texts and the
  form `.card`, and such a button the action `.close`: a `switch` over either goes on compiling. In the `dictionary` of both, `asksForReview` is there
  only when it is true, and a wrapper passes it on.

### Fixed

- **`Push.eraseData()` erases the device of this app and no other**, when several apps of a team share a keychain group. In versions 0.5.0 to
  0.7.0, called before `Push.initialize`, it could erase the device of another app of the group. It now throws `PushError.notInitialized` when what is in the keychain may be of another app, and
  erases nothing: call `initialize` first.
- **`Push.eraseData()` throws when the keychain has the credentials of another app of the group instead of its own.** In the same versions it
  could end with no error while the device of this app was still at the platform. It throws, or erases its own device if this run of the app knows it. An app
  that was written over and then called `initialize` is a new device, and the one before can only be erased from your backend: the log warns.
  **One case is left**: if that other app then erased its own data, the keychain has nothing, and `eraseData()` called before `initialize`
  still ends with no error while the device of this app stays at the platform. To avoid it, give each app a keychain group of its own and name
  it in `initialize(..., keychainAccessGroup:)`.
- **`Push.eraseData()` leaves the credentials of other apps in the keychain.** In an app with a keychain group of its own first and a shared one
  second, it also deleted the ones of another app in the shared group: that app registered as a new device, and its device of before stayed at
  the platform with nobody to erase it.
- The system also forgets who wrote to the person in a chat between a `logout` and the next `login`, and until the platform heard of the change.
  Who logged in next could see them in the suggestions.
- The device in use is never erased as the one of an app before, also when the keychain cannot be written.

## 0.7.0 - 2027-01-02

### Known problems

- **`Push.eraseData()` in an app that shares a keychain group with another app of the team.** Called before `Push.initialize`, it may erase the
  device of the other app, or return with no error while the device of this app is still at the platform. When the app also has a group of its
  own, it deletes the credentials of the other app from the phone, and that one registers as a new device: also after `initialize`, if that
  was given no `keychainAccessGroup`. Versions 0.5.0 to 0.6.0 have it too. Share no group with another app, or name the one of this app alone
  in `initialize(..., keychainAccessGroup:)` and call it first. An app that shares no group with another is not affected. The next version
  fixes it.

### Added

- **Widgets and controls that the backend has drawn again**: the SDK tells the platform which there are, and draws them again when a message says
  so before iOS 26. There is no call for it: the app adds `.pushHandler` to its widgets. Such a message does not go to `onSilent`. A wrapper
  has nothing to pass on. Built with Xcode 16, the SDK has no token of the widgets, and on iOS 26 they are drawn again as before it.
- **A carousel of pictures**: a message with `carousel` shows 2 to 5 pictures, each with its title and its link, that a person swipes
  through without opening the app. The app adds a notification content extension with
  `final class NotificationViewController: PushNotificationContentExtension {}`. `PushClickEvent.picture` says which one was
  tapped and `PushMessage.carousel` has them all, as `PushPicture`. A wrapper passes on `picture`, and has to add that extension to the app.
- **Messages of a chat**: with `conversation`, the notification shows the name and the photo of who writes, in an app with the capability
  Communication Notifications. `PushMessage.conversation` has it, as `PushConversation`. A wrapper has nothing to pass on, but its extension
  has to be built with this version.
- `Push.Notifications.requestPermission(critical:provisional:)` asks also for critical alerts, in an app with the entitlement of
  Apple for them. With a completion handler for bridges, and `PRPush requestPermissionCritical:provisional:completion:`. A wrapper has to
  pass on `critical`; Android has no such question.
- A message may name a text of the app instead of saying it (`titleKey`, `bodyKey`, `subtitleKey` and their values). iOS shows it
  with any version of the SDK, and the key when the app does not have the text. Now `PushNotificationServiceExtension` puts the
  text of the message there. A wrapper has nothing to do, but its extension has to be built with this version.
- `PushMessage` says `title`, `body`, `subtitle`, `sound`, `badge` and `collapseId`, as `PushNotification` on Android, and so do
  the `dictionary` of a message and of the events. A wrapper passes them on in its `notification` object.
- `PRPush testDeviceCodeWithCompletion:`, for the code of a test device from Objective-C, `Push.testDeviceCode(completion:)` and
  `PushTestDeviceCode.dictionary`. A `PushTestDeviceError` has a description, and a stable domain and code as an `NSError`.

### Changed

- `Push.initialize` with another app id also erases the device of the first app from the platform, once the new app has registered the
  phone. A wrong app id leaves that device where it is, and so does the device of another app that shares the keychain group. It is said again for up to 30 days
  to a server that does not answer, and neither the rest nor `Push.eraseData()` waits for it.
  Messages inside the app that waited for the first one no longer show.
- What happened with a message inside the app and waited for a connection says how many seconds ago it was, as an opening does (`X-Ago`).
- A picture of a message inside the app of more than 40 million pixels is not drawn, as on Android: the message shows without it.

### Fixed

- Changing the time of the phone no longer brings forward, or puts off, a message inside the app.
- `Push.eraseData()` also deletes the pictures of messages inside the app that the phone kept, as on Android.
- A file that is not a picture is no longer kept as the picture of a message inside the app. The message was shown
  without one for up to 30 days, even after the address had a good one.

## 0.6.0 - 2027-01-01

### Added

- **Events**: `Push.track(_:properties:)` says that something happened in the app, for the journeys of the platform, with up to
  20 properties. It is kept with no connection and counted on the day it happened, and a retry counts once. An event that the
  platform refuses, or one too many for the day, is dropped with a warning in the log, and nothing else waits for it.
  `Push.track(_:dictionary:)` for bridges, and `PRPush track:properties:`.

## 0.5.0 - 2026-12-29

From 0.4.0, change the version of the package. The calls are the same, and what the phone keeps is still good.

### Fixed

- A state observer always ends with the newest state. When the app changed something while the SDK was busy, the
  two could be told in the wrong order, and the observer kept the older one until the next change.
- `Push.initialize` called again with another address, or another app, while a call was on its way: the answer of the first
  server was taken as one of the second, so the device might not register there, or a change might never reach it.
- A login proof that the app's backend never gives no longer holds everything else back: after 60 seconds the login waits, as
  `.needsProof`, and the rest goes up. If the proof comes later, the login goes on then.
- When the device registers again with everything (the platform lost it, or it is another address), the platform is told again
  what starts Live Activities on it and which ones it shows. Before, it could take up to a day.
- Before iOS 18, a Live Activity that the app starts right after somebody logged out is no longer taken for one of who left,
  and taken off the screen, when it was asked for with `Push.LiveActivities.pushType(for:)`.
- An app that starts while the phone is still locked waits for the unlock to send anything. What the app asks for meanwhile
  goes up then.
- A call to the platform takes 60 seconds at most, and what it answers 1 MB.
- Taking a handler away, or putting another in its place, no longer stops the app when what the handler held calls the SDK
  as it is let go.

### Added

- An opening or an outcome that waited for a connection says how many seconds ago it happened (the header `X-Ago`),
  so the platform counts it on the day it happened. It is measured by the clock that only goes forward, not by the
  phone's date and time, which a person may have changed. A platform without the header counts it when it arrives.
- `Push.Notifications.clearAll()` takes off the screen the notifications that came through the platform, and
  `Push.Notifications.setBadge(_:)` sets the number on the app's icon (0 takes it away), answering whether the system took
  it. The same calls on Android and in the framework SDKs. With completion handlers for bridges, and
  `PRPush clearAllWithCompletion:` and `PRPush setBadge:completion:`.
- `Push.Notifications.openSettings()`, as on Android: opens the app's notification settings, where a person who said no
  can turn notifications on. With a completion handler for bridges, and `PRPush openSettingsWithCompletion:`.
- **Silent messages to a handler**: `Push.Notifications.onSilent { message in ... }`, async, answers whether there was new
  data, as `addSilentListener` on Android; `PRPush.onSilent` in Objective-C. `PushAppDelegate` answers the system when the
  handler ends, within 25 seconds. For an app with its own delegate,
  `Push.Notifications.didReceiveRemoteNotification(_:fetchCompletionHandler:)`. With no handler, as before.

- **CocoaPods**: `Pushroute.podspec`, the same sources as the Swift package, with the privacy manifest in the bundle
  `Pushroute_Privacy`. Until it is published: `pod 'Pushroute', :git => 'https://github.com/PushRoute/pushroute-ios.git', :branch => 'main'`.
- **Objective-C**: the class `PRPush` (`PushObjC` in Swift) with every call of `Push`, and `PRObservation` (`PushObjCObservation`)
  with `cancel`. Values are dictionaries (below); handlers are called on the main thread.
  - `+initializeWithAppId:appKey:baseURL:options:`. Options: `keychainAccessGroup` (text), `tokenRequest` (`"always"`,
    `"onceAllowed"`), `opensLinks` (boolean). Values of another type are ignored.
  - `+deviceId`, `+state`, `+addObserver:`, `+syncedWithTimeout:completion:`, `+onChangeRefused:`, `+setLogLevel:` (0 none,
    1 error, 2 warning, 3 info, 4 debug), `+setLogHandler:`.
  - `+loginWithUserId:proof:`, `+logout`, `+onLoginProofNeeded:` (the handler gets the user id and a `reply` block to call
    once with a proof or nil), `+optIn`, `+optOut`, `+eraseDataWithCompletion:`, `+trackOutcome:value:outcomeId:`.
  - `+addTags:`, `+removeTags:`, `+tags`, `+joinGroup:`, `+leaveGroup:`, `+groups` (sorted), `+setLanguage:`.
  - `+requestPermissionProvisional:completion:`, `+permission` (`"notAsked"`, `"granted"`, `"denied"`, `"provisional"`),
    `+onClick:`, `+onForeground:` (the block answers whether to show it), `+messageWithUserInfo:`.
  - For an app delegate of its own: `+didRegisterForRemoteNotificationsWithDeviceToken:`,
    `+didFailToRegisterForRemoteNotificationsWithError:`, `+didReceiveRemoteNotification:`, `+willPresent:withCompletionHandler:`,
    `+didReceive:withCompletionHandler:`.
  - Messages inside the app, on the main thread: `+triggerInApp:`, `+pauseInApp`, `+resumeInApp`, `+dismissInApp`, `+refreshInApp`,
    `+shouldShowInApp:`, `+onInAppButton:` (the block gets `message` and `button`, and answers true to prevent the default).
- **Dictionaries** that `JSONSerialization` takes, for bridges: `dictionary` on `PushState`, `PushMessage`, `PushButton`,
  `PushClickEvent`, `PushForegroundEvent`, `PushRefusal`, `PushRefusal.Change`, `PushInAppMessage` and `PushInAppButton`. The keys
  are the names of the Swift properties; nil values are left out; URLs are texts; groups are sorted. `PushRefusal.Change.type` is the
  name of the case (`"tags"`, `"joinGroup"`, `"leaveGroup"`, `"login"`, `"logout"`, `"opened"`, `"received"`, `"registration"`),
  and its dictionary carries `set` and `removed`, `group`, `userId` or `messageId`.
- `PushTagValue(any:)`, from a text, a number, a boolean (also an `NSNumber` of a boolean), a list of texts or a date; and
  `PushTagValue.anyValue`. `Push.User.addTags(dictionary: [String: Any])`: values of another kind are ignored with a warning.
- **Completion handlers** next to the `async` calls, called on the main thread:
  `Push.Notifications.requestPermission(provisional:completion:)`, `Push.eraseData(completion:)`,
  `Push.synced(timeout:completion:)`.
- `Push.setLogHandler(_:)`: every log line the level lets through also goes to the app's handler, on any thread. The system's log
  still gets them.
- `PushError` is a `LocalizedError` with a description in English, and a `CustomNSError` with the domain `Pushroute.PushError` and the
  codes 1 `notInitialized`, 2 `offline`, 3 `refused` (`status` in `userInfo`), 4 `keychainUnavailable`.
- `Push.setLoginProofProvider(_:)` (`+setLoginProofProvider:` in Objective-C) and `Push.LiveActivities`, the names the other SDKs
  use. `Push.onLoginProofNeeded` and `Push.Activities` keep working, with no warning: each pair is the same thing, so the provider
  set last, by either name, is the one asked.
- `Push.testDeviceCode()`, async: a code that a member of the team types in the console to add this device to the test devices of the
  app. Only in a build for development (from Xcode, or the simulator): anywhere else it throws `PushTestDeviceError` and sends nothing. A
  platform without this call refuses it, with `.refused`.
- Doc comments on every public call and value.
- `Example/PushExample.xcodeproj`: the example app with its notification service extension and a file of Objective-C, ready to run.

### Changed

- Every call says the version of the SDK, in `User-Agent: pushroute-ios/0.5.0`. Nothing of the phone nor of the app goes with it.
- The text of a refusal is read from `detail`, or from `error` of a server from before.
- Receipts wait like the rest: the arrival of a message is said once, also when the system hands it over again.
- A 2xx whose body is not JSON (a proxy's page, a sign-in page) is taken as no connection: the change stays and goes up
  later, as the README says, instead of being taken as done.
- The same app at another `baseURL` (a build moved to another environment, with the same version) registers there at once
  and sends again the tags, groups and login the old address had confirmed. Before, it could wait up to a day, and said it
  was registered.
- Ordinary retries (no connection, a server in trouble) wait up to half as long again, at random, as on Android, so that
  phones that failed together do not come back together.
- An app deleted and installed again starts with nobody logged in, on the phone and on the server; it keeps its device, tags
  and groups. Before, the person of the deleted app came back logged in. The SDK tells it apart from an update by its notes,
  which deleting the app erases and an update keeps. An app whose person is still signed in calls `Push.login` at launch.
- A silent message whose arrival is confirmed (`receipt`), or that refreshes the messages inside the app, asks the system for
  background time, so the receipt goes up before the app is suspended. Before, it waited for the next opening.
- The log has an error, once per launch with the app on the screen, when nothing answers `UNUserNotificationCenter`: taps,
  buttons, replies and foreground notifications never reach the SDK then.
- The service extension logs an error when it finds nothing of the app in the keychain (another Keychain Sharing group, or the
  app never opened): every arrival went unconfirmed without a word.
- `Push.initialize` called again with another configuration no longer adds another set of system observers.
- The package compiles in the language mode of Swift 6. Apps in either mode see no warning from it.

## 0.4.0 - 2026-12-21

From 0.3.0, change the version of the package. The calls are the same, and what the phone keeps is still good.

### Added

- Messages inside the app: `Push.InApp`. Those meant for when the app opens show without any code, so call `pause()` on
  the screens where nothing should come up.
- Live Activities: `Push.Activities`, from iOS 16.2. Your backend can start them from iOS 17.2.

### Changed

- The platform knows whether somebody opened the app or the system launched it. A silent push or a Live Activity no
  longer counts as using the app, so "last seen" may be earlier than before, and correct.
- When somebody logs out, or another person logs in, the messages and the Live Activities that were theirs leave the
  phone.

## 0.3.0 - 2026-12-20

The module `PushPlatform` is now `Pushroute`: change the product of the package and the `import`. What the SDK keeps on
the phone is stored under the new name too, so an app that had an earlier version registers as a new device.

### Added

- The time zone of the phone is sent with the registration.
- When the platform asks the SDK to wait (`Retry-After`), it waits.

### Changed

- `synced()` is false while a change refused in this launch was neither made again nor undone. It used to be true the
  second time.
- Leaving a group, or removing a tag, that the app does not have is still sent, once a day for each.
- A refused login also logs out whoever was logged in before.
- `eraseData()` before `initialize`, with nothing in the keychain, forgets what was waiting instead of throwing.
- With `.onceAllowed`, no token is asked for while the person's switch is off.
- A 403 or a redirect means "try later", not a refusal.
- A blank language means the system's language. It used to be ignored.
- The `value` of an outcome goes up to 1,000,000,000. It used to be a thousand times that.
- Past 500 openings and outcomes without a connection, the oldest are dropped, not the newest.
- The privacy manifest declares "Other Data", for the language, the time zone, the app version and the permission.

## 0.2.0 - 2026-12-19

### Added

- Video, sound and written replies in notifications; buttons in red and with a symbol; links with the app's own scheme;
  outcomes (`Push.trackOutcome`).

### Changed

- A button without a `url` no longer opens the app. Give it one, such as `myapp://...`, if it should.
- For such a button `event.url` is nil. It used to be the link of the message, which is still in `event.message.url`.
- Links with `http` and the other refused schemes no longer reach the app.
- `willDeliver` is also called when the system's time for the extension has run out.

## 0.1.2 - 2026-12-19

### Fixed

- `eraseData()` compiles with Xcode 16.

## 0.1.1 - 2026-12-19

### Added

- `Push.synced(timeout:)` answers once the platform has everything asked so far, and `isTokenRegistered` says whether it
  has the token.
- `Push.onChangeRefused` tells the app about a change the platform refused.
- `tokenRequest: .onceAllowed` asks the system for the token only while notifications are allowed.

### Changed

- The SDK follows the codes the platform answers with.

## 0.1.0 - 2026-12-19

The first version: registration, tags, groups, login, taps, pictures and arrivals.
