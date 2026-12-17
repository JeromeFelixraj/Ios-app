// swift-tools-version:5.9
// Builds and tests the game's platform-independent core (rules, protocol, recognition maths, drones)
// with `swift test`, on a Mac or on Linux. The iPhone app itself is built from PrismRift.xcodeproj.
import PackageDescription

let package = Package(
    name: "PrismCore",
    products: [.library(name: "PrismCore", targets: ["PrismCore"])],
    targets: [
        .target(name: "PrismCore", path: "PrismRift/Core"),
        .testTarget(name: "PrismCoreTests", dependencies: ["PrismCore"], path: "Tests/PrismCoreTests",
                    resources: [.copy("Fixtures")]),
    ]
)
