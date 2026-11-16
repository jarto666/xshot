// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "XShot",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .executableTarget(name: "XShot", dependencies: [.product(name: "Sparkle", package: "Sparkle")],
                          path: "Sources/XShot", swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
