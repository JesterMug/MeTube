// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NativeTube",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "NativeTube",
            path: "Sources/NativeTube",
            resources: [.copy("Resources/engine.js")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
