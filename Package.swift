// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pushroute",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "Pushroute", targets: ["Pushroute"])],
    targets: [
        .target(name: "Pushroute", resources: [.copy("PrivacyInfo.xcprivacy")]),
        // Incoming calls, which the platform does not offer yet: built and tested here, and no product that an app can take.
        // Apart from the library, so that no app takes PushKit and CallKit, which the review of the store asks about.
        .target(name: "PushrouteCalls", dependencies: ["Pushroute"]),
        .testTarget(name: "PushrouteTests", dependencies: ["Pushroute", "PushrouteCalls"]),
    ]
)
