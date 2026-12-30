// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pushroute",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "Pushroute", targets: ["Pushroute"])],
    targets: [
        .target(name: "Pushroute", resources: [.copy("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "PushrouteTests", dependencies: ["Pushroute"]),
    ]
)
