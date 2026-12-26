// swift-tools-version: 6.0
// Checks the sorting, lyrics timing and queue on Linux/macOS: cd Dev && swift run
import PackageDescription

let package = Package(
    name: "encore-dev",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "..")],
    targets: [
        .executableTarget(name: "encore-dev", dependencies: [.product(name: "EncoreCore", package: "encore")]),
    ],
    swiftLanguageModes: [.v5]
)
