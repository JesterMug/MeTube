// swift-tools-version: 6.2
import PackageDescription

/// What KoTube makes of the videos it has read, worked out without files, models or the main thread:
/// how subjects are named, which are noise, which fields they belong to, and what's part of what.
let package = Package(
    name: "KoTubeUnderstanding",
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "KoTubeUnderstanding", targets: ["KoTubeUnderstanding"]),
        // `swift run understanding-bench <cases.json> <KoTube backup.json>`, on a Mac.
        .executable(name: "understanding-bench", targets: ["UnderstandingBenchTool"]),
    ],
    targets: [
        .target(name: "KoTubeUnderstanding"),
        .executableTarget(name: "UnderstandingBenchTool", dependencies: ["KoTubeUnderstanding"]),
        .testTarget(name: "KoTubeUnderstandingTests", dependencies: ["KoTubeUnderstanding"]),
    ],
    swiftLanguageModes: [.v6]
)
