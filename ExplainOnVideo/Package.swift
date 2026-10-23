// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ExplainOnVideo",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "ExplainOnVideo",
            path: "Sources/ExplainOnVideo",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
