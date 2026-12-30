# Pushroute for iOS

[![Release](https://img.shields.io/github/v/release/PushRoute/pushroute-ios?label=release)](https://github.com/PushRoute/pushroute-ios/releases)
[![Platform](https://img.shields.io/badge/iOS-15%2B-lightgrey)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange)](#requirements)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

The native iOS SDK for [Pushroute](https://pushroute.dev): push notifications, in-app messages and Live Activities, with
audience targeting and outcome tracking.

[Documentation](https://pushroute.dev/docs/start/ios/) · [Guide](docs/guide.md) · [Changelog](CHANGELOG.md) · [Android SDK](https://github.com/PushRoute/pushroute-android)

## Features

- **Rich notifications**: images, video, sounds, action buttons and text replies.
- **Audience**: typed tags, groups, and user login verified by your backend.
- **In-app messages and Live Activities**, driven from the same platform.
- **Measurement**: deliveries, opens and custom outcomes.
- **Offline first**: changes apply locally at once, persist, and sync in order.
- **No third-party dependencies, no method swizzling.** Every call is thread-safe.

## Requirements

| | Minimum |
|---|---|
| iOS | 15.0 |
| Xcode | 16 |
| Swift | 5.9 (Swift 6 language mode supported) |

## Installation

### Swift Package Manager

In Xcode, **File > Add Package Dependencies** and enter `https://github.com/PushRoute/pushroute-ios.git`. Or in `Package.swift`:

```swift
dependencies: [.package(url: "https://github.com/PushRoute/pushroute-ios.git", from: "0.5.1")],
targets: [.target(name: "App", dependencies: [.product(name: "Pushroute", package: "pushroute-ios")])]
```

### CocoaPods

```ruby
pod 'Pushroute', :git => 'https://github.com/PushRoute/pushroute-ios.git', :branch => 'main'
```

## Quick start

You need an app in the [Pushroute console](https://pushroute.dev), with its app id, its public key and your APNs key (`.p8`) uploaded.

**1. Add the capabilities** *Push Notifications* and *Keychain Sharing* to the app target.

**2. Initialize at launch**, and ask for permission when it makes sense in your app:

```swift
import Pushroute
import SwiftUI

@main
struct MyApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var delegate

    init() {
        Push.initialize(appId: "my-app", appKey: "pk_...", baseURL: URL(string: "https://api.push.example.com")!)
    }

    var body: some Scene {
        WindowGroup {
            Button("Turn on notifications") { Task { await Push.Notifications.requestPermission() } }
        }
    }
}
```

**3. Add a Notification Service Extension** target for media, buttons and delivery reports. Link `Pushroute` to it, give it the same
Keychain Sharing group as the app, and replace its class:

```swift
import Pushroute

final class NotificationService: PushNotificationServiceExtension {}
```

**4. Run the app and send a message** from the console to the device in `Push.deviceId`.

UIKit apps, and apps with their own delegate, are covered in [the guide](docs/guide.md#an-app-with-its-own-delegate).

## Usage

```swift
// Who is using the app. The proof is a short-lived token signed by your backend.
Push.login(userId: "user-1", proof: proofFromYourBackend)

// Who to reach.
Push.User.addTags(["plan": "pro", "level": 3])
Push.User.joinGroup("offers")

// What came of it.
Push.trackOutcome("purchase", value: 19.90, id: order.id)

// What was tapped.
Push.Notifications.onClick { event in
    print(event.messageId, event.buttonId ?? "opened", event.data)
}
```

## Documentation

| Topic | |
|---|---|
| Permission, login, tags, groups, links | [The calls](docs/guide.md#the-calls) |
| Signing login proofs in Node.js, Go and Python | [The login proof](docs/guide.md#the-login-proof-in-your-backend) |
| Live Activities | [Live Activities](docs/guide.md#live-activities) |
| Objective-C, React Native, Flutter | [Bridges](docs/guide.md#objective-c-react-native-and-flutter) |
| What is sent, what is stored, App Store privacy label | [Privacy](docs/guide.md#privacy) |
| Binary size and network use | [Footprint](docs/guide.md#what-the-sdk-adds-to-an-app) |
| Nothing arrives | [Troubleshooting](docs/guide.md#my-notification-does-not-arrive) |
| Upgrading | [From an earlier version](docs/guide.md#from-an-earlier-version) |

A complete app with its extension is in [Example](Example).

## Versioning

[Semantic Versioning](https://semver.org). Public API is compared on every change, and a call is deprecated before it is removed. Each
version is a [release](https://github.com/PushRoute/pushroute-ios/releases) with its notes.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) covers setup and checks. Report vulnerabilities in private: [SECURITY.md](SECURITY.md).

## License

[Apache License 2.0](LICENSE).
