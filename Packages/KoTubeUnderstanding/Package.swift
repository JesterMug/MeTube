// swift-tools-version: 6.2
import PackageDescription

/// What KoTube makes of the videos it has read, worked out without files, models or the main thread:
/// how subjects are named, which are noise, which fields they belong to, and what's part of what.
let package = Package(
    name: "KoTubeUnderstanding",
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "KoTubeUnderstanding", targets: ["KoTubeUnderstanding"]),
    ],
    targets: [
        .target(name: "KoTubeUnderstanding"),
        .testTarget(name: "KoTubeUnderstandingTests", dependencies: ["KoTubeUnderstanding"]),
    ],
    swiftLanguageModes: [.v6]
)
