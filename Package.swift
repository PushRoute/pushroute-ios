// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pushroute",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "Pushroute", targets: ["Pushroute"]),
        // Incoming calls. Apart, so that no other app takes PushKit and CallKit, which the review of the store asks about.
        .library(name: "PushrouteCalls", targets: ["PushrouteCalls"]),
    ],
    targets: [
        .target(name: "Pushroute", resources: [.copy("PrivacyInfo.xcprivacy")]),
        .target(name: "PushrouteCalls", dependencies: ["Pushroute"]),
        .testTarget(name: "PushrouteTests", dependencies: ["Pushroute", "PushrouteCalls"]),
    ]
)
