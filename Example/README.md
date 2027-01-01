# Example app

A SwiftUI app that uses every part of the SDK: permission, the person's switch, groups, tags, login, erasing,
taps, replies, links, outcomes, events, messages inside the app and notifications in the foreground. It has no Live Activity,
which needs a widget. `PushExample/ObjectiveC.m` makes the same calls from Objective-C, as an app written in it or the
native side of a React Native or Flutter bridge would. It needs iOS 17, since its screen reads `Push.observable`.

## Run it

1. Open `PushExample.xcodeproj`. It uses the SDK from this folder, as a local package: it has the app, its
   notification service extension, the capabilities (Push Notifications, Remote notifications in the background,
   Keychain Sharing with the group `com.example.pushexample.shared`) and the URL scheme `pushexample`.
2. In `PushExampleApp.swift` set `Config` to your app id, its public key and the address of the platform. In
   `Backend.swift` point `proofURL` at an endpoint of your backend that makes login proofs, or leave it: all
   but the login works without it.
3. To run on a device: in Signing & Capabilities of both targets pick your team, and change the bundle ids
   `com.example.pushexample` and `com.example.pushexample.NotificationService` to ids of your own.
4. Run. Tap "Turn on notifications", then send a message from the platform to the device id shown under Support.

Push notifications on a real device need an Apple developer team. A simulator on a Mac with Apple silicon gets a
token too, and `xcrun simctl push` shows it a notification; that command starts no service extension, so there is no
image or video, no button and no confirmed arrival. A platform on your own machine (`http://localhost`) works as it
is: both targets allow local networking.

To build it without signing, as the tests do:

```
xcodebuild -project Example/PushExample.xcodeproj -scheme PushExample \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

To see a video, a reply and a link, send this from your backend, with addresses of your own files:

```json
{"audience": {"devices": ["<the device id>"]}, "defaultLanguage": "en",
 "content": {"en": {"title": "Hello", "body": "Hold to see more"}},
 "image": "https://example.com/a.jpg", "video": "https://example.com/a.mp4", "url": "pushexample://offer/7",
 "buttons": [
   {"id": "answer", "text": "Answer", "reply": true, "placeholder": "Your answer", "icon": "arrowshape.turn.up.left"},
   {"id": "see", "text": "See it", "url": "pushexample://offer/7/detail", "icon": "eye"},
   {"id": "no", "text": "Not for me", "destructive": true}]}
```

"Answer" and "Not for me" leave the app closed; open it afterwards and they are under "From the notifications".
Then tap "Purchase of 9.99": the platform credits it to that message. To see a receipt, look at the
message's arrivals on the platform: only the share of devices the platform picks confirms each message.
