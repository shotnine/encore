// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Encore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // xtool bundles this library product into the iOS app.
        .library(name: "Encore", targets: ["Encore"]),
        // Platform-neutral matching, lyrics timing and queue (also tested on Linux by Dev/).
        .library(name: "EncoreCore", targets: ["EncoreCore"]),
    ],
    targets: [
        .target(name: "EncoreCore"),
        .target(name: "Encore", dependencies: ["EncoreCore"]),
    ],
    swiftLanguageModes: [.v5]
)
